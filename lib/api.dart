import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'api_config.dart';
import 'build_config.dart';
import 'session_web.dart' if (dart.library.io) 'session_native.dart';

export 'api_config.dart' show ApiHost, ApiPaths;

typedef RowData = Map<String, dynamic>;

class ApiException implements Exception {
  final String message;
  final int statusCode;
  final RowData data;

  const ApiException(
    this.message, {
    this.statusCode = 0,
    this.data = const {},
  });

  @override
  String toString() => message;
}

class CampusApi {
  late final http.Client client = sessionClient(isTrustedOrigin: _isApiOrigin);

  String get resolvedOrigin => ApiHost.override.isNotEmpty
      ? ApiHost.override
      : defaultPlatformApiOrigin(BuildConfig.env);

  bool _isApiOrigin(Uri target) {
    try {
      final base = Uri.parse(resolvedOrigin.trim());
      return target.scheme == base.scheme &&
          target.host.toLowerCase() == base.host.toLowerCase() &&
          target.port == base.port;
    } catch (_) {
      return false;
    }
  }

  /// Preserves any sub-path prefix configured in CAMPUS_API (e.g. https://host/campus -> /campus/api/...).
  Uri endpoint(String path, [Map<String, String>? queryParameters]) {
    var base = resolvedOrigin.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    var clean = path.trim();
    while (clean.startsWith('/')) {
      clean = clean.substring(1);
    }
    final uri = Uri.parse('$base/${ApiPaths.prefix}/$clean');
    if (queryParameters == null || queryParameters.isEmpty) return uri;
    return uri.replace(queryParameters: queryParameters);
  }

  Future<bool> hasLocalSessionCookie() => hasStoredSessionCookie();

  Future<void> clearLocalSession() => clearStoredSession();

  bool get sessionNotPersisted => sessionPersistenceFailed();

  /// 每次登录/注册成功加一：晚到的旧登出响应据此判断会话已被新登录替换，不能再清本地 Cookie。
  int _authEpoch = 0;
  Future<void>? _flushing;
  Future<void>? _signingIn;

  /// 多处并发 refresh 只发一次吊销请求。
  Future<void> flushPendingLogout() async {
    await ensurePendingLogoutLoaded();
    // 登录在途时先等它结束：登录成功会清掉待吊销标记，旧登出不能再带着过期 Cookie 发出去
    final signingIn = _signingIn;
    if (signingIn != null) {
      try {
        await signingIn;
      } catch (_) {}
    }
    if (!hasPendingServerLogout()) return;
    return _flushing ??= _flushAcrossWindows().whenComplete(() => _flushing = null);
  }

  static const _signingInMark = 'campus_signing_in';
  static const _logoutFlushingMark = 'campus_logout_flushing';
  // 标记在发请求前刚续期，新鲜期须长于单个请求的超时
  static final _crossWindowMarkTtl = ApiHost.longRequestTimeout + Duration(seconds: 30);
  static final _markRandom = Random();

  static String _newMarkToken() =>
      '${DateTime.now().microsecondsSinceEpoch}-${_markRandom.nextInt(1 << 30)}';

  // 先写自己的标记再看对方的：另一窗口正在登录就本次不发，留到下次刷新，避免旧登出响应清掉它的新会话
  Future<void> _flushAcrossWindows() async {
    final token = _newMarkToken();
    setCrossWindowMark(_logoutFlushingMark, token);
    try {
      if (crossWindowMarkFresh(_signingInMark, _crossWindowMarkTtl)) return;
      setCrossWindowMark(_logoutFlushingMark, token);
      await send(ApiPaths.logout, {});
    } finally {
      clearCrossWindowMark(_logoutFlushingMark, token);
    }
  }

  Future<http.Response> _guard(
    Future<http.Response> request, {
    Duration timeout = ApiHost.requestTimeout,
  }) async {
    try {
      return await request.timeout(timeout);
    } on TimeoutException {
      throw const ApiException('网络请求超时，请检查网络后重试');
    } on ApiException {
      rethrow;
    } catch (_) {
      throw const ApiException('无法连接服务器，请检查网络或服务地址');
    }
  }

  static bool _isJsonResponse(http.Response r) =>
      (r.headers['content-type'] ?? '').toLowerCase().contains('json');

  static bool _isHtmlResponse(http.Response r) {
    final type = (r.headers['content-type'] ?? '').toLowerCase();
    if (type.contains('text/html')) return true;
    final head = utf8
        .decode(r.bodyBytes.take(64).toList(), allowMalformed: true)
        .trimLeft()
        .toLowerCase();
    return head.startsWith('<!doctype html') || head.startsWith('<html');
  }

  static RowData? _tryDecodeMap(http.Response r) {
    if (r.bodyBytes.isEmpty) return null;
    try {
      final raw = jsonDecode(utf8.decode(r.bodyBytes));
      return raw is Map<String, dynamic> ? raw : null;
    } catch (_) {
      return null;
    }
  }

  static String _errorText(RowData decoded, String fallback) {
    final e = decoded['error'];
    if (e is String && e.trim().isNotEmpty) return e;
    if (e != null) {
      final s = e.toString().trim();
      if (s.isNotEmpty) return s;
    }
    return fallback;
  }

  static ApiException _failure(http.Response r, {required bool write}) {
    final decoded = _tryDecodeMap(r) ?? const <String, dynamic>{};
    final fallback = switch (r.statusCode) {
      401 => '请先登录',
      403 => write ? '权限不足或需先修改初始密码' : '当前账号无权访问此功能',
      409 => '数据冲突，请刷新后重试',
      429 => write ? '操作过于频繁，请稍后再试' : '请求过于频繁，请稍后再试',
      >= 300 && < 400 => '服务器返回了重定向（HTTP ${r.statusCode}），请检查服务地址或反向代理配置',
      _ => write ? '提交失败（HTTP ${r.statusCode}）' : '请求失败（HTTP ${r.statusCode}）',
    };
    return ApiException(
      _errorText(decoded, fallback),
      statusCode: r.statusCode,
      data: decoded,
    );
  }

  /// Requires a 2xx JSON object response; HTML error pages from proxies are failures, not success.
  RowData _requireJsonMap(http.Response r, String failMessage) {
    if (r.statusCode < 200 || r.statusCode >= 300) {
      final err = _failure(r, write: false);
      throw ApiException(
        err.data.isEmpty && r.statusCode >= 500 ? failMessage : err.message,
        statusCode: r.statusCode,
        data: err.data,
      );
    }
    final decoded = _tryDecodeMap(r);
    if (decoded == null || _isHtmlResponse(r)) {
      throw ApiException(
        '$failMessage（服务器返回了非预期的响应格式，可能是代理错误页）',
        statusCode: r.statusCode,
      );
    }
    return decoded;
  }

  Future<RowData> session() async {
    final r = await _guard(client.get(endpoint(ApiPaths.session)));
    return _requireJsonMap(r, '无法校验登录状态');
  }

  Future<RowData> state() async {
    final r = await _guard(client.get(endpoint(ApiPaths.state)));
    return _requireJsonMap(r, '无法读取校园数据');
  }

  Future<RowData> weather() async {
    final r = await _guard(client.get(endpoint(ApiPaths.weather)));
    return _requireJsonMap(r, '无法读取校园气象信息');
  }

  Future<String> getText(
    String path, [
    Map<String, String>? queryParameters,
  ]) async {
    final r = await _guard(
      client.get(endpoint(path, queryParameters)),
      timeout: ApiHost.longRequestTimeout,
    );
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw _failure(r, write: false);
    }
    if (_isHtmlResponse(r) || _isJsonResponse(r)) {
      final decoded = _tryDecodeMap(r);
      throw ApiException(
        decoded != null
            ? _errorText(decoded, '下载失败：服务器未返回文件内容')
            : '下载失败：服务器返回了网页而非文件（可能是代理错误页或登录已失效）',
        statusCode: r.statusCode,
        data: decoded ?? const {},
      );
    }
    try {
      return utf8.decode(r.bodyBytes);
    } on FormatException {
      throw ApiException('下载失败：文件内容不是有效的文本', statusCode: r.statusCode);
    }
  }

  Future<RowData> getJson(
    String path, [
    Map<String, String>? queryParameters,
  ]) async {
    final r = await _guard(client.get(endpoint(path, queryParameters)));
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw _failure(r, write: false);
    }
    return _requireJsonMap(r, '请求失败');
  }

  Future<RowData> captcha({
    String purpose = 'login',
    String? replaceId,
  }) async {
    final q = <String, String>{
      'purpose': purpose,
      if (replaceId != null && replaceId.isNotEmpty) 'replace': replaceId,
    };
    final r = await _guard(client.get(endpoint(ApiPaths.captcha, q)));
    if (r.statusCode == 429) {
      throw const ApiException('验证码请求过于频繁，请稍后再试', statusCode: 429);
    }
    final data = _requireJsonMap(r, '无法加载验证码');
    if (data['id'] is! String || data['image'] is! String) {
      throw ApiException('无法加载验证码', statusCode: r.statusCode);
    }
    return data;
  }

  static const _emptyOkPaths = {
    ApiPaths.logout,
    ApiPaths.register,
    ApiPaths.password,
  };

  Future<RowData> send(String path, RowData body) async {
    final normalized = path.trim().replaceAll('/', '');
    final isLogout = normalized == ApiPaths.logout;
    final isSignIn =
        normalized == ApiPaths.login || normalized == ApiPaths.register;
    // Web 的 Cookie 罐不经过序号合并：在途的待吊销登出晚于登录返回会删掉新会话 Cookie
    final flushing = _flushing;
    if (isSignIn && flushing != null) {
      try {
        await flushing;
      } catch (_) {}
    }
    final signInDone = isSignIn ? Completer<void>() : null;
    final markToken = isSignIn ? _newMarkToken() : null;
    if (signInDone != null) _signingIn = signInDone.future;
    final epochAtStart = _authEpoch;
    var logoutUnreachable = false;
    // 只有确认拿到服务端的正常应答后才算登录/登出生效，代理返回的 200 网页或空体不算
    void confirmed() {
      if (isSignIn) _authEpoch++;
      if (isLogout || isSignIn) clearPendingServerLogout();
    }
    try {
      if (markToken != null) {
        setCrossWindowMark(_signingInMark, markToken);
        final deadline = DateTime.now().add(ApiHost.longRequestTimeout);
        while (crossWindowMarkFresh(_logoutFlushingMark, _crossWindowMarkTtl) &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          setCrossWindowMark(_signingInMark, markToken);
        }
        setCrossWindowMark(_signingInMark, markToken);
      }
      final r = await _guard(
        client.post(
          endpoint(path),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(body),
        ),
        timeout: ApiHost.longRequestTimeout,
      );
      if (r.statusCode < 200 || r.statusCode >= 300) {
        throw _failure(r, write: true);
      }
      if (r.bodyBytes.isEmpty) {
        // 只有这几个接口按约定返回空 200；其余写接口都返回 JSON（至少含 version），空体说明被代理截断或吞掉
        if (_emptyOkPaths.contains(normalized)) {
          confirmed();
          return <String, dynamic>{};
        }
        throw ApiException(
          '服务器返回了空响应，操作结果未知，请刷新后确认',
          statusCode: r.statusCode,
        );
      }
      final decoded = _tryDecodeMap(r);
      if (decoded == null || _isHtmlResponse(r)) {
        throw ApiException(
          '服务器返回了非预期的响应格式（可能是代理错误页），操作结果未知，请刷新后确认',
          statusCode: r.statusCode,
        );
      }
      confirmed();
      return decoded;
    } on ApiException catch (e) {
      // 没到服务端（离线/超时）、代理的 2xx 错误页、限流或 5xx：服务端会话可能仍然有效，需要留待稍后吊销；401/403 说明会话已失效
      if (isLogout &&
          (e.statusCode == 0 ||
              (e.statusCode >= 200 && e.statusCode < 300) ||
              e.statusCode == 429 ||
              e.statusCode >= 500)) {
        logoutUnreachable = true;
      }
      rethrow;
    } finally {
      if (signInDone != null) {
        clearCrossWindowMark(_signingInMark, markToken!);
        if (identical(_signingIn, signInDone.future)) _signingIn = null;
        signInDone.complete();
      }
      // 登出请求在途期间若已重新登录，本地 Cookie 属于新会话，不能清
      if (isLogout && epochAtStart == _authEpoch) {
        if (logoutUnreachable) markPendingServerLogout();
        await clearStoredSession();
      }
    }
  }
}

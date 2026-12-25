import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'api_config.dart';
import 'cookie_merge.dart';

const String _sessionStorageKey = 'campus_atlas_session_cookie_v2';

/// Only the auth cookie and the captcha client id are worth keeping across restarts.
const Set<String> _persistedCookieNames = {'campus.session', 'campus.cid'};

const FlutterSecureStorage _secureStorage = FlutterSecureStorage(
  aOptions: AndroidOptions(encryptedSharedPreferences: true),
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
);

MobileSession? _activeMobileSession;

String defaultPlatformApiOrigin(String env) {
  if (env == 'prod' || env == 'staging') {
    throw StateError(
      '原生生产/预发构建必须通过 --dart-define=CAMPUS_API=https://你的服务域名 显式配置后端地址',
    );
  }
  return ApiHost.devOrigin(android: Platform.isAndroid);
}

/// Returns the platform-private application support directory (never falls back to world-readable /tmp).
Future<Directory?> resolveCampusAppSupportDir() async {
  try {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}campus_atlas');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  } catch (_) {
    return null;
  }
}

/// Best-effort cleanup of legacy plaintext session cookie files from earlier versions (F-45).
Future<void> _purgeLegacyPlaintextCookies() async {
  final legacyCandidates = <String>[
    if (Platform.environment['HOME'] case final h? when h.isNotEmpty)
      Platform.isIOS
          ? '$h/Documents/.campus_atlas/campus_atlas_session.cookie'
          : '$h/.campus_atlas/campus_atlas_session.cookie',
    if (Platform.environment['APPDATA'] case final a? when a.isNotEmpty)
      '$a/CampusAtlas/campus_atlas_session.cookie',
    if (Platform.environment['XDG_DATA_HOME'] case final x? when x.isNotEmpty)
      '$x/campus_atlas/campus_atlas_session.cookie',
    '${Directory.systemTemp.path}${Platform.pathSeparator}campus_atlas_session.cookie',
  ];
  for (final path in legacyCandidates) {
    try {
      final f = File(path);
      if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
  }
}

Future<bool> hasStoredSessionCookie() async {
  try {
    final active = _activeMobileSession;
    if (active != null) {
      await active.ensureLoaded();
      return active.hasSessionCookie;
    }
    final saved = (await _secureStorage.read(key: _sessionStorageKey))?.trim();
    return saved != null && _hasSessionValue(saved);
  } catch (_) {
    // 读不出来只当作「无法确认」，不删已存会话，下次加载仍有机会恢复
    return false;
  }
}

final RegExp _sessionValuePattern = RegExp(
  r'(^|[;"\s])campus\.session=[^;"\s]',
);

bool _hasSessionValue(String cookie) => _sessionValuePattern.hasMatch(cookie);

/// 删除失败不能让旧 Cookie 在下次启动时复活：重试一次，仍失败就写入空值墓碑
/// （加载逻辑把空值视为无会话）。
Future<void> _deleteStoredSessionQuietly() async {
  for (var attempt = 0; attempt < 2; attempt++) {
    try {
      await _secureStorage.delete(key: _sessionStorageKey);
      return;
    } catch (_) {}
  }
  try {
    await _secureStorage.write(key: _sessionStorageKey, value: '');
  } catch (_) {}
}

Future<void> clearStoredSession() async {
  final active = _activeMobileSession;
  if (active != null) {
    active.clearMemory();
    await active._queueDelete();
    return;
  }
  await _deleteStoredSessionQuietly();
}

const String _pendingLogoutKey = 'campus_atlas_pending_logout_v1';

/// An offline logout keeps the old cookie aside so the server session can still be revoked
/// once the network is back; otherwise a copied cookie would stay valid until it expires.
void markPendingServerLogout() {
  final active = _activeMobileSession;
  final cookie = active?._session;
  final origin = active?._sessionOrigin;
  if (active == null || cookie == null || !_hasSessionValue(cookie)) return;
  active._pendingGeneration++;
  active._pendingLogoutCookie = cookie;
  active._pendingLogoutOrigin = origin;
  final stored = jsonEncode({'origin': origin ?? '', 'cookie': cookie});
  active._writeChain = active._writeChain.then((_) async {
    try {
      await _secureStorage.write(key: _pendingLogoutKey, value: stored);
    } catch (_) {}
  });
}

Future<void> ensurePendingLogoutLoaded() async {
  await _activeMobileSession?.ensureLoaded();
}

bool hasPendingServerLogout() =>
    _activeMobileSession?._pendingLogoutCookie != null;

void clearPendingServerLogout() {
  final active = _activeMobileSession;
  if (active == null) return;
  active._pendingGeneration++;
  active._pendingLogoutCookie = null;
  active._pendingLogoutOrigin = null;
  active._writeChain = active._writeChain.then((_) async {
    try {
      await _secureStorage.delete(key: _pendingLogoutKey);
    } catch (_) {}
  });
}

/// True when the last attempt to write the session into secure storage failed, meaning the
/// login only lives in memory and will be lost when the app restarts.
bool sessionPersistenceFailed() =>
    _activeMobileSession?._persistFailed ?? false;

// 原生端只有一个窗口，跨窗口标记无需实现
void setCrossWindowMark(String key, String token) {}

void clearCrossWindowMark(String key, String token) {}

bool crossWindowMarkFresh(String key, Duration maxAge) => false;

class MobileSession extends http.BaseClient {
  final http.Client inner = http.Client();
  final bool Function(Uri target)? isTrustedOrigin;
  String? _session;
  String? _sessionOrigin;
  Future<void>? _loadFuture;
  Future<void> _writeChain = Future<void>.value();
  int _generation = 0;
  int _requestSeq = 0;
  Map<String, int> _cookieStamps = {};
  bool _persistFailed = false;
  String? _pendingLogoutCookie;
  String? _pendingLogoutOrigin;
  int _pendingGeneration = 0;

  MobileSession({this.isTrustedOrigin}) {
    _activeMobileSession = this;
  }

  bool get hasSessionCookie => _session != null && _hasSessionValue(_session!);

  /// Responses to requests issued before this call can no longer revive the cleared session.
  void clearMemory() {
    _generation++;
    _session = null;
    _sessionOrigin = null;
    _cookieStamps = {};
    _persistFailed = false;
  }

  /// Queued behind in-flight writes so a slower earlier write can never land after the delete.
  Future<void> _queueDelete() {
    _writeChain = _writeChain.then((_) => _deleteStoredSessionQuietly());
    return _writeChain;
  }

  static String _originOf(Uri u) =>
      '${u.scheme.toLowerCase()}://${u.host.toLowerCase()}:${u.port}';

  Future<void> ensureLoaded() {
    return _loadFuture ??= _loadFromSecureStorage();
  }

  Future<void> _loadFromSecureStorage() async {
    final generation = _generation;
    try {
      final saved = (await _secureStorage.read(key: _sessionStorageKey))
          ?.trim();
      if (generation == _generation && saved != null && saved.isNotEmpty) {
        if (saved.startsWith('{')) {
          final map = jsonDecode(saved) as Map<String, dynamic>;
          final cookie = '${map['cookie'] ?? ''}';
          final origin = '${map['origin'] ?? ''}';
          if (cookie.isNotEmpty && origin.isNotEmpty) {
            _session = cookie;
            _sessionOrigin = origin;
          }
        } else {
          // 没有绑定来源的旧版明文 Cookie 无法确认该发给谁：直接丢弃，重新登录一次即可。
          await _deleteStoredSessionQuietly();
        }
      }
    } catch (_) {
      // Unreadable entry (e.g. keystore reset after OS restore): drop it so later writes can succeed.
      _session = null;
      _sessionOrigin = null;
      await _deleteStoredSessionQuietly();
    }
    final pendingGeneration = _pendingGeneration;
    try {
      final pending = await _secureStorage.read(key: _pendingLogoutKey);
      // 读取期间内存里已标记或清除过待吊销，以内存为准
      if (pendingGeneration == _pendingGeneration &&
          pending != null &&
          pending.startsWith('{')) {
        final map = jsonDecode(pending) as Map<String, dynamic>;
        final cookie = '${map['cookie'] ?? ''}';
        final origin = '${map['origin'] ?? ''}';
        if (cookie.isNotEmpty) {
          _pendingLogoutCookie = cookie;
          _pendingLogoutOrigin = origin.isEmpty ? null : origin;
        }
      }
    } catch (_) {
      try {
        await _secureStorage.delete(key: _pendingLogoutKey);
      } catch (_) {}
    }
    // Remove any legacy plaintext cookie file once secure storage is active
    await _purgeLegacyPlaintextCookies();
  }

  Future<void> _persist(String? value, String origin) {
    _session = value;
    _sessionOrigin = value == null || value.isEmpty ? null : origin;
    final generation = _generation;
    final stored = value == null || value.isEmpty
        ? null
        : jsonEncode({'origin': origin, 'cookie': value});
    _writeChain = _writeChain.then((_) async {
      if (generation != _generation) return;
      if (stored == null) {
        await _deleteStoredSessionQuietly();
        _persistFailed = false;
        return;
      }
      try {
        await _secureStorage.write(key: _sessionStorageKey, value: stored);
        _persistFailed = false;
      } catch (_) {
        // A corrupted keystore entry makes every write throw; clear it once and retry.
        try {
          await _secureStorage.delete(key: _sessionStorageKey);
          await _secureStorage.write(key: _sessionStorageKey, value: stored);
          _persistFailed = false;
        } catch (_) {
          _persistFailed = true;
        }
      }
    });
    return _writeChain;
  }

  static bool _isExpiredSetCookie(String headerSegment, String value) {
    if (value.isEmpty) return true;
    final attrs = headerSegment.split(';').skip(1);
    for (final attr in attrs) {
      final eq = attr.indexOf('=');
      if (eq <= 0) continue;
      final name = attr.substring(0, eq).trim().toLowerCase();
      final v = attr.substring(eq + 1).trim();
      if (name == 'max-age') {
        final age = int.tryParse(v);
        if (age != null) return age <= 0;
      }
    }
    for (final attr in attrs) {
      final eq = attr.indexOf('=');
      if (eq <= 0) continue;
      if (attr.substring(0, eq).trim().toLowerCase() != 'expires') continue;
      try {
        return HttpDate.parse(attr.substring(eq + 1).trim())
            .isBefore(DateTime.now().toUtc());
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    await ensureLoaded();
    final trusted = isTrustedOrigin?.call(request.url) ?? false;
    final origin = _originOf(request.url);
    final generation = _generation;
    final requestSeq = ++_requestSeq;
    final sameIssuer = _sessionOrigin == null || _sessionOrigin == origin;
    if (trusted && sameIssuer && _session != null && _session!.isNotEmpty) {
      request.headers['Cookie'] = _session!;
    } else if (trusted &&
        _pendingLogoutCookie != null &&
        (_pendingLogoutOrigin == null || _pendingLogoutOrigin == origin) &&
        request.url.path.endsWith('/${ApiPaths.prefix}/${ApiPaths.logout}')) {
      request.headers['Cookie'] = _pendingLogoutCookie!;
    }
    final response = await inner.send(request);
    final rawSetCookie = response.headers['set-cookie'];
    if (trusted &&
        generation == _generation &&
        rawSetCookie != null &&
        rawSetCookie.isNotEmpty) {
      // Preserve campus.session and campus.cid cookies across native HTTP requests.
      // 发出请求后会话可能已被其他响应改写或换了签发方，必须按此刻的状态判定。
      final issuerNow = _sessionOrigin == null || _sessionOrigin == origin;
      final current = <String, String>{};
      if (issuerNow && _session != null && _session!.isNotEmpty) {
        for (final part in _session!.split(';')) {
          final kv = part.trim();
          final eq = kv.indexOf('=');
          if (eq > 0) {
            current[kv.substring(0, eq).trim()] = kv.substring(eq + 1).trim();
          }
        }
      }
      final updates = <String, String?>{};
      for (final headerSegment in rawSetCookie.split(
        RegExp(r',(?=\s*[A-Za-z0-9_.-]+=)'),
      )) {
        final pair = headerSegment.split(';').first.trim();
        final eqIdx = pair.indexOf('=');
        if (eqIdx <= 0) continue;
        final k = pair.substring(0, eqIdx).trim();
        final v = pair.substring(eqIdx + 1).trim();
        if (!_persistedCookieNames.contains(k)) continue;
        updates[k] = _isExpiredSetCookie(headerSegment, v) ? null : v;
      }
      // 只下发了不需持久化的 Cookie；或换了签发方却没带新会话：保留原会话
      if (updates.isEmpty ||
          (!issuerNow &&
              !_hasSessionValue(
                'campus.session=${updates['campus.session'] ?? ''}',
              ))) {
        return response;
      }
      final merged = mergeSetCookies(
        current: current,
        stamps: issuerNow ? _cookieStamps : const {},
        requestSeq: requestSeq,
        updates: updates,
      );
      _cookieStamps = merged.stamps;
      final cookies = merged.cookies
        ..removeWhere((k, _) => !_persistedCookieNames.contains(k));
      if (cookies.isEmpty) {
        await _persist(null, origin);
      } else {
        await _persist(
          cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
          origin,
        );
      }
    }
    return response;
  }

  @override
  void close() {
    if (identical(_activeMobileSession, this)) {
      _activeMobileSession = null;
    }
    inner.close();
  }
}

http.Client sessionClient({bool Function(Uri target)? isTrustedOrigin}) =>
    MobileSession(isTrustedOrigin: isTrustedOrigin);

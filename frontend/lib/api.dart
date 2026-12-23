import 'dart:convert';

import 'package:http/http.dart' as http;

import 'build_config.dart';
import 'session_web.dart' if (dart.library.io) 'session_native.dart';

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
  final http.Client client = sessionClient();

  String get resolvedOrigin => BuildConfig.apiOrigin.isNotEmpty
      ? BuildConfig.apiOrigin
      : defaultPlatformApiOrigin(BuildConfig.env);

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
    final uri = Uri.parse('$base/api/$clean');
    if (queryParameters == null || queryParameters.isEmpty) return uri;
    return uri.replace(queryParameters: queryParameters);
  }

  Future<bool> hasLocalSessionCookie() => hasStoredSessionCookie();

  Future<void> clearLocalSession() => clearStoredSession();

  Future<RowData> session() async {
    final r = await client.get(endpoint('session'));
    if (r.statusCode != 200) {
      throw ApiException('无法校验登录状态', statusCode: r.statusCode);
    }
    return jsonDecode(utf8.decode(r.bodyBytes)) as RowData;
  }

  Future<RowData> state() async {
    final r = await client.get(endpoint('state'));
    if (r.statusCode != 200) {
      throw ApiException('无法读取校园数据', statusCode: r.statusCode);
    }
    return jsonDecode(utf8.decode(r.bodyBytes)) as RowData;
  }

  Future<RowData> weather() async {
    final r = await client.get(endpoint('weather'));
    if (r.statusCode != 200) {
      throw ApiException('无法读取校园气象信息', statusCode: r.statusCode);
    }
    return jsonDecode(utf8.decode(r.bodyBytes)) as RowData;
  }

  Future<String> getText(
    String path, [
    Map<String, String>? queryParameters,
  ]) async {
    final r = await client.get(endpoint(path, queryParameters));
    if (r.statusCode >= 400) {
      String message = '下载失败（HTTP ${r.statusCode}）';
      RowData decoded = const {};
      if (r.bodyBytes.isNotEmpty) {
        try {
          final raw = jsonDecode(utf8.decode(r.bodyBytes));
          if (raw is Map<String, dynamic>) {
            decoded = raw;
            if (raw['error'] is String) message = raw['error'] as String;
          }
        } catch (_) {}
      }
      throw ApiException(message, statusCode: r.statusCode, data: decoded);
    }
    return utf8.decode(r.bodyBytes);
  }

  Future<RowData> getJson(
    String path, [
    Map<String, String>? queryParameters,
  ]) async {
    final r = await client.get(endpoint(path, queryParameters));
    RowData decoded = const {};
    if (r.bodyBytes.isNotEmpty) {
      try {
        final raw = jsonDecode(utf8.decode(r.bodyBytes));
        if (raw is Map<String, dynamic>) decoded = raw;
      } catch (_) {}
    }
    if (r.statusCode >= 400) {
      final message = (decoded['error'] as String?) ??
          switch (r.statusCode) {
            401 => '请先登录',
            403 => '当前账号无权访问此功能',
            429 => '请求过于频繁，请稍后再试',
            _ => '请求失败（HTTP ${r.statusCode}）',
          };
      throw ApiException(message, statusCode: r.statusCode, data: decoded);
    }
    return decoded;
  }

  Future<RowData> captcha({
    String purpose = 'login',
    String? replaceId,
  }) async {
    final q = <String, String>{
      'purpose': purpose,
      if (replaceId != null && replaceId.isNotEmpty) 'replace': replaceId,
    };
    final r = await client.get(endpoint('captcha', q));
    if (r.statusCode == 429) {
      throw const ApiException('验证码请求过于频繁，请稍后再试', statusCode: 429);
    }
    if (r.statusCode != 200) {
      throw ApiException('无法加载验证码', statusCode: r.statusCode);
    }
    return jsonDecode(utf8.decode(r.bodyBytes)) as RowData;
  }

  Future<RowData> send(String path, RowData body) async {
    final isLogout = path.trim().replaceAll('/', '') == 'logout';
    try {
      final r = await client.post(
        endpoint(path),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(body),
      );
      RowData decoded = {};
      if (r.bodyBytes.isNotEmpty) {
        try {
          final raw = jsonDecode(utf8.decode(r.bodyBytes));
          if (raw is Map<String, dynamic>) decoded = raw;
        } catch (_) {}
      }
      if (r.statusCode >= 400) {
        final message = (decoded['error'] as String?) ??
            switch (r.statusCode) {
              401 => '请先登录',
              403 => '权限不足或需先修改初始密码',
              409 => '数据冲突，请刷新后重试',
              429 => '操作过于频繁，请稍后再试',
              _ => '提交失败（HTTP ${r.statusCode}）',
            };
        throw ApiException(message, statusCode: r.statusCode, data: decoded);
      }
      return decoded;
    } finally {
      if (isLogout) {
        await clearStoredSession();
      }
    }
  }
}

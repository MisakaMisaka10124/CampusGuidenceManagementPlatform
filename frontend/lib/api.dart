import 'dart:convert';

import 'package:http/http.dart' as http;

import 'build_config.dart';
import 'session_web.dart' if (dart.library.io) 'session_native.dart';

typedef RowData = Map<String, dynamic>;

class CampusApi {
  final http.Client client = sessionClient();

  String get resolvedOrigin => BuildConfig.apiOrigin.isNotEmpty
      ? BuildConfig.apiOrigin
      : defaultPlatformApiOrigin(BuildConfig.env);

  Uri endpoint(String path) =>
      Uri.parse(resolvedOrigin).resolve('/api/$path');

  Future<RowData> state() async {
    final r = await client.get(endpoint('state'));
    if (r.statusCode != 200) throw Exception('无法读取校园数据');
    return jsonDecode(utf8.decode(r.bodyBytes)) as RowData;
  }

  Future<RowData> captcha() async {
    final r = await client.get(endpoint('captcha'));
    if (r.statusCode != 200) throw Exception('无法加载验证码');
    return jsonDecode(utf8.decode(r.bodyBytes)) as RowData;
  }

  Future<void> send(String path, RowData body) async {
    final r = await client.post(
      endpoint(path),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(body),
    );
    if (r.statusCode >= 400) {
      String message = r.statusCode == 403
          ? '需要管理员权限'
          : r.statusCode == 401
          ? '请先登录'
          : '提交失败';
      try {
        message = jsonDecode(utf8.decode(r.bodyBytes))['error'] ?? message;
      } catch (_) {}
      throw Exception(message);
    }
  }
}

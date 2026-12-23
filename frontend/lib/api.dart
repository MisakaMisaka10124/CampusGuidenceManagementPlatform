import 'dart:convert';

import 'package:http/http.dart' as http;

import 'build_config.dart';
import 'session_web.dart' if (dart.library.io) 'session_native.dart';

//
//                       _oo0oo_
//                      o8888888o
//                      88" . "88
//                      (| -_- |)
//                      0\  =  /0
//                    ___/`---'\___
//                  .' \\|     |// '.
//                 / \\|||  :  |||// \
//                / _||||| -:- |||||- \
//               |   | \\\  -  /// |   |
//               | \_|  ''\---/''  |_/ |
//               \  .-\__  '-'  ___/-. /
//             ___'. .'  /--.--\  `. .'___
//          ."" '<  `.___\_<|>_/___.' >' "".
//         | | :  `- \`.;`\ _ /`;.`/ - ` : | |
//         \  \ `-.   \_ __\ /__ _/   .-` /  /
//     =====`-.____`.___ \_____/___.-`____.-'=====
//                       `=---='
//
//
//     ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
//
//               佛祖保佑         永无BUG
//

typedef RowData = Map<String, dynamic>;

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

  Future<RowData> state() async {
    final r = await client.get(endpoint('state'));
    if (r.statusCode != 200) throw Exception('无法读取校园数据');
    return jsonDecode(utf8.decode(r.bodyBytes)) as RowData;
  }

  Future<RowData> captcha({String purpose = 'login', String? replaceId}) async {
    final q = <String, String>{
      'purpose': purpose,
      if (replaceId != null && replaceId.isNotEmpty) 'replace': replaceId,
    };
    final r = await client.get(endpoint('captcha', q));
    if (r.statusCode == 429) {
      throw Exception('验证码请求过于频繁，请稍后再试');
    }
    if (r.statusCode != 200) throw Exception('无法加载验证码');
    return jsonDecode(utf8.decode(r.bodyBytes)) as RowData;
  }

  Future<RowData> send(String path, RowData body) async {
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
      final message =
          (decoded['error'] as String?) ??
          switch (r.statusCode) {
            401 => '请先登录',
            403 => '权限不足或需先修改初始密码',
            409 => '数据冲突，请刷新后重试',
            429 => '操作过于频繁，请稍后再试',
            _ => '提交失败（HTTP ${r.statusCode}）',
          };
      throw Exception(message);
    }
    return decoded;
  }
}

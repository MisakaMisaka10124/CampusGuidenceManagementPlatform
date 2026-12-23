import 'dart:io';

import 'package:http/http.dart' as http;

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

String defaultPlatformApiOrigin(String env) {
  if (env == 'prod' || env == 'staging') {
    throw StateError(
      '原生生产/预发构建必须通过 --dart-define=CAMPUS_API=https://你的服务域名 显式配置后端地址',
    );
  }
  // Android emulator maps 10.0.2.2 to host loopback; iOS simulator & desktop use 127.0.0.1
  return Platform.isAndroid ? 'http://10.0.2.2:5180' : 'http://127.0.0.1:5180';
}

Directory resolveCampusStorageDir() {
  final candidates = <String>[
    if (Platform.environment['HOME'] case final h? when h.isNotEmpty)
      Platform.isIOS ? '$h/Documents/.campus_atlas' : '$h/.campus_atlas',
    if (Platform.environment['APPDATA'] case final a? when a.isNotEmpty)
      '$a/CampusAtlas',
    if (Platform.environment['XDG_DATA_HOME'] case final x? when x.isNotEmpty)
      '$x/campus_atlas',
  ];
  for (final p in candidates) {
    try {
      final d = Directory(p);
      if (!d.existsSync()) d.createSync(recursive: true);
      return d;
    } catch (_) {}
  }
  return Directory.systemTemp;
}

class MobileSession extends http.BaseClient {
  final inner = http.Client();
  String? session;

  File get _cookieFile =>
      File('${resolveCampusStorageDir().path}/campus_atlas_session.cookie');

  MobileSession() {
    try {
      if (_cookieFile.existsSync()) {
        final saved = _cookieFile.readAsStringSync().trim();
        if (saved.isNotEmpty && !saved.endsWith('=')) {
          session = saved;
        }
      }
    } catch (_) {}
  }

  void _persist(String? value) {
    session = value;
    try {
      if (value == null || value.isEmpty) {
        if (_cookieFile.existsSync()) _cookieFile.deleteSync();
      } else {
        _cookieFile.writeAsStringSync(value, flush: true);
      }
    } catch (_) {}
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (session != null && session!.isNotEmpty) {
      request.headers['Cookie'] = session!;
    }
    final response = await inner.send(request);
    final rawSetCookie = response.headers['set-cookie'];
    if (rawSetCookie != null) {
      // Preserve campus.session and campus.cid cookies across native HTTP requests
      final cookies = <String, String>{};
      if (session != null && session!.isNotEmpty) {
        for (final part in session!.split(';')) {
          final kv = part.trim();
          final eq = kv.indexOf('=');
          if (eq > 0)
            cookies[kv.substring(0, eq).trim()] = kv.substring(eq + 1).trim();
        }
      }
      for (final headerSegment in rawSetCookie.split(
        RegExp(r',(?=\s*[A-Za-z0-9_.-]+=)'),
      )) {
        final pair = headerSegment.split(';').first.trim();
        final eqIdx = pair.indexOf('=');
        if (eqIdx <= 0) continue;
        final k = pair.substring(0, eqIdx).trim();
        final v = pair.substring(eqIdx + 1).trim();
        if (v.isEmpty || headerSegment.contains('1970')) {
          cookies.remove(k);
        } else {
          cookies[k] = v;
        }
      }
      if (cookies.isEmpty) {
        _persist(null);
      } else {
        _persist(cookies.entries.map((e) => '${e.key}=${e.value}').join('; '));
      }
    }
    return response;
  }

  @override
  void close() => inner.close();
}

http.Client sessionClient() => MobileSession();

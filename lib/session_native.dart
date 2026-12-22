import 'dart:io';

import 'package:http/http.dart' as http;

String defaultPlatformApiOrigin(String env) {
  if (env == 'prod') return 'https://campus.example.edu.cn';
  if (env == 'staging') return 'https://staging-campus.example.edu.cn';
  // Android emulator maps 10.0.2.2 to host loopback; iOS simulator uses 127.0.0.1
  return Platform.isAndroid ? 'http://10.0.2.2:5180' : 'http://127.0.0.1:5180';
}

class MobileSession extends http.BaseClient {
  final inner = http.Client();
  String? session;

  File get _cookieFile =>
      File('${Directory.systemTemp.path}/campus_atlas_session.cookie');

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
        _cookieFile.writeAsStringSync(value);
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
      final pair = rawSetCookie.split(';').first.trim();
      final eqIdx = pair.indexOf('=');
      final val = eqIdx >= 0 ? pair.substring(eqIdx + 1).trim() : '';
      // Clear session cookie when server expires/clears it on logout
      if (val.isEmpty || rawSetCookie.contains('1970')) {
        _persist(null);
      } else {
        _persist(pair);
      }
    }
    return response;
  }

  @override
  void close() => inner.close();
}

http.Client sessionClient() => MobileSession();

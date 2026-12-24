import 'dart:convert';

import 'package:http/http.dart' as http;

/// Web platform standalone standard time calibrator using Cristian's RTT-compensated algorithm
/// (since browser sandboxes do not permit raw UDP port 123 sockets, calibrates independently via
/// NTP-backed `/api/time` with half-RTT latency compensation).
Future<(int offsetMs, String source, String? warning)?> platformCalibrateStandardTime(
  Uri backendTimeUri,
  http.Client client,
) async {
  try {
    final t0 = DateTime.now().toUtc().millisecondsSinceEpoch;
    final sw = Stopwatch()..start();
    final uri = backendTimeUri.replace(
      queryParameters: {'_ts': '$t0'},
    );
    final resp = await client
        .get(uri, headers: {'Cache-Control': 'no-store'})
        .timeout(const Duration(milliseconds: 3000));
    sw.stop();
    if (resp.statusCode == 200) {
      final body =
          jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      final remoteMs = (body['epochMs'] as num?)?.toInt();
      if (remoteMs != null) {
        final year =
            DateTime.fromMillisecondsSinceEpoch(remoteMs, isUtc: true).year;
        if (year >= 2024 && year <= 2100) {
          final midLocal = t0 + (sw.elapsedMilliseconds ~/ 2);
          final backendSrc = (body['source'] as String?) ?? 'NTP';
          var serverWarn = (body['warning'] as String?)?.trim() ?? '';
          final backendOk = body['calibrated'] != false;
          if (!backendOk && serverWarn.isEmpty) {
            serverWarn = '后端尚未完成标准时间校准，当前时间来自其本地时钟';
          }
          return (
            remoteMs - midLocal,
            backendOk ? 'Web授时校准($backendSrc)' : 'Web授时回退($backendSrc)',
            serverWarn.isEmpty ? null : serverWarn,
          );
        }
      }
    }
  } catch (_) {}
  return null;
}

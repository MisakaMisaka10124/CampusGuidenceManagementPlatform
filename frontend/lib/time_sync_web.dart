import 'dart:convert';

import 'package:http/http.dart' as http;

/// Web platform standalone standard time calibrator using Cristian's RTT-compensated algorithm
/// (since browser sandboxes do not permit raw UDP port 123 sockets, calibrates independently via
/// NTP-backed `/api/time` and HTTP Date headers with half-RTT latency compensation).
Future<(int offsetMs, String source)?> platformCalibrateStandardTime(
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
        final midLocal = t0 + (sw.elapsedMilliseconds ~/ 2);
        final backendSrc = (body['source'] as String?) ?? 'NTP';
        return (remoteMs - midLocal, 'Web授时校准($backendSrc)');
      }
    }
  } catch (_) {}
  return null;
}

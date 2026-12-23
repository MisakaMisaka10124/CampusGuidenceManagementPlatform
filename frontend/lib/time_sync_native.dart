import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

/// Native platform standalone RFC 5905 UDP Port 123 NTPv4 calibrator
/// (with RTT-compensated HTTP /api/time fallback if campus Wi-Fi blocks UDP 123).
Future<(int offsetMs, String source)?> platformCalibrateStandardTime(
  Uri backendTimeUri,
  http.Client client,
) async {
  const ntpEpochOffsetSec = 2208988800;
  const ntpHosts = [
    'ntp.ntsc.ac.cn',
    'ntp.aliyun.com',
    'ntp.tencent.com',
    'time.apple.com',
    'pool.ntp.org',
  ];

  // 1. Direct UDP Port 123 RFC 5905 NTPv4 handshake
  for (final host in ntpHosts) {
    RawDatagramSocket? socket;
    try {
      final addrs = await InternetAddress.lookup(host)
          .timeout(const Duration(milliseconds: 1400));
      final targetIp = addrs.firstWhere(
        (a) => a.type == InternetAddressType.IPv4,
        orElse: () => addrs.first,
      );
      socket = await RawDatagramSocket.bind(
        targetIp.type == InternetAddressType.IPv6
            ? InternetAddress.anyIPv6
            : InternetAddress.anyIPv4,
        0,
      );

      final packet = Uint8List(48);
      packet[0] = 0x23; // LI=0, VN=4, Mode=3 (Client)
      final bdReq = ByteData.sublistView(packet);
      final t1Ms = DateTime.now().toUtc().millisecondsSinceEpoch;
      final t1Sec = (t1Ms ~/ 1000) + ntpEpochOffsetSec;
      final t1Frac = ((t1Ms % 1000) * 0x100000000) ~/ 1000;
      bdReq.setUint32(40, t1Sec, Endian.big);
      bdReq.setUint32(44, t1Frac, Endian.big);

      final completer = Completer<Datagram>();
      socket.listen((event) {
        if (event == RawSocketEvent.read && !completer.isCompleted) {
          final dg = socket?.receive();
          if (dg != null && dg.data.length >= 48) {
            completer.complete(dg);
          }
        }
      });

      socket.send(packet, targetIp, 123);
      final dg = await completer.future.timeout(
        const Duration(milliseconds: 1500),
      );
      final t4Ms = DateTime.now().toUtc().millisecondsSinceEpoch;

      final resp = dg.data;
      final stratum = resp[1];
      final mode = resp[0] & 0x07;
      if (stratum == 0 || stratum >= 16 || (mode != 4 && mode != 5)) continue;

      final bd = ByteData.sublistView(resp);
      int? readMs(int offset) {
        final sec = bd.getUint32(offset, Endian.big);
        final frac = bd.getUint32(offset + 4, Endian.big);
        if (sec < ntpEpochOffsetSec) return null;
        final unixSec = sec - ntpEpochOffsetSec;
        final fracMs = (frac * 1000) ~/ 0x100000000;
        return unixSec * 1000 + fracMs;
      }

      final t2Ms = readMs(32);
      final t3Ms = readMs(40);
      if (t2Ms == null || t3Ms == null) continue;
      final year = DateTime.fromMillisecondsSinceEpoch(t3Ms, isUtc: true).year;
      if (year < 2024 || year > 2100) continue;

      final offsetMs = ((t2Ms - t1Ms) + (t3Ms - t4Ms)) ~/ 2;
      return (offsetMs, 'NTP($host)');
    } catch (_) {
      // Fall through to next NTP server
    } finally {
      socket?.close();
    }
  }

  // 2. Fallback: Cristian's RTT-compensated calibration against NTP-backed /api/time
  try {
    final t0 = DateTime.now().toUtc().millisecondsSinceEpoch;
    final sw = Stopwatch()..start();
    final resp = await client
        .get(backendTimeUri, headers: {'Cache-Control': 'no-cache'})
        .timeout(const Duration(milliseconds: 2500));
    sw.stop();
    if (resp.statusCode == 200) {
      final body =
          jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      final remoteMs = (body['epochMs'] as num?)?.toInt();
      if (remoteMs != null) {
        final midLocal = t0 + (sw.elapsedMilliseconds ~/ 2);
        final src = (body['source'] as String?) ?? 'ServerNTP';
        return (remoteMs - midLocal, '前端校准←$src');
      }
    }
  } catch (_) {}

  return null;
}

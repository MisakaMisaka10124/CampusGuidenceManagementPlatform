import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'api_config.dart';

const int _maxTrustedOffsetMs = 5 * 60 * 1000; // ±5 minutes anti-skew threshold

/// Native platform standalone RFC 5905 UDP Port 123 NTPv4 calibrator with strict
/// source-endpoint, Originate-timestamp echo, and ±5min offset threshold validation.
/// Automatically falls back to RTT-compensated `/api/time` with an explicit warning when
/// NTP is unreachable or rejected.
Future<(int offsetMs, String source, String? warning)?> platformCalibrateStandardTime(
  Uri backendTimeUri,
  http.Client client,
) async {
  const ntpEpochOffsetSec = 2208988800;
  const ntpHosts = ApiHost.ntpServers;
  final rng = math.Random.secure();
  String? ntpRejectReason;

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
      final rawFrac = ((t1Ms % 1000) * 0x100000000) ~/ 1000;
      // Embed 16-bit cryptographic nonce in sub-millisecond low bits (< 0.016ms) for anti-spoofing
      final nonce = rng.nextInt(65536);
      final t1Frac = (rawFrac & 0xFFFF0000) | nonce;
      bdReq.setUint32(40, t1Sec, Endian.big);
      bdReq.setUint32(44, t1Frac, Endian.big);
      final expectedOriginate = Uint8List.fromList(packet.sublist(40, 48));

      bool matchesOriginate(Uint8List data) {
        if (data.length < 48) return false;
        for (int i = 0; i < 8; i++) {
          if (data[24 + i] != expectedOriginate[i]) return false;
        }
        return true;
      }

      final completer = Completer<(Datagram, int)>();
      socket.listen((event) {
        if (event == RawSocketEvent.read && !completer.isCompleted) {
          while (true) {
            final dg = socket?.receive();
            if (dg == null) break;
            final recvMs = DateTime.now().toUtc().millisecondsSinceEpoch;
            // Strictly verify source IP, source port 123, and 8-byte Originate echo
            if (dg.address != targetIp || dg.port != ApiHost.ntpPort) {
              continue;
            }
            if (!matchesOriginate(dg.data)) {
              continue;
            }
            if (!completer.isCompleted) {
              completer.complete((dg, recvMs));
            }
            break;
          }
        }
      });

      socket.send(packet, targetIp, ApiHost.ntpPort);
      final (dg, t4Ms) = await completer.future.timeout(
        const Duration(milliseconds: 1500),
      );

      final resp = dg.data;
      final li = (resp[0] >> 6) & 0x03;
      final stratum = resp[1];
      final mode = resp[0] & 0x07;
      if (li == 3 || stratum == 0 || stratum >= 16 || (mode != 4 && mode != 5)) {
        continue;
      }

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

      final rttMs = (t4Ms - t1Ms) - (t3Ms - t2Ms);
      if (rttMs < -500 || rttMs > 5000) continue;

      final offsetMs = ((t2Ms - t1Ms) + (t3Ms - t4Ms)) ~/ 2;
      if (offsetMs.abs() > _maxTrustedOffsetMs) {
        ntpRejectReason = '直连 NTP 应答偏移超过 5 分钟阈值已拦截，已回退后端权威时间';
        continue;
      }
      return (offsetMs, 'NTP($host)', null);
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
    final uri = backendTimeUri.replace(queryParameters: {'_ts': '$t0'});
    final resp = await client
        .get(uri, headers: {'Cache-Control': 'no-store'})
        .timeout(const Duration(milliseconds: 2500));
    sw.stop();
    if (resp.statusCode == 200) {
      final body = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
      final remoteMs = (body['epochMs'] as num?)?.toInt();
      if (remoteMs != null) {
        final year = DateTime.fromMillisecondsSinceEpoch(remoteMs, isUtc: true).year;
        if (year >= 2024 && year <= 2100) {
          final midLocal = t0 + (sw.elapsedMilliseconds ~/ 2);
          final src = (body['source'] as String?) ?? 'ServerNTP';
          var serverWarn = (body['warning'] as String?)?.trim() ?? '';
          if (serverWarn.isEmpty && body['calibrated'] == false) {
            serverWarn = '后端尚未完成标准时间校准，当前时间来自其本地时钟';
          }
          final warn = ntpRejectReason ??
              (serverWarn.isNotEmpty
                  ? serverWarn
                  : '直连 NTP 不可达或受网络限制，已回退后端标准时间');
          return (remoteMs - midLocal, '回退后端授时←$src', warn);
        }
      }
    }
  } catch (_) {}

  return null;
}

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'time_sync_native.dart'
    if (dart.library.js_interop) 'time_sync_web.dart';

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

/// Standalone Frontend Standard Time & Academic Week Service:
/// 1. Independently calibrates network standard time (NTP / RTT-compensated time) on startup;
/// 2. Automatically schedules daily re-calibration at 00:00:00 (Campus Midnight UTC+8);
/// 3. Computes authoritative Campus UTC+8 clock, current teaching week, and odd/even week parity.
class CampusTimeSync extends ChangeNotifier {
  int _offsetMs = 0;
  String _source = '本地时钟（待校准）';
  DateTime? _lastCalibratedUtc;
  bool _calibrating = false;
  Timer? _midnightTimer;
  Timer? _clockTickTimer;

  int get offsetMs => _offsetMs;
  String get source => _source;
  bool get isCalibrating => _calibrating;

  /// Authoritative calibrated UTC timestamp.
  DateTime get utcNow =>
      DateTime.now().toUtc().add(Duration(milliseconds: _offsetMs));

  /// Authoritative calibrated Campus Standard Time (UTC+8, stored in wall-clock fields).
  DateTime get campusNow {
    final shifted = utcNow.add(const Duration(hours: 8));
    return DateTime(
      shifted.year,
      shifted.month,
      shifted.day,
      shifted.hour,
      shifted.minute,
      shifted.second,
    );
  }

  DateTime get campusToday {
    final n = campusNow;
    return DateTime(n.year, n.month, n.day);
  }

  String get lastCalibratedText {
    final last = _lastCalibratedUtc;
    if (last == null) return '未校准';
    final c = last.add(const Duration(hours: 8));
    String pad(int v) => v.toString().padLeft(2, '0');
    return '${pad(c.hour)}:${pad(c.minute)}:${pad(c.second)}';
  }

  /// Aligns any date to Monday (00:00) of that week.
  static DateTime alignMonday(DateTime d) {
    final clean = DateTime(d.year, d.month, d.day);
    return clean.subtract(Duration(days: clean.weekday - 1));
  }

  /// Computes 1-based teaching week number from the semester's start date.
  int weekNumberOf(DateTime targetDate, DateTime semesterStart) {
    final startMon = alignMonday(semesterStart);
    final targetClean = DateTime(
      targetDate.year,
      targetDate.month,
      targetDate.day,
    );
    final diffDays = targetClean.difference(startMon).inDays;
    if (diffDays < 0) {
      return -((-diffDays - 1) ~/ 7 + 1);
    }
    return (diffDays ~/ 7) + 1;
  }

  /// Starts immediate startup calibration, 30-second UI clock ticker, and daily 00:00:00 midnight auto-calibration.
  void start({
    required Uri Function() timeEndpointBuilder,
    required http.Client client,
  }) {
    _clockTickTimer?.cancel();
    _clockTickTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      notifyListeners();
    });
    calibrateNow(
      timeEndpoint: timeEndpointBuilder(),
      client: client,
      trigger: 'startup',
    );
    _scheduleNextMidnightCalibration(
      timeEndpointBuilder: timeEndpointBuilder,
      client: client,
    );
  }

  void _scheduleNextMidnightCalibration({
    required Uri Function() timeEndpointBuilder,
    required http.Client client,
  }) {
    _midnightTimer?.cancel();
    final now = campusNow;
    final nextMidnight = DateTime(now.year, now.month, now.day + 1, 0, 0, 1);
    var wait = nextMidnight.difference(now);
    if (wait.inSeconds < 5) {
      wait = const Duration(hours: 24);
    }
    _midnightTimer = Timer(wait, () async {
      await calibrateNow(
        timeEndpoint: timeEndpointBuilder(),
        client: client,
        trigger: 'midnight-00:00',
      );
      _scheduleNextMidnightCalibration(
        timeEndpointBuilder: timeEndpointBuilder,
        client: client,
      );
    });
  }

  Future<void> calibrateNow({
    required Uri timeEndpoint,
    required http.Client client,
    String trigger = 'manual',
  }) async {
    if (_calibrating) return;
    _calibrating = true;
    notifyListeners();
    try {
      final result = await platformCalibrateStandardTime(timeEndpoint, client);
      if (result != null) {
        _offsetMs = result.$1;
        _source = result.$2;
        _lastCalibratedUtc = DateTime.now().toUtc().add(
          Duration(milliseconds: _offsetMs),
        );
      } else if (_lastCalibratedUtc == null) {
        _source = '本地标准时钟（离线回退）';
        _lastCalibratedUtc = DateTime.now().toUtc();
      }
    } finally {
      _calibrating = false;
      notifyListeners();
    }
  }

  /// Syncs fallback offset from `/api/state` only if standalone calibration hasn't succeeded yet.
  void absorbBackendFallback(dynamic serverEpochMs, String? backendSource) {
    if (_lastCalibratedUtc != null && !_source.contains('离线')) return;
    if (serverEpochMs is num) {
      final localMs = DateTime.now().toUtc().millisecondsSinceEpoch;
      _offsetMs = serverEpochMs.toInt() - localMs;
      _source = '同步后端授时(${backendSource ?? 'NTP'})';
      _lastCalibratedUtc = DateTime.now().toUtc().add(
        Duration(milliseconds: _offsetMs),
      );
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _midnightTimer?.cancel();
    _clockTickTimer?.cancel();
    super.dispose();
  }
}

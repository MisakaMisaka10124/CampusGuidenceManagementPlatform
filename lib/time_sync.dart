import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'time_sync_native.dart'
    if (dart.library.js_interop) 'time_sync_web.dart';

/// Standalone Frontend Standard Time & Academic Week Service:
/// 1. Independently calibrates network standard time (NTP / RTT-compensated time) on startup;
/// 2. Automatically schedules daily re-calibration at 00:00:00 (Campus Midnight UTC+8);
/// 3. Accepts authoritative backend clock correction whenever drift exceeds safety tolerance;
/// 4. Surfaces fallback/error warnings clearly to the UI.
class CampusTimeSync extends ChangeNotifier {
  static const int _backendCorrectionDriftThresholdMs = 1500;

  int _offsetMs = 0;
  String _source = '本地时钟（待校准）';
  String _warning = '';
  bool _usedFallback = false;
  DateTime? _lastCalibratedUtc;
  bool _calibrating = false;
  bool _disposed = false;
  Future<bool>? _inflight;
  Timer? _midnightTimer;
  Timer? _clockTickTimer;
  Uri Function()? _timeEndpointBuilder;
  http.Client? _client;
  DateTime? _lastDriftRecalibration;

  int get offsetMs => _offsetMs;
  String get source => _source;
  String get warning => _warning;
  bool get usedFallback => _usedFallback;
  bool get isCalibrating => _calibrating;
  DateTime? get lastCalibratedAt => _lastCalibratedUtc;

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

  /// Starts immediate startup calibration, 15-second UI clock ticker, and daily 00:00:00 midnight auto-calibration.
  void start({
    required Uri Function() timeEndpointBuilder,
    required http.Client client,
  }) {
    _timeEndpointBuilder = timeEndpointBuilder;
    _client = client;
    _clockTickTimer?.cancel();
    _clockTickTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      _notify();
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
    if (wait < const Duration(seconds: 1)) wait = const Duration(seconds: 1);
    _midnightTimer = Timer(wait, () async {
      if (_disposed) return;
      await calibrateNow(
        timeEndpoint: timeEndpointBuilder(),
        client: client,
        trigger: 'midnight-00:00',
      );
      if (_disposed) return;
      _scheduleNextMidnightCalibration(
        timeEndpointBuilder: timeEndpointBuilder,
        client: client,
      );
    });
  }

  /// Returns true when network/backend calibration succeeded, false when offline fallback was used.
  Future<bool> calibrateNow({
    required Uri timeEndpoint,
    required http.Client client,
    String trigger = 'manual',
  }) {
    return _inflight ??= _calibrate(timeEndpoint, client)
        .whenComplete(() => _inflight = null);
  }

  Future<bool> _calibrate(Uri timeEndpoint, http.Client client) async {
    _calibrating = true;
    _notify();
    try {
      final result = await platformCalibrateStandardTime(timeEndpoint, client);
      if (result != null) {
        _offsetMs = result.$1;
        _source = result.$2;
        _warning = (result.$3 ?? '').trim();
        _usedFallback = _warning.isNotEmpty || _source.contains('回退');
        _lastCalibratedUtc = DateTime.now().toUtc().add(
          Duration(milliseconds: _offsetMs),
        );
        return true;
      }
      _usedFallback = true;
      _warning = '网络授时与后端时间服务暂不可达，当前使用本地回退时钟';
      if (_lastCalibratedUtc == null) {
        _source = '本地标准时钟（离线回退）';
      }
      return false;
    } finally {
      _calibrating = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Accepts authoritative backend time from `/api/state`:
  /// - Always applies if uncalibrated or currently on offline fallback;
  /// - Also corrects previously calibrated frontend clocks if drift from backend exceeds 1.5s.
  void absorbBackendFallback(
    dynamic serverEpochMs,
    String? backendSource, [
    String? backendWarning,
    bool? backendCalibrated,
  ]) {
    if (serverEpochMs is! num) return;
    final remoteMs = serverEpochMs.toInt();
    final year = DateTime.fromMillisecondsSinceEpoch(remoteMs, isUtc: true).year;
    if (year < 2024 || year > 2100) return;

    final localMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final currentCalibratedMs = localMs + _offsetMs;
    final driftFromServerMs = (remoteMs - currentCalibratedMs).abs();
    final isOffline = _lastCalibratedUtc == null || _source.contains('离线');
    var serverWarn = (backendWarning ?? '').trim();
    // 后端自己没校准成功时，它的时间只是本地时钟，不能当作「已校准」展示
    if (serverWarn.isEmpty && backendCalibrated == false) {
      serverWarn = '后端尚未完成标准时间校准，当前时间来自其本地时钟';
    }
    // 后端自己没校准时，只在前端也没有任何网络授时结果时才吸收，避免覆盖更可信的 NTP / Web 授时
    final backendUntrusted =
        backendCalibrated == false || (backendSource ?? '').contains('Offline');
    if (backendUntrusted && !isOffline) {
      if (_source.contains('后端') && serverWarn != _warning) {
        _warning = serverWarn;
        _usedFallback = _warning.isNotEmpty;
        _notify();
      }
      return;
    }

    // 已校准时 state 的 epochMs 没有往返补偿，直接写偏移会把传输延迟算进去；改走带补偿的重新校准（10 分钟最多一次）
    final builder = _timeEndpointBuilder;
    final client = _client;
    if (!isOffline &&
        driftFromServerMs > _backendCorrectionDriftThresholdMs &&
        builder != null &&
        client != null) {
      final last = _lastDriftRecalibration;
      final nowUtc = DateTime.now().toUtc();
      if (last == null || nowUtc.difference(last) > const Duration(minutes: 10)) {
        _lastDriftRecalibration = nowUtc;
        calibrateNow(timeEndpoint: builder(), client: client, trigger: 'drift');
      }
      return;
    }

    if (isOffline || driftFromServerMs > _backendCorrectionDriftThresholdMs) {
      _offsetMs = remoteMs - localMs;
      final tag = backendSource?.isNotEmpty == true ? backendSource! : 'NTP';
      _source = isOffline ? '同步后端授时($tag)' : '后端权威纠偏($tag)';
      _warning = serverWarn.isNotEmpty
          ? serverWarn
          : (!isOffline ? '已按后端权威时间完成纠偏（消除 ${driftFromServerMs}ms 偏差）' : '');
      _usedFallback = _warning.isNotEmpty;
      _lastCalibratedUtc = DateTime.now().toUtc().add(
        Duration(milliseconds: _offsetMs),
      );
      _notify();
    } else if (serverWarn != _warning && _source.contains('后端')) {
      _warning = serverWarn;
      _usedFallback = _warning.isNotEmpty;
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _midnightTimer?.cancel();
    _clockTickTimer?.cancel();
    super.dispose();
  }
}

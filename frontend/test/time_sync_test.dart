import 'package:campus_atlas/time_sync.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;

  test('后端自己未校准时，前端不把它当作已校准授时', () {
    final sync = CampusTimeSync();
    sync.absorbBackendFallback(nowMs, 'SystemClock(OfflineFallback)', '', false);
    expect(sync.usedFallback, isTrue);
    expect(sync.warning, isNotEmpty);
  });

  test('后端已校准且无警告时，不显示回退提示', () {
    final sync = CampusTimeSync();
    sync.absorbBackendFallback(nowMs, 'NTP(pool.ntp.org)', '', true);
    expect(sync.usedFallback, isFalse);
    expect(sync.warning, isEmpty);
  });
}

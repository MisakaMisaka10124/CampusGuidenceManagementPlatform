import 'package:campus_atlas/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('数值解析容错', () {
    expect(safeInt(double.nan, 7), 7);
    expect(safeInt(double.infinity, 7), 7);
    expect(safeInt(' 12.6 '), 13);
    expect(safeDouble('abc', 1.5), 1.5);
    expect(safeStr('   ', '无'), '无');
  });

  test('时刻显示钳制在一天内', () {
    expect(clock(-30), '00:00');
    expect(clock(1500), '24:00');
    expect(clock(615), '10:15');
  });

  test('不带时区的时间戳按原样显示', () {
    expect(formatTimestamp('2026-12-24T10:05:00'), '2026-12-24 10:05');
    expect(formatTimestamp('2026-12-24T02:05:00Z'), '2026-12-24 10:05');
    expect(formatTimestamp('2026-12-24T10:05:00+08:00'), '2026-12-24 10:05');
  });

  test('默认预约时段', () {
    expect(defaultBookingSlot(DateTime(2026, 12, 24, 7, 10)), (DateTime(2026, 12, 24), 480));
    expect(defaultBookingSlot(DateTime(2026, 12, 24, 14, 1)), (DateTime(2026, 12, 24), 870));
    expect(defaultBookingSlot(DateTime(2026, 12, 24, 22, 30)), (DateTime(2026, 12, 24), 1350));
    expect(defaultBookingSlot(DateTime(2026, 12, 24, 22, 31)), (DateTime(2026, 12, 25), 480));
    expect(defaultBookingSlot(DateTime(2026, 12, 31, 23, 50)), (DateTime(2027, 1, 1), 480));
  });
}

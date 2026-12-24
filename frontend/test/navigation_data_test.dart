import 'package:campus_atlas/navigation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, dynamic> nav(List<Map<String, dynamic>> points) => {
    'entrances': {
      'main': [-20, -180],
    },
    'assemblyPoints': points,
  };

  test('默认数据首次下发不算变化', () {
    final defaults = CampusNavigator.safeAssemblyPoints;
    expect(defaults.first['id'], 'track');
  });

  test('不合法数据整份忽略', () {
    final before = CampusNavigator.safeAssemblyPoints;
    expect(CampusNavigator.applyNavigationData(null), isFalse);
    expect(CampusNavigator.applyNavigationData(nav([])), isFalse);
    expect(
      CampusNavigator.applyNavigationData(
        nav([
          {'id': 'far', 'name': '越界', 'x': 99999, 'z': 0},
        ]),
      ),
      isFalse,
    );
    expect(
      CampusNavigator.applyNavigationData(
        nav([
          {'id': 'a', 'name': 'A', 'x': 0, 'z': 0},
          {'id': 'a', 'name': 'B', 'x': 4, 'z': 4},
        ]),
      ),
      isFalse,
    );
    expect(CampusNavigator.safeAssemblyPoints, same(before));
  });

  test('新数据替换并报告变化，重复下发不再报告', () {
    final data = nav([
      {'id': 'gate', 'name': '南门集结点', 'x': 10, 'z': 20},
    ]);
    expect(CampusNavigator.applyNavigationData(data), isTrue);
    expect(CampusNavigator.safeAssemblyPoints.single['id'], 'gate');
    expect(CampusNavigator.entranceOf('main', const {}), [-20.0, -180.0]);
    expect(CampusNavigator.applyNavigationData(data), isFalse);
  });
}

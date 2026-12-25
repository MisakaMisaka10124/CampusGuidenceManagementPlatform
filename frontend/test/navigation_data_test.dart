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

  test('无效集结点不生成疏散通道', () {
    List<List<List<double>>> build(String point) =>
        CampusNavigator.buildEvacuationRoutes(
          incidentBuilding: {'id': 'b1', 'x': -60, 'z': -120},
          assemblyPointId: point,
          blockRadius: 4,
          buildings: const [],
        );
    expect(build('${CampusNavigator.safeAssemblyPoints.first['id']}'), isNotEmpty);
    expect(build('no-such-point'), isEmpty);
  });

  test('路线相邻点不重复', () {
    for (final (a, b) in [
      ([-20.0, -180.0], [60.0, 40.0]),
      ([0.0, 0.0], [3.0, 2.0]),
      ([-100.0, 50.0], [120.0, -60.0]),
    ]) {
      final pts = CampusNavigator.findRouteByAnchors(a, b);
      for (var i = 1; i < pts.length; i++) {
        final same = pts[i][0] == pts[i - 1][0] && pts[i][2] == pts[i - 1][2];
        expect(same, isFalse, reason: '第 $i 个点与前一个点重复');
      }
    }
  });
}

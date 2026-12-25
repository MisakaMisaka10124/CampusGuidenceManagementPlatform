import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// High-precision 4m campus road, plaza, footpath & bridge navigation solver.
/// All 63 building footprints and river water are hard-blocked; routes follow road centerlines.
class CampusNavigator {
  static const double _gx0 = -396.0, _gz0 = -336.0, _step = 4.0;
  static const int _nx = 177, _nz = 217;

  // 建筑入口与集结点的内置默认值，与后端 CampusNavigationData.Default 一致；
  // 运行时以 /api/state.navigation 为准（applyNavigationData）
  static const Map<String, List<double>> _defaultEntrances = {
    'main': [-20.0, -180.0],
    'east': [88.0, -184.0],
    'west': [-92.0, -244.0],
    'arts': [108.0, 224.0],
    'dining': [164.0, 276.0],
    'home': [-68.0, 152.0],
    'dorm2': [28.0, 176.0],
    'home3': [-48.0, 352.0],
    'dorm4': [20.0, 364.0],
    'home5': [28.0, 416.0],
    'cafe': [-144.0, 312.0],
    'track': [-256.0, -308.0],
    'courts': [184.0, 480.0],
  };

  static const String _rleBase64 =
    'IQACDRUABw0XABJRagACDRgABw0UABVRZwADDRkABw0SABdRZgACDRsABw0BWg8AGlFjAAINHgAHDQFaDAAcUWIAAg0fAAUN'
    'A1oKAB9RXwACDSEAAw0GWgcAIVFdAAQNHQAIDQZaBAAkUVsABQ0bAAsNBVoCACZRWQAHDRgADg0FWilRVwAEDQEABA0VABEN'
    'AloqUVYAAw0FAAMNEwATDSpRVwACDQcABA0QABYNJ1ExAAENJQACDQoAAw0OABgNJVExAAENJAADDQwABA0LABsNIlExAAEN'
    'JAACDRAAAw0JAB0NIFExAAINIwACDRIABA0GACANHVExAAINIgADDRQABA0DAAUNAQAdDRtRMQACDSIAAg0YAAkNAgAeDRlR'
    'MQADDSEAAg0aAAoNAQAfDRZRMQADDSAAAw0bAAoNAQAgDRRRMQADDSAAAg0bAAQNDQAeDRFRMgADDR8ABA0ZAAQNDQAhDQ5R'
    'MgADDR4ABQ0YAAUNDgADDQIAHQ0MUTIAAw0bAAUNGwAFDQ8AAg0CAAINAgAcDQlRMwADDRcABQ0BAAINGwAEDRAABQ0EAB0N'
    'B1EzAAMNFAAFDQMAAw0aAAUNEQAFDQYAHQ0EUQFaMgADDREABQ0GAAINGwAEDRIACQ0DAB4NAQAEWjEAAw0NAAUNCQACDRoA'
    'BQ0SAC0NBVouAAYNBwAFDQsAAw0aAAQNEwAvDQEABFoBDSsACQ0BAAUNDgACDRsAAw0UADINAVoDDS0ACg0QAAINGgADDRUA'
    'FQ0CAB0NAVoCDS8ACg0MAAMNGgADDRUAFQ0GABkNAVgBAAINMgAJDQkAAg0aAAQNEAAdDQQAGA0DAAMNMwAKDQUAAg0aAAMN'
    'EQAeDQMAGA0EAAMNNgAJDQEAAg0bAAMNEQAjDQIAFA0FAAQNAS02AAkNGgAEDRkAMQ0IAAQNNwAJDRcABA0bAB4NAwAODQoA'
    'BA04AAgNFAAFDSAAFw0FAA4NDQAEDTgABw0SAAUNIgAQDQsAAQ0DAAkNDwAEDTgACA0PAAQNDQADDRUADg0RAAcNEgAEDTYA'
    'CQ0MAAUNDAAEDRcADA0OAAINAQAHDRQABA01AAsNCQAEDQwABQ0YAAsNDgAKDRcABA02AAkNBwAEDQsABg0bAAgNDwAIDRoA'
    'BA02AAkNBQAEDQoABw0eAAUNDwAFDR8ABA03AAkNAQAFDQoACA0fAAMNDwAFDSIABA03AA0NCAAKDR8AAg0PAAUNJAAEDTcA'
    'Cw0IAA4NGwACDQ8ABQ0nAAQNNwAIDQgAEQ0YAAINDwAFDSkABA02AAcNBwATDSgABQ0sAAENNQAjDScABA1jACYNIwAFDWMA'
    'Ag0BACUNIQAEDWMAAw0EABENAwATDRsABQ1jAAMNBgAPDQYAEg0JAAMNDQAFDWMAAw0RAAUNBwASDQYABQ0MAAQNYwADDRQA'
    'BQ0IABoNDAAEDWMAAg0YAAUNBwAYDQwAAw1jAAMNGgAFDQgAFQ0MAAMNYwADDR0ABQ0HABINDAAEDWMAAg0gAAUNCAAPDQwA'
    'Aw1jAAMNIwAFDQoACg0LAAQNYwADDSUABQ0IAAkNCwAEDWMAAw0pAAUNBQAJDQoABQ1jAAMNKwAFDQMACA0LAAUNYwADDS4A'
    'DQ0LAAQNYwADDTIACg0KAAUNYwADDTQACA0JAAYNYwACDTUACA0IAAYNGQAcDS4AAw01AAgNBwAHDRQAIQ0uAAMNNQAVDREA'
    'CA1GAAIdAwACDTgAEw0KAAENAQAIDUsAAiYCAAEPAg07ABANCAAHDVAAAioBAAElAR8BGQETRQADDQoABA1UAAI4AQABNAEu'
    'ASgBIkQABA0IAAMNVwACPAEAAUIBPQE3RQADDQgAAw1YAAJKAUYBRQFEAUNEAAQNBgADDVoAAk4BSAFHAUZFAAQNBQADDVsA'
    'AlwBSgFJAUhFAAMNBAADDV0AAmACS0UABA0DAAINXwACbgFNAUxFAAQNAQADDWAAAnIBTgFNRQAGDWIAAoABT0UABg1iAAFP'
    'AoQBT0UABA1kAAFPAolFAAQNZQABTwKERQAEDWQAAk4Cd0UAAw1kAAJNAU4CckQABA1kAAFLAUwBTQJlRAABFQEPAQ1ZAAEN'
    'CwABSgJLAmA/AAIdAgABKgEkAR4BGFgABQ0IAAFIAUkBSgJTPwACKQIAATkBMwEtASdYAAINAwADDQQAAUUBRgFHAUgCTj8A'
    'AiwCAAFDAUEBPVgAAw0FAAINAwABQwFEAkUCQT8AAjgBAAFGAUUBRAFDWAADDQcAAQ0BAAExATcBPQFCAQ0CPD8AAjwBAAJH'
    'AUYBRVgAAw0HAAENAQABIgEoAw0CLz8AAkcBSgFJAkhZAAMNCAABDQESAw0BAAIqPwADSwJKAUlZAAMNCAAEDQIAAh0/AAJX'
    'AkwBS1sABA0GAAMNAwACHT8AAloCTQFMXAAMDUQAAmYCTl8ACg1EAAJqAU8BTmQACQ1AAAJ1Ak9nAAkNPQACeQFPawAIDToA'
    'AU8CdQFPbgAHDTcAAk8CcXIABg01AAJOAmZ0AAUNNAABTQFOAmJ2AAQNMwACTQJXdgAGDTAAAksBTAJTdQACDQIABQ0uAAJK'
    'AUsCR3UAAg0DAAYNKwABRwFIAkkCQ3UAAg0EAAcNKQACRgFHAUgCOHUAAg0GAAgNJgACRAFFAQACNHUAAQ0KAAcNIwABOgE/'
    'AUIBQwEAAil0AAINDAAGDSIAASoBMAE2ATwBAAIldAACDQ4ABg0fAAEVARsBIQEnAgACHXQAAg0QAAYNHQACDQESARh4AAIN'
    'EgALDRYAAw15AAINFAAQDQ4ABA15AAENFgAUDQkAAw15AAINFgACDQgADQ0FAAQNeQACDRYAAw0JAAINAwAJDQIABA15AAIN'
    'FgADDQkAAg0GAAsNegACDRYAAw0JAAINCQAIDXoAAg0WAAMNFQAKDXcAAQ0XAAMNFAAODXMAAg0XAAQNEgAFDQQACA1xAAIN'
    'FwAEDRIABQ0HAAgNbgACDRcABA0SAAYNCAAJDWsAAg0XAAQNEgAGDQgAAQ0DAAkNZwACDRcABA0SAAYNEQAHDWQAAQ0ZAAIN'
    'FQAEDREACg1gAAINGQACDRUABA0RAAMNAQAJDV0AAg0ZAAINFQAEDREAAw0DAAoNWgACDRkAAg0VAAQNEQADDQMAAQ0DAAkN'
    'VwACDRkAAg0VAAQNEQADDQMAAg0DAAENAQAKDVMAAQ0aAAINEwABDQEABA0RAAENBgACDQEAAg0FAAgNUAACDRoAAw0SAAEN'
    'AQAEDREAHQ1MAAINGgAEDREAAQ0BAAQNEQAhDUgAAg0aAAQNEQABDQEABA0RABcNAQAODUMAAg0aAAQNBwADDQcAAQ0BAAQN'
    'EQAXDQEAAw0DAA0NPgACDRoAAw0HAAUNBgABDQEABA0RABcNAQADDQcADA07AAENGwADDQcABQ0GAAENAQAEDREADQ0FAAUN'
    'AQADDQwADA01AAINGwADDQcABQ0GAAENAQAEDRIAAw0PAAkNDwAKDTMAAg0aABwNKAAFDRMACA0xAAINGgAcDSgABQ0WAAgN'
    'LgACDRoAAw0VAAQNKAAFDRkABQ0uAAENGwACDRYABA0HAAMNHgAFDRsAAw0tAAINGgADDRYABA0GAAUNHQAFDQ4ADA0BAAMN'
    'LQACDRkAAw0XAAQNBgAEDR4ABQ0OAAwNAQADDS0AAg0ZAAMNFwAUDRgABQ0OAAwNAQADDS0AAg0YAAMNGAAVDRcABQ0OAAwN'
    'AQADDS0AAg0YAAINGQAEDSgABQ0OAAwNAQADDS0AAQ0YAAMNGQAEDSgABQ0OAAwNAQADDSwAAg0YAAINGgAEDSgABQ0OAAwN'
    'AQADDSwAAg0YAAINGgAEDSkAAw0PAAwNAQADDSwAAg0YAAINGgAEDSkAAw0PAAwNAQADDSwAAg0YAAINGgAEDSkAAg0QAAwN'
    'AQADDSwAAQ0ZAAINGgAEDSkAAg0QAAwNAQADDSwAAQ0ZAAMNGQAEDSkAAw0PAAwNAQADDSsAAg0ZAAMNGQAEDSkAAw0PAAwN'
    'AQADDSsAAg0aAAINGQAEDRAAAQ0YAAMNDwAMDQEAAw0rAAINGAAyDRgAAw0PAAwNAQADDSsAAg0WADQNGAADDQ8AEA0rAAIN'
    'FgACDQMAAw0XAAQNEAABDRgABA0PAAsNAQADDSsAAQ0XAAINBAACDQoAGQ0IAAENGAAEDR0AAQ0rAAENFwACDQQAAw0NABUN'
    'CAABDRgADw0SAAENKgACDRcAAg0FAAINDQAVDSEAAw0LAAINEAACDSoAAg0XAAINBQADDQwAFQ0hAAMNCwACDRAAAg0qAAIN'
    'FwACDQYAAw0LABUNIQADDQsAAg0QAAINKgACDRMAAg0CAAINBwACDQsAFQ0hAAMNCwACDRAAAg0qAAINEwACDQIAAg0HAAIN'
    'CwAVDSEAAw0LAAINEAACDSoAJQ0KABUNIQADDQsAAg0RAAENKgAVDQoABg0KABUNIQAHDQcAAg0RAAENKgABDRIAAg0OAAIN'
    'CgAVDSEABw0HAAINEQABDSoAAQ0SAAINDgACDQoAFQ0hAAMNCwACDREAAQ0qAAENEgACDQ4AAg0KABUNIQADDQsAAg0RAAEN'
    'KQACDRIAAw0NAAINCgAVDSEAAw0LAAINEAACDSkAAg0SAAMNDQACDQsAEw0iAAMNCwACDREAAQ0pAAENEwADDQ0AAg0LABIN'
    'IwADDQsAAg0RAAENKAACDRMAAw0NAAINQAADDQsAAg0RAAENKAACDRMAAw0NAAUNPQADDQsAAg0QAAINJwACDRQAFQ0jAAEN'
    'GQADDQsAAg0RAAENJwACDRQAFg0hAAMNGAADDQsAAg0RAAENJwACDRQAAg0OAAgNHQAFDRgAAw0LAAINEQABDSYAAg0VAAIN'
    'DgAJDRsABw0XACINJgACDRUAAg0OAAoNGQBBDSYAAg0VAAINDgBKDRgAAg0mAAINFQACDQ4AKQ0BAAENDgABDQgAAw0dAAIN'
    'JgACDRUAAg0OAAMNEAAHDQcAAQ0IAAENDgABDQgAAw0dAAINJgACDRUAAg0OAAMNEAAHDRAAAQ0OAAENCAADDR0AAg0nAAEN'
    'FQACDQ4AAw0QAAYNIAABDQgAAw0dAAINJwACDQoAAg0IAAINDgADDRAABg0pAAMNHQACDSgAAg0KAAQNBQACDQ4AAw0QAAYN'
    'KQADDR0AAg0oAAINDgAHDQ8AAg0QAAYNKQAIDRgAAg0pAAINEAAEDQ8AAg0QAAYNKQAIDRgAAg0qAAMNEAACDQ8AAg0QAAYN'
    'KQADDR0AAg0rAAYNDAACDQ8AAg0QAAYNKQADDR0AAg0sAAkNCAACDQ8AAg0QAAYNKQADDR0AAg0yAAcNBAACDQ8AAg0QAAYN'
    'KQADDR0AAg02AAYNAQACDQ4AAw0QAAYNKQADDR0AAg06AAYNDQADDRAABg0pAAMNHQACDT0ABw0JAAMNEAAGDSkAAw0dAAIN'
    'QQAHDQUAAg0RAAYNKQADDR0AAg1GAAYNAQACDRMABA0pAAMNBAABDRgAAw1JAAYNEgACDSsACA0YAAMNTQAGDQ4AAg0rAAMN'
    'HQADDVAABw0KAAINKwADDR0AAw1UAAcNBgADDSoAAw0dAAMNWAAGDQQAAg0qAAMNHQADDVwACA0qAAMNHQADDV8ABg0pAAMN'
    'HQADDWEABA0pAAMNHgACDWMAAg0pAAMNHgACDY4AAw0eAAINjgAIDRkAAg2OAAgNGQACDY8AAg0eAAINAwA=';

  static Uint8List? _grid;
  static Float32List? _clearancePenalty;
  static final Map<String, List<List<double>>> _routeCache = {};

  /// 建筑数据变化后调用：旧缓存里的通道是按旧坐标算的，不能继续复用。
  static void clearCache() => _routeCache.clear();

  static Uint8List _ensureGrid() {
    if (_grid != null) return _grid!;
    final rle = base64Decode(_rleBase64);
    final g = Uint8List(_nx * _nz);
    int out = 0;
    for (int i = 0; i + 1 < rle.length; i += 2) {
      final count = rle[i], val = rle[i + 1];
      for (int k = 0; k < count && out < g.length; k++) {
        g[out++] = val;
      }
    }
    _grid = g;
    final pen = Float32List(_nx * _nz);
    for (int z = 0; z < _nz; z++) {
      for (int x = 0; x < _nx; x++) {
        final idx = z * _nx + x;
        if (g[idx] == 0) continue;
        double p = 0;
        for (int dz = -2; dz <= 2; dz++) {
          for (int dx = -2; dx <= 2; dx++) {
            if (dx == 0 && dz == 0) continue;
            final nx = x + dx, nz = z + dz;
            final blocked =
                nx < 0 || nx >= _nx || nz < 0 || nz >= _nz || g[nz * _nx + nx] == 0;
            if (blocked) {
              p += (dx.abs() <= 1 && dz.abs() <= 1) ? 0.28 : 0.08;
            }
          }
        }
        pen[idx] = p;
      }
    }
    _clearancePenalty = pen;
    return g;
  }

  static bool _walkable(int x, int z) =>
      x >= 0 && x < _nx && z >= 0 && z < _nz && _ensureGrid()[z * _nx + x] > 0;

  static bool _worldWalkable(double wx, double wz) {
    final fx = (wx - _gx0) / _step;
    final fz = (wz - _gz0) / _step;
    return _walkable(fx.floor(), fz.floor()) &&
        _walkable(fx.ceil(), fz.floor()) &&
        _walkable(fx.floor(), fz.ceil()) &&
        _walkable(fx.ceil(), fz.ceil());
  }

  static double _heightAt(int x, int z) {
    final v = _ensureGrid()[z * _nx + x];
    return v == 0 ? 0.8 : ((v - 1) / 40.0) + 0.55;
  }

  static (int, int) _nearestWalkable(double wx, double wz) {
    final g = _ensureGrid();
    int bestX = 0, bestZ = 0;
    double bestD = double.infinity;
    for (int z = 0; z < _nz; z++) {
      final cz = _gz0 + z * _step;
      for (int x = 0; x < _nx; x++) {
        if (g[z * _nx + x] == 0) continue;
        final cx = _gx0 + x * _step;
        final d = (cx - wx) * (cx - wx) + (cz - wz) * (cz - wz);
        if (d < bestD) {
          bestD = d;
          bestX = x;
          bestZ = z;
        }
      }
    }
    return (bestX, bestZ);
  }

  static bool _lineOfSight(int x0, int z0, int x1, int z1) {
    final pen = _clearancePenalty!;
    final dist = math.sqrt((x1 - x0) * (x1 - x0) + (z1 - z0) * (z1 - z0));
    final steps = (dist * 3.0).ceil();
    if (steps <= 1) return _walkable(x1, z1);
    for (int i = 1; i < steps; i++) {
      final t = i / steps;
      final fx = x0 + (x1 - x0) * t;
      final fz = z0 + (z1 - z0) * t;
      final xL = fx.floor(), xH = fx.ceil();
      final zL = fz.floor(), zH = fz.ceil();
      if (!_walkable(xL, zL) ||
          !_walkable(xH, zL) ||
          !_walkable(xL, zH) ||
          !_walkable(xH, zH)) {
        return false;
      }
      final ix = fx.round(), iz = fz.round();
      if (pen[iz * _nx + ix] > 1.35) return false;
    }
    return true;
  }

  static const List<Map<String, dynamic>> _defaultAssemblyPoints = [
    {'id': 'track', 'name': '西侧田径场集结点', 'x': -256.0, 'z': -308.0},
    {'id': 'courts', 'name': '南侧篮球场集结点', 'x': 184.0, 'z': 480.0},
    {'id': 'north_plaza', 'name': '北大门广场集结点', 'x': 4.0, 'z': -290.0},
  ];

  static Map<String, List<double>> _entrances = _defaultEntrances;
  static List<Map<String, dynamic>> _assemblyPoints = _defaultAssemblyPoints;
  static String _navSignature = '';

  static List<Map<String, dynamic>> get safeAssemblyPoints => _assemblyPoints;

  static bool _inGrid(double x, double z) =>
      x.isFinite &&
      z.isFinite &&
      x >= _gx0 &&
      x <= _gx0 + (_nx - 1) * _step &&
      z >= _gz0 &&
      z <= _gz0 + (_nz - 1) * _step;

  static double? _num(dynamic v) => v is num ? v.toDouble() : null;

  /// 采用后端下发的入口与集结点；数据缺失或任一项不合法时整份忽略、保留当前值。
  /// 返回 true 表示数据确有变化（已清空路线缓存，调用方应重算进行中的疏散推演）。
  static bool applyNavigationData(Object? raw) {
    if (raw is! Map) return false;
    final ents = raw['entrances'];
    final pts = raw['assemblyPoints'];
    if (ents is! Map || pts is! List || pts.isEmpty) return false;
    final entrances = <String, List<double>>{};
    for (final e in ents.entries) {
      final v = e.value;
      if (v is! List || v.length != 2) return false;
      final x = _num(v[0]), z = _num(v[1]);
      if (x == null || z == null || !_inGrid(x, z)) return false;
      entrances['${e.key}'] = [x, z];
    }
    final points = <Map<String, dynamic>>[];
    final ids = <String>{};
    for (final p in pts) {
      if (p is! Map) return false;
      final id = p['id'], name = p['name'];
      final x = _num(p['x']), z = _num(p['z']);
      if (id is! String || id.isEmpty || name is! String || name.isEmpty) {
        return false;
      }
      if (x == null || z == null || !_inGrid(x, z) || !ids.add(id)) {
        return false;
      }
      points.add({'id': id, 'name': name, 'x': x, 'z': z});
    }
    final sig = jsonEncode({'e': entrances, 'p': points});
    if (sig == _navSignature) return false;
    final first = _navSignature.isEmpty;
    _navSignature = sig;
    _entrances = entrances;
    _assemblyPoints = points;
    _routeCache.clear();
    // 首次下发与内置默认值相同的情况很常见，不算变化
    return !(first &&
        jsonEncode({'e': _defaultEntrances, 'p': _defaultAssemblyPoints}) ==
            sig);
  }

  static List<double> entranceOf(String id, Map<String, dynamic> b) {
    final fixed = _entrances[id];
    if (fixed != null) return fixed;
    return [
      ((b['x'] as num?) ?? 0).toDouble(),
      ((b['z'] as num?) ?? 0).toDouble(),
    ];
  }

  static List<List<double>> findRoute(
    String fromId,
    String toId,
    Map<String, dynamic> fromB,
    Map<String, dynamic> toB,
  ) {
    if (fromId == toId || fromB.isEmpty || toB.isEmpty) return const [];
    return findRouteByAnchors(
      entranceOf(fromId, fromB),
      entranceOf(toId, toB),
      cacheTag: '$fromId->$toId',
    );
  }

  static List<List<double>> findRouteByAnchors(
    List<double> startAnchor,
    List<double> endAnchor, {
    String? cacheTag,
    List<double>? avoidCenter,
    double avoidRadius = 0,
  }) {
    final avoidKey = (avoidCenter != null && avoidRadius > 0)
        ? '|av:${avoidCenter[0].toStringAsFixed(2)},${avoidCenter[1].toStringAsFixed(2)},${avoidRadius.toStringAsFixed(2)}'
        : '';
    final cacheKey =
        '${cacheTag ?? ''}@${startAnchor[0].toStringAsFixed(1)},${startAnchor[1].toStringAsFixed(1)}->${endAnchor[0].toStringAsFixed(1)},${endAnchor[1].toStringAsFixed(1)}$avoidKey';
    final cached = _routeCache[cacheKey];
    if (cached != null) return cached;

    _ensureGrid();
    final pen = _clearancePenalty!;
    final (sx, sz) = _nearestWalkable(startAnchor[0], startAnchor[1]);
    final (gx, gz) = _nearestWalkable(endAnchor[0], endAnchor[1]);
    final startIdx = sz * _nx + sx;
    final goalIdx = gz * _nx + gx;
    final hasAvoid = avoidCenter != null && avoidRadius > 0;
    final avX = hasAvoid ? avoidCenter[0] : 0.0;
    final avZ = hasAvoid ? avoidCenter[1] : 0.0;
    final avR2 = avoidRadius * avoidRadius;

    final total = _nx * _nz;
    final gScore = Float64List(total)..fillRange(0, total, double.infinity);
    final parent = Int32List(total)..fillRange(0, total, -1);
    final closed = Uint8List(total);
    gScore[startIdx] = 0.0;

    final heapNodes = <int>[startIdx];
    final heapF = <double>[_octile(sx, sz, gx, gz)];

    void push(int node, double f) {
      heapNodes.add(node);
      heapF.add(f);
      int i = heapNodes.length - 1;
      while (i > 0) {
        final p = (i - 1) >> 1;
        if (heapF[p] <= heapF[i]) break;
        final tn = heapNodes[p];
        heapNodes[p] = heapNodes[i];
        heapNodes[i] = tn;
        final tf = heapF[p];
        heapF[p] = heapF[i];
        heapF[i] = tf;
        i = p;
      }
    }

    int pop() {
      final top = heapNodes[0];
      final lastN = heapNodes.removeLast();
      final lastF = heapF.removeLast();
      if (heapNodes.isNotEmpty) {
        heapNodes[0] = lastN;
        heapF[0] = lastF;
        int i = 0;
        final n = heapNodes.length;
        while (true) {
          int best = i;
          final l = (i << 1) + 1, r = l + 1;
          if (l < n && heapF[l] < heapF[best]) best = l;
          if (r < n && heapF[r] < heapF[best]) best = r;
          if (best == i) break;
          final tn = heapNodes[i];
          heapNodes[i] = heapNodes[best];
          heapNodes[best] = tn;
          final tf = heapF[i];
          heapF[i] = heapF[best];
          heapF[best] = tf;
          i = best;
        }
      }
      return top;
    }

    const dirs = [
      (-1, 0, 1.0),
      (1, 0, 1.0),
      (0, -1, 1.0),
      (0, 1, 1.0),
      (-1, -1, 1.4142),
      (1, -1, 1.4142),
      (-1, 1, 1.4142),
      (1, 1, 1.4142),
    ];

    while (heapNodes.isNotEmpty) {
      final cur = pop();
      if (closed[cur] == 1) continue;
      closed[cur] = 1;
      if (cur == goalIdx) break;
      final cx = cur % _nx, cz = cur ~/ _nx;
      for (final (dx, dz, stepCost) in dirs) {
        final nx = cx + dx, nz = cz + dz;
        if (!_walkable(nx, nz)) continue;
        if (dx != 0 &&
            dz != 0 &&
            (!_walkable(cx + dx, cz) || !_walkable(cx, cz + dz))) {
          continue;
        }
        final nIdx = nz * _nx + nx;
        if (closed[nIdx] == 1) continue;
        double hazardPenalty = 0.0;
        if (hasAvoid) {
          final wx = _gx0 + nx * _step;
          final wz = _gz0 + nz * _step;
          final dAv2 = (wx - avX) * (wx - avX) + (wz - avZ) * (wz - avZ);
          if (dAv2 < avR2) {
            // Allow evacuees starting inside the incident zone to exit radially while strongly penalizing routing back through it
            final dStart2 =
                (wx - startAnchor[0]) * (wx - startAnchor[0]) +
                (wz - startAnchor[1]) * (wz - startAnchor[1]);
            hazardPenalty = dStart2 < 256.0 ? 2.5 : 42.0;
          }
        }
        final tentative =
            gScore[cur] + stepCost * (1.0 + pen[nIdx] + hazardPenalty);
        if (tentative < gScore[nIdx]) {
          gScore[nIdx] = tentative;
          parent[nIdx] = cur;
          push(nIdx, tentative + _octile(nx, nz, gx, gz));
        }
      }
    }

    // Never fall back to a straight line cutting across buildings or rivers (N10)
    if (parent[goalIdx] == -1 && startIdx != goalIdx) {
      _routeCache[cacheKey] = const [];
      return const [];
    }

    final cells = <(int, int)>[];
    int trace = goalIdx;
    while (trace != -1) {
      cells.add((trace % _nx, trace ~/ _nx));
      if (trace == startIdx) break;
      trace = parent[trace];
    }
    final ordered = cells.reversed.toList();

    final simplified = <(int, int)>[ordered.first];
    int anchor = 0;
    while (anchor < ordered.length - 1) {
      int furthest = anchor + 1;
      final limit = math.min(ordered.length - 1, anchor + 6);
      for (int probe = limit; probe > anchor + 1; probe--) {
        if (_lineOfSight(
          ordered[anchor].$1,
          ordered[anchor].$2,
          ordered[probe].$1,
          ordered[probe].$2,
        )) {
          furthest = probe;
          break;
        }
      }
      simplified.add(ordered[furthest]);
      anchor = furthest;
    }

    var pts = <List<double>>[
      for (final (ix, iz) in simplified)
        [_gx0 + ix * _step, _heightAt(ix, iz), _gz0 + iz * _step],
    ];

    // Verify full corner chord walkability (start, midpoint, and end of bevel) so corners never clip obstacles
    if (pts.length >= 3) {
      final smooth = <List<double>>[pts.first];
      for (int i = 0; i < pts.length - 1; i++) {
        final a = pts[i], b = pts[i + 1];
        final segLen = math.sqrt(
          (b[0] - a[0]) * (b[0] - a[0]) + (b[2] - a[2]) * (b[2] - a[2]),
        );
        if (segLen > 8.0) {
          final p1x = a[0] * 0.75 + b[0] * 0.25, p1z = a[2] * 0.75 + b[2] * 0.25;
          final p2x = a[0] * 0.25 + b[0] * 0.75, p2z = a[2] * 0.25 + b[2] * 0.75;
          bool bevelSafe = _worldWalkable(p1x, p1z) && _worldWalkable(p2x, p2z);
          if (bevelSafe && smooth.length > 1) {
            final prev = smooth.last;
            final midX = (prev[0] + p1x) * 0.5, midZ = (prev[2] + p1z) * 0.5;
            if (!_worldWalkable(midX, midZ)) bevelSafe = false;
          }
          if (bevelSafe) {
            smooth.add([p1x, a[1] * 0.75 + b[1] * 0.25, p1z]);
            smooth.add([p2x, a[1] * 0.25 + b[1] * 0.75, p2z]);
          } else {
            smooth.add(b);
          }
        } else {
          smooth.add(b);
        }
      }
      if (!identical(smooth.last, pts.last)) smooth.add(pts.last);
      pts = smooth;
    }

    if (_routeCache.length >= 256) _routeCache.clear();
    _routeCache[cacheKey] = pts;
    return pts;
  }

  /// C6: Compute hazard-avoiding evacuation corridors from the incident building & nearby buildings to a safe assembly point.
  static List<List<List<double>>> buildEvacuationRoutes({
    required Map<String, dynamic> incidentBuilding,
    required String assemblyPointId,
    required double blockRadius,
    required List<Map<String, dynamic>> buildings,
  }) {
    // 集结点无效时不画线，由调用方回写有效集结点后重算，免得把人引到错误地点
    final matches = safeAssemblyPoints.where((p) => p['id'] == assemblyPointId);
    if (matches.isEmpty) return const [];
    final assembly = matches.first;
    final goal = [(assembly['x'] as double), (assembly['z'] as double)];
    final incId = '${incidentBuilding['id']}';
    final incCenter = [
      ((incidentBuilding['x'] as num?) ?? 0).toDouble(),
      ((incidentBuilding['z'] as num?) ?? 0).toDouble(),
    ];

    final sources = <Map<String, dynamic>>[incidentBuilding];
    final others = buildings
        .where(
          (b) =>
              '${b['id']}' != incId &&
              '${b['id']}' != assemblyPointId &&
              '${b['kind']}' != '运动',
        )
        .toList();
    others.sort((a, b) {
      final da =
          math.pow(((a['x'] as num?) ?? 0) - incCenter[0], 2) +
          math.pow(((a['z'] as num?) ?? 0) - incCenter[1], 2);
      final db =
          math.pow(((b['x'] as num?) ?? 0) - incCenter[0], 2) +
          math.pow(((b['z'] as num?) ?? 0) - incCenter[1], 2);
      return da.compareTo(db);
    });
    sources.addAll(others.take(2));

    final routes = <List<List<double>>>[];
    for (final src in sources) {
      final sid = '${src['id']}';
      final r = findRouteByAnchors(
        entranceOf(sid, src),
        goal,
        cacheTag: 'evac:$sid->$assemblyPointId',
        avoidCenter: incCenter,
        avoidRadius: blockRadius,
      );
      if (r.length >= 2) routes.add(r);
    }
    return routes;
  }

  static double routeDistanceMeters(List<List<double>> pts) {
    double d = 0;
    for (int i = 1; i < pts.length; i++) {
      final dx = pts[i][0] - pts[i - 1][0];
      final dz = pts[i][2] - pts[i - 1][2];
      d += math.sqrt(dx * dx + dz * dz);
    }
    return d;
  }

  static double _octile(int x0, int z0, int x1, int z1) {
    final dx = (x1 - x0).abs(), dz = (z1 - z0).abs();
    return (dx + dz) + (1.4142 - 2.0) * math.min(dx, dz);
  }
}

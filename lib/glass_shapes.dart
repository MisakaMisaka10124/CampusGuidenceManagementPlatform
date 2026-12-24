import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 一组玻璃形状在同一个 iOS 原生容器（`UIGlassContainerEffect`）里的描述。
/// [symbol] 非空表示这是原生玻璃按钮（SF Symbol 图标），其余为纯玻璃底板。
@immutable
class GlassShape {
  final Rect rect;
  final double radius;
  final bool dark;
  final double? alpha;
  final Color? tint;
  final String? symbol;
  final bool active;

  const GlassShape({
    required this.rect,
    required this.radius,
    required this.dark,
    this.alpha,
    this.tint,
    this.symbol,
    this.active = false,
  });

  Map<String, Object?> toMap(String key) => {
    'key': key,
    'x': rect.left,
    'y': rect.top,
    'w': rect.width,
    'h': rect.height,
    'r': radius,
    'dark': dark,
    'alpha': ?alpha,
    'tint': ?tint?.toARGB32(),
    'symbol': ?symbol,
    'active': active,
  };

  @override
  bool operator ==(Object other) =>
      other is GlassShape &&
      other.rect == rect &&
      other.radius == radius &&
      other.dark == dark &&
      other.alpha == alpha &&
      other.tint == tint &&
      other.symbol == symbol &&
      other.active == active;

  @override
  int get hashCode =>
      Object.hash(rect, radius, dark, alpha, tint, symbol, active);
}

/// 收集组内各形状（坐标相对组的左上角），每帧最多通知一次原生层。
class GlassShapesController extends ChangeNotifier {
  final Map<String, GlassShape> _shapes = {};
  final Map<String, VoidCallback> _taps = {};
  RenderBox? groupBox;
  bool _scheduled = false;
  bool _disposed = false;

  Iterable<MapEntry<String, GlassShape>> get shapes => _shapes.entries;

  void put(String key, GlassShape shape, {VoidCallback? onTap}) {
    if (onTap != null) {
      _taps[key] = onTap;
    } else {
      _taps.remove(key);
    }
    if (_shapes[key] == shape) return;
    _shapes[key] = shape;
    _schedule();
  }

  void remove(String key) {
    _taps.remove(key);
    if (_shapes.remove(key) != null) _schedule();
  }

  void _schedule() {
    if (_scheduled || _disposed) return;
    _scheduled = true;
    // 形状在 paint 阶段上报，不能当场通知：等这一帧结束再发给原生
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!_disposed) notifyListeners();
    });
  }

  List<Map<String, Object?>> serialize() => [
    for (final e in _shapes.entries) e.value.toMap(e.key),
  ];

  /// 只有落在原生按钮上的点才交给原生层，其余区域保持穿透。
  bool hitsButton(Offset local) =>
      _shapes.values.any((s) => s.symbol != null && s.rect.contains(local));

  void dispatchTap(String key) => _taps[key]?.call();

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

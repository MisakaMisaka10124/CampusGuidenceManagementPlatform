import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Interactive vector campus scene for native iOS & Android builds
/// supporting pinch-zoom, pan, building pins, navigation route, heatmap, and dark mode.
class CampusScene extends StatefulWidget {
  final Map<String, dynamic> config;
  final ValueChanged<Map<String, dynamic>> onEvent;
  const CampusScene({super.key, required this.config, required this.onEvent});
  @override
  State<CampusScene> createState() => _NativeCampusSceneState();
}

class _NativeCampusSceneState extends State<CampusScene> {
  final TransformationController _controller = TransformationController();
  static const double _canvasW = 1100, _canvasH = 1200;

  Offset _toCanvas(num x, num z) => Offset(
    ((x.toDouble() + 410) / 760) * _canvasW,
    ((z.toDouble() + 360) / 920) * _canvasH,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = widget.config['dark'] == true;
    final heat = widget.config['heat'] == true;
    final selected = (widget.config['selected'] as String?) ?? '';
    final buildings = List<Map<String, dynamic>>.from(
      widget.config['buildings'] as List? ?? const [],
    );
    final route = List<List<num>>.from(
      (widget.config['route'] as List? ?? const []).map(
        (e) => List<num>.from(e as List),
      ),
    );

    return ColoredBox(
      color: dark ? const Color(0xFF0D1522) : const Color(0xFFDCE7F2),
      child: InteractiveViewer(
        transformationController: _controller,
        minScale: 0.75,
        maxScale: 4.0,
        boundaryMargin: const EdgeInsets.all(120),
        constrained: false,
        child: SizedBox(
          width: _canvasW,
          height: _canvasH,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _NativeMapPainter(
                    dark: dark,
                    heat: heat,
                    buildings: buildings,
                    route: route,
                    toCanvas: _toCanvas,
                  ),
                ),
              ),
              for (final b in buildings)
                Builder(
                  builder: (_) {
                    final pt = _toCanvas(b['x'] as num, b['z'] as num);
                    final isSel = b['id'] == selected;
                    final labelText = heat
                        ? '${b['name']} ${b['people']}人'
                        : '${b['name']}';
                    return Positioned(
                      left: pt.dx - 64,
                      top: pt.dy - 36,
                      width: 128,
                      child: Center(
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(11),
                            onTap: () => widget.onEvent({
                              'kind': 'select',
                              'id': b['id'],
                            }),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: isSel
                                    ? const Color(0xFF2563EB)
                                    : (dark
                                          ? const Color(0xD90F172A)
                                          : const Color(0xE6F8FBFF)),
                                borderRadius: BorderRadius.circular(11),
                                border: Border.all(
                                  color: isSel
                                      ? const Color(0xFF60A5FA)
                                      : (dark
                                            ? const Color(0x4794A3B8)
                                            : Colors.white),
                                ),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Color(0x260F172A),
                                    blurRadius: 10,
                                    offset: Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: Text(
                                labelText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: isSel
                                      ? Colors.white
                                      : (dark
                                            ? const Color(0xFFF1F5F9)
                                            : const Color(0xFF0F172A)),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NativeMapPainter extends CustomPainter {
  final bool dark;
  final bool heat;
  final List<Map<String, dynamic>> buildings;
  final List<List<num>> route;
  final Offset Function(num x, num z) toCanvas;

  _NativeMapPainter({
    required this.dark,
    required this.heat,
    required this.buildings,
    required this.route,
    required this.toCanvas,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // Campus ground circle
    final center = toCanvas(-20, 90);
    canvas.drawCircle(
      center,
      500,
      Paint()
        ..color = dark ? const Color(0xFF162436) : const Color(0xFFE7EFF7),
    );

    // River curve across campus
    final river = Path()
      ..moveTo(toCanvas(-400, -40).dx, toCanvas(-400, -40).dy)
      ..quadraticBezierTo(
        toCanvas(-120, 18).dx,
        toCanvas(-120, 18).dy,
        toCanvas(340, 95).dx,
        toCanvas(340, 95).dy,
      );
    canvas.drawPath(
      river,
      Paint()
        ..color = dark ? const Color(0xFF1E4E68) : const Color(0xFF7CB9D6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 34
        ..strokeCap = StrokeCap.round,
    );

    // Bridges (白桥 & 步行桥)
    final bridgePaint = Paint()
      ..color = dark ? const Color(0xFF64748B) : const Color(0xFFCBD5E1)
      ..strokeWidth = 12
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(toCanvas(-231, -46), toCanvas(-231, 46), bridgePaint);
    canvas.drawLine(toCanvas(31, 24), toCanvas(31, 114), bridgePaint);

    // Heatmap circles
    if (heat) {
      for (final b in buildings) {
        final p = toCanvas(b['x'] as num, b['z'] as num);
        final v = (b['people'] as num? ?? 0).toInt();
        final col = v > 490
            ? const Color(0x77EF4444)
            : v > 240
            ? const Color(0x77F59E0B)
            : const Color(0x7710B981);
        canvas.drawCircle(p, math.max(28, v * 0.09), Paint()..color = col);
      }
    }

    // Active navigation route
    if (route.length > 1) {
      final pts = [
        for (final r in route)
          toCanvas(r[0], r.length >= 3 ? r[2] : r[1]),
      ];
      final path = Path()..moveTo(pts.first.dx, pts.first.dy);
      for (final p in pts.skip(1)) {
        path.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0x552563EB)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 12
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0xFF2563EB)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.drawCircle(pts.first, 8, Paint()..color = const Color(0xFF10B981));
      canvas.drawCircle(pts.last, 8, Paint()..color = const Color(0xFFEF4444));
    }
  }

  @override
  bool shouldRepaint(covariant _NativeMapPainter old) => true;
}

import 'dart:ui';

import 'package:material_ui/material_ui.dart';

const ink = Color(0xff192f29),
    muted = Color(0xff52655d),
    green = Color(0xff20614d),
    line = Color(0xffdce3dd),
    bg = Color(0xfff4f6f2);
Text label(
  String s, {
  double size = 17,
  Color color = ink,
  FontWeight weight = FontWeight.w500,
}) => Text(
  s,
  style: TextStyle(
    fontSize: size,
    color: color,
    fontWeight: weight,
    height: 1.35,
  ),
);
BoxDecoration panel({Color color = const Color(0xd9ffffff), double radius = 20}) =>
    BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: Colors.white.withValues(alpha: .9)),
    );

class Glass extends StatelessWidget {
  final Widget child;
  final double radius;
  final double alpha;
  final EdgeInsets? margin;
  const Glass(
    this.child, {
    super.key,
    this.radius = 22,
    this.alpha = .68,
    this.margin,
  });
  @override
  Widget build(BuildContext context) {
    final opaque =
        MediaQuery.highContrastOf(context) ||
        MediaQuery.accessibleNavigationOf(context) ||
        MediaQuery.disableAnimationsOf(context);
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        boxShadow: const [
          BoxShadow(
            color: Color(0x2e12392e),
            blurRadius: 30,
            spreadRadius: 2,
            offset: Offset(0, 12),
          ),
        ],
        borderRadius: BorderRadius.circular(radius),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ImageFilter.blur(
            sigmaX: opaque ? 0 : 20,
            sigmaY: opaque ? 0 : 20,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: opaque ? 1 : alpha),
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: Colors.white.withValues(alpha: .95)),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class Mark extends StatelessWidget {
  const Mark({super.key});
  @override
  Widget build(BuildContext context) => Container(
    width: 46,
    height: 46,
    decoration: BoxDecoration(
      gradient: const LinearGradient(
        colors: [Color(0xff417f64), Color(0xff124633)],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
      borderRadius: BorderRadius.circular(14),
    ),
    child: const Icon(Icons.layers_outlined, color: Colors.white, size: 31),
  );
}

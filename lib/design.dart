import 'dart:ui';

import 'package:material_ui/material_ui.dart';


export 'glass_native.dart' if (dart.library.js_interop) 'glass_web.dart'
    show loadSavedDarkMode, saveDarkMode;

/// Pure cool slate / ice-blue palette (zero warm/beige/olive tint) supporting Light & Dark modes.
class CampusPalette {
  final bool dark;
  const CampusPalette(this.dark);

  Color get ink => dark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
  Color get muted => dark ? const Color(0xFF94A3B8) : const Color(0xFF475569);
  Color get accent => dark ? const Color(0xFF38BDF8) : const Color(0xFF2563EB);
  Color get accentSoft =>
      dark ? const Color(0x3338BDF8) : const Color(0x1F2563EB);
  Color get line =>
      dark ? const Color(0x2694A3B8) : const Color(0x2664748B);

  /// 100% solid cool slate background for secondary full-screen pages (zero background bleed)
  Color get solidPageBg =>
      dark ? const Color(0xFF0F172A) : const Color(0xFFF1F5F9);
  Color get solidCardBg =>
      dark ? const Color(0xFF1E293B) : const Color(0xFFFFFFFF);
  Color get solidCardBorder =>
      dark ? const Color(0xFF334155) : const Color(0xFFE2E8F0);

  Color get cardFill =>
      dark ? const Color(0xA61E293B) : const Color(0xCCFFFFFF);
  Color get inputFill =>
      dark ? const Color(0xB31E293B) : const Color(0xFFF8FAFC);
  Color get glassTop =>
      dark ? const Color(0xDE131E30) : const Color(0xE3F6FAFF);
  Color get glassBottom =>
      dark ? const Color(0xCF0E1726) : const Color(0xD4EAF2FC);
  Color get glassBorder =>
      dark ? const Color(0x3D94A3B8) : const Color(0xE6FFFFFF);

  // Unified status colors
  Color get freeColor => dark ? const Color(0xFF34D399) : const Color(0xFF059669);
  Color get busyColor => dark ? const Color(0xFFF87171) : const Color(0xFFDC2626);
  Color get warnColor => dark ? const Color(0xFFFBBF24) : const Color(0xFFD97706);

  static CampusPalette of(BuildContext context) =>
      CampusPalette(Theme.of(context).brightness == Brightness.dark);
}

Text label(
  String s, {
  double size = 16,
  Color? color,
  FontWeight weight = FontWeight.w500,
  int? maxLines,
  TextOverflow? overflow,
}) => BuilderText(
  s,
  explicitSize: size,
  explicitColor: color,
  explicitWeight: weight,
  maxLines: maxLines,
  overflow: overflow,
);

class BuilderText extends Text {
  final Color? explicitColor;
  final double explicitSize;
  final FontWeight explicitWeight;
  const BuilderText(
    super.data, {
    super.key,
    this.explicitSize = 16,
    this.explicitColor,
    this.explicitWeight = FontWeight.w500,
    super.maxLines,
    super.overflow,
  });

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    return Text(
      data ?? '',
      maxLines: maxLines,
      overflow: overflow,
      style: TextStyle(
        fontSize: explicitSize,
        color: explicitColor ?? p.ink,
        fontWeight: explicitWeight,
        height: 1.38,
      ),
    );
  }
}

/// Solid crisp cool-slate card decoration for secondary pages (zero yellowish bleed).
BoxDecoration panel(
  BuildContext context, {
  Color? color,
  double radius = 20,
}) {
  final p = CampusPalette.of(context);
  return BoxDecoration(
    color: color ?? p.solidCardBg,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: p.solidCardBorder, width: 1),
    boxShadow: [
      BoxShadow(
        color: p.dark ? const Color(0x3D000000) : const Color(0x0F0F172A),
        blurRadius: 18,
        offset: const Offset(0, 6),
      ),
    ],
  );
}

/// Lightweight frosted semi-transparent glass surface for floating panels & modals over the 3D scene.
/// Uses pure Flutter BackdropFilter without mounting extra DOM platform views (eliminates reflow twitch & lag).
class Glass extends StatelessWidget {
  final Widget child;
  final double radius;
  final double? alpha;
  final EdgeInsets? margin;
  final EdgeInsets? padding;
  final bool blurScene;
  final double sigma;

  const Glass(
    this.child, {
    super.key,
    this.radius = 22,
    this.alpha,
    this.margin,
    this.padding,
    this.blurScene = false,
    this.sigma = 14,
  });

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    final baseTop = alpha != null
        ? (p.dark ? const Color(0xFF131E30) : const Color(0xFFF6FAFF))
              .withValues(alpha: alpha!)
        : p.glassTop;
    final baseBottom = alpha != null
        ? (p.dark ? const Color(0xFF0E1726) : const Color(0xFFEAF2FC))
              .withValues(alpha: (alpha! * 0.94).clamp(0.0, 1.0))
        : p.glassBottom;

    final inner = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [baseTop, baseBottom],
        ),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: p.glassBorder, width: 1.1),
      ),
      child: padding != null ? Padding(padding: padding!, child: child) : child,
    );

    return RepaintBoundary(
      child: Container(
        margin: margin,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          boxShadow: [
            BoxShadow(
              color: p.dark ? const Color(0x66000000) : const Color(0x220F172A),
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: sigma > 0
              ? BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                  child: inner,
                )
              : inner,
        ),
      ),
    );
  }
}

class GlassButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final IconData? icon;
  final String text;
  final bool primary;
  final bool compact;

  const GlassButton({
    super.key,
    required this.onPressed,
    required this.text,
    this.icon,
    this.primary = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    final bg = primary
        ? p.accent
        : (p.dark ? const Color(0x801E293B) : const Color(0xCCFFFFFF));
    final fg = primary ? (p.dark ? const Color(0xFF082F49) : Colors.white) : p.ink;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(13),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 13 : 16,
            vertical: compact ? 8 : 10,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(
              color: primary
                  ? Colors.white.withValues(alpha: 0.25)
                  : p.solidCardBorder,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 18, color: fg),
                const SizedBox(width: 6),
              ],
              Text(
                text,
                style: TextStyle(
                  fontSize: compact ? 14.5 : 15.5,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class GlassDialog extends StatelessWidget {
  final String title;
  final Widget content;
  final List<Widget> actions;
  final double maxWidth;

  const GlassDialog({
    super.key,
    required this.title,
    required this.content,
    this.actions = const [],
    this.maxWidth = 440,
  });

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: maxWidth,
          maxHeight: MediaQuery.sizeOf(context).height * 0.84,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Material(
            color: Colors.transparent,
            child: Glass(
              radius: 24,
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: p.ink,
                          ),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: Icon(Icons.close_rounded, color: p.muted, size: 20),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Flexible(child: SingleChildScrollView(child: content)),
                  if (actions.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 8,
                      runSpacing: 8,
                      children: actions,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

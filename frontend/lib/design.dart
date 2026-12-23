import 'dart:ui';

import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import 'glass_native.dart' if (dart.library.js_interop) 'glass_web.dart';

export 'glass_native.dart' if (dart.library.js_interop) 'glass_web.dart'
    show loadSavedDarkMode, saveDarkMode, useAppleNativeLiquidGlass;

/// Apple Liquid Glass Monochrome Palette:
/// - Light mode: unselected = neutral grey (#86868B), selected = crisp black (#141416)
/// - Dark mode:  unselected = neutral grey (#8E8E93), selected = crisp white (#F5F5F7)
/// Zero blue UI selection highlights.
class CampusPalette {
  final bool dark;
  const CampusPalette(this.dark);

  Color get ink => dark ? const Color(0xFFF5F5F7) : const Color(0xFF141416);
  Color get muted => dark ? const Color(0xFF8E8E93) : const Color(0xFF86868B);
  /// Selected / active monochrome highlight (black in light mode, white in dark mode)
  Color get accent => dark ? const Color(0xFFF5F5F7) : const Color(0xFF141416);
  /// Soft inner capsule pill behind selected item (matches Apple Liquid Glass dock capsule)
  Color get accentSoft =>
      dark ? const Color(0x54000000) : const Color(0x13000000);
  Color get line =>
      dark ? const Color(0x26FFFFFF) : const Color(0x1A000000);

  /// Cool neutral background for secondary full-screen pages (used translucently over scene)
  Color get solidPageBg =>
      dark ? const Color(0xFF111114) : const Color(0xFFF5F5F7);
  Color get solidCardBg =>
      dark ? const Color(0xFF1C1C1E) : const Color(0xFFFFFFFF);
  Color get solidCardBorder =>
      dark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA);

  Color get cardFill =>
      dark ? const Color(0xB81C1C1E) : const Color(0xD4FFFFFF);
  Color get inputFill =>
      dark ? const Color(0xB3242428) : const Color(0xEBF2F2F7);

  // Liquid Glass translucent gradient stops & specular rim
  Color get glassTop =>
      dark ? const Color(0xCC28282E) : const Color(0xD9FFFFFF);
  Color get glassMid =>
      dark ? const Color(0xB81E1E23) : const Color(0xC2F7F7FA);
  Color get glassBottom =>
      dark ? const Color(0xC718181C) : const Color(0xCCF0F0F5);
  Color get glassBorder =>
      dark ? const Color(0x38FFFFFF) : const Color(0xF0FFFFFF);

  // Unified semantic status badges (shared identically between classroom list & 3D scene)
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
  bool tabularFigures = false,
}) => BuilderText(
  s,
  explicitSize: size,
  explicitColor: color,
  explicitWeight: weight,
  maxLines: maxLines,
  overflow: overflow,
  tabularFigures: tabularFigures,
);

class BuilderText extends Text {
  final Color? explicitColor;
  final double explicitSize;
  final FontWeight explicitWeight;
  final bool tabularFigures;

  const BuilderText(
    super.data, {
    super.key,
    this.explicitSize = 16,
    this.explicitColor,
    this.explicitWeight = FontWeight.w500,
    this.tabularFigures = false,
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
        fontFeatures: tabularFigures
            ? const [FontFeature.tabularFigures()]
            : null,
      ),
    );
  }
}

BoxDecoration panel(
  BuildContext context, {
  Color? color,
  double radius = 22,
}) {
  final p = CampusPalette.of(context);
  return BoxDecoration(
    color: color ?? p.cardFill,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: p.glassBorder, width: 1),
    boxShadow: [
      BoxShadow(
        color: p.dark ? const Color(0x40000000) : const Color(0x10000000),
        blurRadius: 20,
        offset: const Offset(0, 6),
      ),
    ],
  );
}

/// Platform-Adaptive Liquid Glass:
/// - On iOS (`useAppleNativeLiquidGlass == true` and `nativeIosGlass == true`):
///   renders Apple's official OS-level `UIGlassEffect` (`UIVisualEffectView`) over the 3D scene.
/// - On Android & Web:
///   renders multi-layer Flutter refractive Liquid Glass (Gaussian BackdropFilter +
///   3-stop refractive sheen + crisp specular rim + soft floating shadow).
class Glass extends StatelessWidget {
  final Widget child;
  final double radius;
  final double? alpha;
  final EdgeInsets? margin;
  final EdgeInsets? padding;
  final bool nativeIosGlass;
  final double sigma;

  const Glass(
    this.child, {
    super.key,
    this.radius = 26,
    this.alpha,
    this.margin,
    this.padding,
    this.nativeIosGlass = true,
    this.sigma = 18,
  });

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    final padded =
        padding != null ? Padding(padding: padding!, child: child) : child;

    if (useAppleNativeLiquidGlass && nativeIosGlass) {
      return RepaintBoundary(
        child: Container(
          margin: margin,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            boxShadow: [
              BoxShadow(
                color: p.dark
                    ? const Color(0x66000000)
                    : const Color(0x22000000),
                blurRadius: 26,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: Stack(
              children: [
                Positioned.fill(
                  child: AppleNativeGlassLayer(radius: radius, dark: p.dark),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(radius),
                    border: Border.all(color: p.glassBorder, width: 1.0),
                  ),
                  child: padded,
                ),
              ],
            ),
          ),
        ),
      );
    }

    final topCol = alpha != null
        ? (p.dark ? const Color(0xFF28282E) : Colors.white)
              .withValues(alpha: alpha!)
        : p.glassTop;
    final midCol = alpha != null
        ? (p.dark ? const Color(0xFF1E1E23) : const Color(0xFFF7F7FA))
              .withValues(alpha: (alpha! * 0.92).clamp(0.0, 1.0))
        : p.glassMid;
    final botCol = alpha != null
        ? (p.dark ? const Color(0xFF18181C) : const Color(0xFFF0F0F5))
              .withValues(alpha: (alpha! * 0.96).clamp(0.0, 1.0))
        : p.glassBottom;

    final inner = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: const Alignment(-0.9, -1.0),
          end: const Alignment(0.9, 1.0),
          stops: const [0.0, 0.48, 1.0],
          colors: [topCol, midCol, botCol],
        ),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: p.glassBorder, width: 1.15),
      ),
      child: padded,
    );

    return RepaintBoundary(
      child: Container(
        margin: margin,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          boxShadow: [
            BoxShadow(
              color: p.dark ? const Color(0x66000000) : const Color(0x20000000),
              blurRadius: 26,
              offset: const Offset(0, 9),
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
        ? (p.dark ? const Color(0xFFF5F5F7) : const Color(0xFF1C1C1E))
        : (p.dark ? const Color(0x882C2C30) : const Color(0xD9FFFFFF));
    final fg = primary
        ? (p.dark ? const Color(0xFF141416) : Colors.white)
        : p.ink;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(15),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 14 : 17,
            vertical: compact ? 9 : 11,
          ),
          decoration: BoxDecoration(
            color: onPressed == null ? bg.withValues(alpha: 0.45) : bg,
            borderRadius: BorderRadius.circular(15),
            border: Border.all(
              color: primary
                  ? (p.dark
                        ? Colors.white.withValues(alpha: 0.4)
                        : Colors.white.withValues(alpha: 0.14))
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
  final bool dismissible;

  const GlassDialog({
    super.key,
    required this.title,
    required this.content,
    this.actions = const [],
    this.maxWidth = 440,
    this.dismissible = true,
  });

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: maxWidth,
          maxHeight: MediaQuery.sizeOf(context).height * 0.86,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Material(
            color: Colors.transparent,
            child: Glass(
              radius: 28,
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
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
                      if (dismissible)
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: '关闭',
                          onPressed: () => Navigator.of(context).maybePop(),
                          icon: Icon(Icons.close_rounded, color: p.muted, size: 21),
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

/// Opens a PointerInterceptor-protected Liquid Glass option picker modal.
/// Completely replaces native DropdownButton overlays so clicks are NEVER swallowed by the WebGL iframe (F1)
/// and zero legacy cold-blue dropdown backgrounds remain.
Future<String?> showGlassOptionPicker({
  required BuildContext context,
  required String title,
  required Map<String, String> options,
  required String currentValue,
}) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return showGeneralDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭选项',
    barrierColor: Colors.black.withValues(alpha: dark ? 0.48 : 0.24),
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (c, _, __) {
      final p = CampusPalette.of(c);
      final entries = options.entries.toList();
      return Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: PointerInterceptor(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => Navigator.of(c).maybePop(),
                child: const SizedBox.expand(),
              ),
            ),
          ),
          PointerInterceptor(
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 380,
                  maxHeight: MediaQuery.sizeOf(c).height * 0.72,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Material(
                    color: Colors.transparent,
                    child: Glass(
                      radius: 26,
                      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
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
                                    fontSize: 18,
                                    fontWeight: FontWeight.w700,
                                    color: p.ink,
                                  ),
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                onPressed: () => Navigator.of(c).maybePop(),
                                icon: Icon(Icons.close_rounded, color: p.muted, size: 20),
                              ),
                            ],
                          ),
                          Divider(height: 12, color: p.line),
                          if (entries.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 20),
                              child: Center(
                                child: Text(
                                  '暂无可选项',
                                  style: TextStyle(color: p.muted, fontSize: 15),
                                ),
                              ),
                            )
                          else
                            Flexible(
                              child: ListView.builder(
                                shrinkWrap: true,
                                itemCount: entries.length,
                                itemBuilder: (_, idx) {
                                  final e = entries[idx];
                                  final selected = e.key == currentValue;
                                  return Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 2),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(14),
                                      onTap: () => Navigator.of(c).pop(e.key),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 11,
                                        ),
                                        decoration: BoxDecoration(
                                          color: selected
                                              ? p.accentSoft
                                              : Colors.transparent,
                                          borderRadius: BorderRadius.circular(14),
                                        ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                e.value,
                                                style: TextStyle(
                                                  fontSize: 15.5,
                                                  fontWeight: selected
                                                      ? FontWeight.w700
                                                      : FontWeight.w500,
                                                  color: selected ? p.ink : p.muted,
                                                ),
                                              ),
                                            ),
                                            if (selected)
                                              Icon(
                                                Icons.check_rounded,
                                                size: 19,
                                                color: p.ink,
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
    transitionBuilder: (c, anim, _, child) {
      final curved = CurvedAnimation(
        parent: anim,
        curve: Curves.easeOutBack,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.92, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}

/// Monochrome Liquid Glass select field replacing native DropdownButton & DropdownButtonFormField.
class GlassSelectField extends StatelessWidget {
  final String title;
  final String value;
  final Map<String, String> choices;
  final ValueChanged<String> onChanged;
  final bool expanded;
  final bool showLabelCaption;

  const GlassSelectField({
    super.key,
    required this.title,
    required this.value,
    required this.choices,
    required this.onChanged,
    this.expanded = false,
    this.showLabelCaption = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    final display = choices[value] ?? (value.isNotEmpty ? value : title);
    final hasValue = choices.containsKey(value);
    final content = Row(
      mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (expanded)
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (showLabelCaption)
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: p.muted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                Text(
                  display,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                    color: hasValue ? p.ink : p.muted,
                  ),
                ),
              ],
            ),
          )
        else
          Flexible(
            child: Text(
              display,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
                color: hasValue ? p.ink : p.muted,
              ),
            ),
          ),
        const SizedBox(width: 6),
        Icon(Icons.unfold_more_rounded, size: 19, color: p.muted),
      ],
    );

    return Semantics(
      label: title,
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(13),
          onTap: choices.isEmpty
              ? null
              : () async {
                  final picked = await showGlassOptionPicker(
                    context: context,
                    title: '选择$title',
                    options: choices,
                    currentValue: value,
                  );
                  if (picked != null) onChanged(picked);
                },
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: 13,
              vertical: showLabelCaption ? 8 : 11,
            ),
            decoration: BoxDecoration(
              color: p.inputFill,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: p.glassBorder),
            ),
            child: content,
          ),
        ),
      ),
    );
  }
}

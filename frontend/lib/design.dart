import 'dart:ui';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import 'glass_native.dart' if (dart.library.js_interop) 'glass_web.dart';
import 'glass_shapes.dart';

export 'glass_native.dart' if (dart.library.js_interop) 'glass_web.dart'
    show
        buildCampusShareUrl,
        downloadTextFile,
        initSavedBookingTemplates,
        initSavedDarkMode,
        initSavedIgnoredUpdateVersion,
        loadSavedBookingTemplates,
        loadSavedDarkMode,
        loadSavedIgnoredUpdateVersion,
        pickLocalImageDataUrl,
        pickLocalTextFile,
        readInitialShareParams,
        readLocalTextFileByPath,
        saveBookingTemplates,
        saveDarkMode,
        saveIgnoredUpdateVersion,
        supportsBrowserFileUpload,
        useAppleNativeLiquidGlass;

/// `PointerInterceptor` 只在 Web 上生效：那里三维场景是 iframe，必须靠它挡点击。
/// iOS 上它会在子树下铺一层全屏 UiKitView，点输入框时触摸落到这层原生视图，焦点被它抢走、键盘随即收起；
/// 手机上场景视图只接收 Flutter 命中测试落到它身上的触摸，上层控件本身就能挡住。
const bool interceptScenePointers = kIsWeb;

/// Apple Human Interface Guidelines (Materials & Typography) Design Tokens.
abstract final class HigTokens {
  // Continuous corner radius hierarchy
  static const double rPill = 999;
  static const double rModal = 28;
  static const double rSheet = 26;
  static const double rPanel = 22;
  static const double rCard = 18;
  static const double rControl = 14;
  static const double rBadge = 10;

  // Minimum Apple HIG touch target (44pt+)
  static const double circleButtonSize = 46;

  // Apple SF / PingFang Typography scale
  static const double title1 = 22;
  static const double title2 = 19;
  static const double headline = 16;
  static const double body = 15;
  static const double subhead = 14;
  static const double footnote = 12.5;
}

/// Apple Liquid Glass Monochrome Palette:
/// - Light mode: unselected = neutral grey (#86868B), selected = crisp black (#141416)
/// - Dark mode:  unselected = neutral grey (#8E8E93), selected = crisp white (#F5F5F7)
class CampusPalette {
  final bool dark;
  const CampusPalette(this.dark);

  Color get ink => dark ? const Color(0xFFF5F5F7) : const Color(0xFF141416);
  Color get muted => dark ? const Color(0xFF98989D) : const Color(0xFF6E6E73);
  Color get accent => dark ? const Color(0xFFF5F5F7) : const Color(0xFF141416);
  Color get accentSoft =>
      dark ? const Color(0x30FFFFFF) : const Color(0x12000000);
  Color get line =>
      dark ? const Color(0x24FFFFFF) : const Color(0x16000000);

  Color get solidPageBg =>
      dark ? const Color(0xFF111114) : const Color(0xFFF5F5F7);
  Color get solidCardBg =>
      dark ? const Color(0xFF1C1C1E) : const Color(0xFFFFFFFF);
  Color get solidCardBorder =>
      dark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA);

  // Translucent card & input surfaces tuned for frosted layering
  Color get cardFill =>
      dark ? const Color(0xAD1C1C20) : const Color(0xCCFFFFFF);
  Color get inputFill =>
      dark ? const Color(0xA626262B) : const Color(0xD9F2F2F7);

  // Apple Liquid Glass 3-stop translucent refractive stops & specular rim
  // 不透明度保持在 0.54–0.62 的半透明区间；文字对比度由卡片自己的底色（cardFill / inputFill）保证。
  Color get glassTop =>
      dark ? const Color(0x9E2A2A30) : const Color(0x99FFFFFF);
  Color get glassMid =>
      dark ? const Color(0x8F1F1F24) : const Color(0x8AF8F8FC);
  Color get glassBottom =>
      dark ? const Color(0x9918181D) : const Color(0x94EFEFF5);
  Color get glassBorder =>
      dark ? const Color(0x3DFFFFFF) : const Color(0xEBFFFFFF);

  // Unified semantic status colors (shared across 3D scene, badges & notifications)
  Color get freeColor => dark ? const Color(0xFF34D399) : const Color(0xFF059669);
  Color get busyColor => dark ? const Color(0xFFF87171) : const Color(0xFFDC2626);
  Color get warnColor => dark ? const Color(0xFFFBBF24) : const Color(0xFFD97706);

  static CampusPalette of(BuildContext context) =>
      CampusPalette(Theme.of(context).brightness == Brightness.dark);
}

Text label(
  String s, {
  double size = HigTokens.body,
  Color? color,
  FontWeight weight = FontWeight.w500,
  int? maxLines,
  TextOverflow? overflow,
  bool tabularFigures = false,
  TextAlign? align,
}) => BuilderText(
  s,
  explicitSize: size,
  explicitColor: color,
  explicitWeight: weight,
  maxLines: maxLines,
  overflow: overflow,
  tabularFigures: tabularFigures,
  explicitAlign: align,
);

class BuilderText extends Text {
  final Color? explicitColor;
  final double explicitSize;
  final FontWeight explicitWeight;
  final bool tabularFigures;
  final TextAlign? explicitAlign;

  const BuilderText(
    super.data, {
    super.key,
    this.explicitSize = HigTokens.body,
    this.explicitColor,
    this.explicitWeight = FontWeight.w500,
    this.tabularFigures = false,
    this.explicitAlign,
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
      textAlign: explicitAlign,
      style: TextStyle(
        fontSize: explicitSize,
        color: explicitColor ?? p.ink,
        fontWeight: explicitWeight,
        height: 1.38,
        letterSpacing: -0.1,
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
  double radius = HigTokens.rPanel,
}) {
  final p = CampusPalette.of(context);
  final base = color ?? p.cardFill;
  return BoxDecoration(
    color: color,
    // 默认卡片：顶部略亮的高光渐变（同一套玻璃语言）；显式传入 color 的保持纯色
    gradient: color == null
        ? LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.alphaBlend(
                (p.dark ? const Color(0x14FFFFFF) : const Color(0x33FFFFFF)),
                base,
              ),
              base,
            ],
          )
        : null,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: p.glassBorder, width: 1.05),
    boxShadow: [
      BoxShadow(
        color: p.dark ? const Color(0x45000000) : const Color(0x12000000),
        blurRadius: 22,
        offset: const Offset(0, 7),
      ),
    ],
  );
}

/// Platform-Adaptive Apple Liquid Glass Surface:
/// - iOS: OS-level `UIGlassEffect` / `UIVisualEffectView`
/// - Web & Android: Gaussian `BackdropFilter` + 3-stop refractive sheen + 高光渐变描边 + ambient float shadow.
///
/// 已知限制（如实说明，不宣称真模糊）：Web 的三维场景在 iframe 里、Android/iOS 的场景在 WebView 平台视图里，
/// Flutter 的 `BackdropFilter` 采样不到这些外部纹理，所以压在场景上的玻璃只有「半透明底色 + 高光」近似，
/// 没有真正的背景模糊；压在 Flutter 自己绘制内容上的玻璃（弹窗、列表卡片）才是真模糊。
bool _warnedIosSigma = false;

/// 玻璃边缘的高光渐变描边：左上亮、右下暗，模拟光线折射的边缘。
class _GlassRimPainter extends CustomPainter {
  final double radius;
  final bool dark;
  final double width;
  const _GlassRimPainter({required this.radius, required this.dark, this.width = 1.2});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(width / 2);
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    final hi = dark ? const Color(0x59FFFFFF) : const Color(0xF2FFFFFF);
    final lo = dark ? const Color(0x14FFFFFF) : const Color(0x40FFFFFF);
    final tail = dark ? const Color(0x29FFFFFF) : const Color(0x9CFFFFFF);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [hi, lo, lo, tail],
        stops: const [0.0, 0.35, 0.65, 1.0],
      ).createShader(Offset.zero & size);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(_GlassRimPainter old) =>
      old.radius != radius || old.dark != dark || old.width != width;
}

/// 按压形变：按下时轻微收缩，松开回弹（所有平台一致；iOS 原生的 `isInteractive` 只在视图能接触摸时才有效）。
/// 触摸按下时给一次轻触感；禁用的按钮不形变也不振动。
class _PressScale extends StatefulWidget {
  final Widget child;
  final bool enabled;
  const _PressScale({required this.child, this.enabled = true});

  @override
  State<_PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<_PressScale> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (e) {
      if (!widget.enabled) return;
      _set(true);
      if (e.kind == PointerDeviceKind.touch) HapticFeedback.selectionClick();
    },
    onPointerUp: (_) => _set(false),
    onPointerCancel: (_) => _set(false),
    child: AnimatedScale(
      scale: _down ? 0.96 : 1.0,
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      child: widget.child,
    ),
  );
}

class Glass extends StatelessWidget {
  final Widget child;
  final double radius;
  final double? alpha;
  final EdgeInsets? margin;
  final EdgeInsets? padding;
  final bool nativeIosGlass;
  final double sigma;
  /// iOS 原生玻璃是否带系统的按压交互效果（`UIGlassEffect.isInteractive`）。
  final bool interactive;
  /// iOS 原生玻璃的着色（选中态/主按钮），优先于 [alpha] 的白/灰着色。
  final Color? tint;

  const Glass(
    this.child, {
    super.key,
    this.radius = HigTokens.rSheet,
    this.alpha,
    this.margin,
    this.padding,
    this.nativeIosGlass = true,
    this.sigma = 22,
    this.interactive = false,
    this.tint,
  });

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    final padded =
        padding != null ? Padding(padding: padding!, child: child) : child;

    if (useAppleNativeLiquidGlass && nativeIosGlass) {
      assert(() {
        // UIGlassEffect 没有模糊半径参数，iOS 原生玻璃的模糊强度由系统决定
        if (sigma != 22 && !_warnedIosSigma) {
          _warnedIosSigma = true;
          debugPrint('Glass(sigma: $sigma) 在 iOS 原生玻璃上不生效：UIGlassEffect 不支持自定义模糊半径。');
        }
        return true;
      }());
      final group = GlassGroup.maybeOf(context);
      if (group != null) {
        // 在玻璃组里：不再单独建 PlatformView，只把自己的位置上报给组的原生容器
        return Container(
          margin: margin,
          child: GlassShapeReporter(
            controller: group,
            radius: radius,
            dark: p.dark,
            alpha: alpha,
            tint: tint,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(color: p.glassBorder, width: 1.05),
              ),
              child: padded,
            ),
          ),
        );
      }
      return RepaintBoundary(
        child: Container(
          margin: margin,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            boxShadow: [
              BoxShadow(
                color: p.dark
                    ? const Color(0x66000000)
                    : const Color(0x1F000000),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: Stack(
              children: [
                Positioned.fill(
                  child: AppleNativeGlassLayer(
                    radius: radius,
                    dark: p.dark,
                    alpha: alpha,
                    interactive: interactive,
                    tint: tint,
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(radius),
                    border: Border.all(color: p.glassBorder, width: 1.05),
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
        ? (p.dark ? const Color(0xFF2A2A30) : Colors.white)
              .withValues(alpha: alpha!)
        : p.glassTop;
    final midCol = alpha != null
        ? (p.dark ? const Color(0xFF1F1F24) : const Color(0xFFF8F8FC))
              .withValues(alpha: (alpha! * 0.90).clamp(0.0, 1.0))
        : p.glassMid;
    final botCol = alpha != null
        ? (p.dark ? const Color(0xFF18181D) : const Color(0xFFEFEFF5))
              .withValues(alpha: (alpha! * 0.95).clamp(0.0, 1.0))
        : p.glassBottom;

    final inner = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: const Alignment(-0.85, -1.0),
          end: const Alignment(0.85, 1.0),
          stops: const [0.0, 0.48, 1.0],
          colors: [topCol, midCol, botCol],
        ),
        borderRadius: BorderRadius.circular(radius),
      ),
      child: CustomPaint(
        foregroundPainter: _GlassRimPainter(radius: radius, dark: p.dark),
        child: padded,
      ),
    );

    return RepaintBoundary(
      child: Container(
        margin: margin,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          boxShadow: [
            BoxShadow(
              color: p.dark ? const Color(0x66000000) : const Color(0x1E000000),
              blurRadius: 28,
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

/// 把一组相邻的玻璃面板/按钮放进同一个 iOS 原生容器（`UIGlassContainerEffect`）：
/// 整组只用一个 PlatformView，相邻形状由系统融合，组内 [GlassCircleButton] 用原生玻璃按钮。
/// Web / Android 上直接返回 [child]。
class GlassGroup extends StatefulWidget {
  final Widget child;
  const GlassGroup({super.key, required this.child});

  static GlassShapesController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_GlassGroupScope>()
      ?.controller;

  @override
  State<GlassGroup> createState() => _GlassGroupState();
}

class _GlassGroupState extends State<GlassGroup> {
  final _controller = GlassShapesController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!useAppleNativeLiquidGlass) return widget.child;
    return _GlassGroupScope(
      controller: _controller,
      child: _GroupBox(
        controller: _controller,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: _ButtonHitTest(
                controller: _controller,
                child: AppleNativeGlassGroupLayer(controller: _controller),
              ),
            ),
            widget.child,
          ],
        ),
      ),
    );
  }
}

class _GlassGroupScope extends InheritedWidget {
  final GlassShapesController controller;
  const _GlassGroupScope({required this.controller, required super.child});
  @override
  bool updateShouldNotify(_GlassGroupScope old) => old.controller != controller;
}

/// 记录组的 RenderBox，组内形状以它为坐标原点。
class _GroupBox extends SingleChildRenderObjectWidget {
  final GlassShapesController controller;
  const _GroupBox({required this.controller, super.child});
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderGroupBox(controller);
  @override
  void updateRenderObject(BuildContext context, _RenderGroupBox r) =>
      r.controller = controller;
}

class _RenderGroupBox extends RenderProxyBox {
  GlassShapesController controller;
  _RenderGroupBox(this.controller);
  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    controller.groupBox = this;
  }

  @override
  void detach() {
    if (controller.groupBox == this) controller.groupBox = null;
    super.detach();
  }
}

/// 只在原生按钮所在的矩形内把指针交给原生层，其余位置穿透给下面的场景。
class _ButtonHitTest extends SingleChildRenderObjectWidget {
  final GlassShapesController controller;
  const _ButtonHitTest({required this.controller, super.child});
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderButtonHitTest(controller);
  @override
  void updateRenderObject(BuildContext context, _RenderButtonHitTest r) =>
      r.controller = controller;
}

class _RenderButtonHitTest extends RenderProxyBox {
  GlassShapesController controller;
  _RenderButtonHitTest(this.controller);
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      controller.hitsButton(position) &&
      super.hitTest(result, position: position);
}

/// 在绘制时把自身相对组原点的矩形上报给 [GlassShapesController]（动画、缩放过程中逐帧跟随）。
class GlassShapeReporter extends SingleChildRenderObjectWidget {
  final GlassShapesController controller;
  final double radius;
  final bool dark;
  final double? alpha;
  final Color? tint;
  final String? symbol;
  final bool active;
  final VoidCallback? onTap;

  const GlassShapeReporter({
    super.key,
    required this.controller,
    required this.radius,
    required this.dark,
    this.alpha,
    this.tint,
    this.symbol,
    this.active = false,
    this.onTap,
    super.child,
  });

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderShapeReporter(this);

  @override
  void updateRenderObject(BuildContext context, _RenderShapeReporter r) {
    if (r.config.controller != controller) r.config.controller.remove(r.key);
    r.config = this;
    r.markNeedsPaint();
  }
}

class _RenderShapeReporter extends RenderProxyBox {
  GlassShapeReporter config;
  _RenderShapeReporter(this.config);

  static int _nextId = 0;
  final String key = 'shape-${_nextId++}';

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    final group = config.controller.groupBox;
    if (group == null || !group.attached || !hasSize) {
      config.controller.remove(key);
      return;
    }
    final origin = localToGlobal(Offset.zero, ancestor: group);
    final corner = localToGlobal(
      size.bottomRight(Offset.zero),
      ancestor: group,
    );
    final rect = Rect.fromPoints(origin, corner);
    final scale = size.width > 0 ? rect.width / size.width : 1.0;
    config.controller.put(
      key,
      GlassShape(
        rect: rect,
        radius: config.radius * scale,
        dark: config.dark,
        alpha: config.alpha,
        tint: config.tint,
        symbol: config.symbol,
        active: config.active,
      ),
      onTap: config.onTap,
    );
  }

  @override
  void detach() {
    config.controller.remove(key);
    super.detach();
  }
}

/// Circular Frosted Liquid Glass Button (46x46pt, Apple HIG compliant) with optional unread badge.
/// Used for top-left collapsed global search button (portrait) and top-right notification bell.
class GlassCircleButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final int badgeCount;
  final bool active;
  final double size;

  /// iOS 上用原生玻璃按钮（`UIButton.Configuration.glass()`）时显示的 SF Symbol；为空则沿用 Flutter 绘制。
  final String? sfSymbol;

  const GlassCircleButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.badgeCount = 0,
    this.active = false,
    this.size = HigTokens.circleButtonSize,
    this.sfSymbol,
  });

  Widget _badge(CampusPalette p) => Positioned(
    top: -3,
    right: -3,
    child: IgnorePointer(
      child: Container(
        constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
        decoration: BoxDecoration(
          color: p.busyColor,
          borderRadius: BorderRadius.circular(HigTokens.rPill),
          border: Border.all(
            color: p.dark ? const Color(0xFF1C1C1E) : Colors.white,
            width: 1.6,
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x33000000),
              blurRadius: 6,
              offset: Offset(0, 2),
            ),
          ],
        ),
        alignment: Alignment.center,
        child: Text(
          badgeCount > 99 ? '99+' : '$badgeCount',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w700,
            height: 1.1,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    if (useAppleNativeLiquidGlass && sfSymbol != null) {
      // 原生按钮：Flutter 只占位、画角标并提供无障碍语义；触摸落到下面的原生容器里的 UIButton
      final group = GlassGroup.maybeOf(context);
      final core = Semantics(
        button: true,
        label: tooltip,
        onTap: onTap,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            if (group != null)
              GlassShapeReporter(
                controller: group,
                radius: size / 2,
                dark: p.dark,
                tint: active ? p.accentSoft : null,
                symbol: sfSymbol,
                active: active,
                onTap: onTap,
                child: SizedBox(width: size, height: size),
              )
            else
              SizedBox(width: size, height: size),
            if (badgeCount > 0) _badge(p),
          ],
        ),
      );
      return group != null ? core : GlassGroup(child: core);
    }
    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            _PressScale(child: Glass(
              radius: size / 2,
              interactive: true,
              tint: active ? p.accentSoft : null,
              SizedBox(
                width: size,
                height: size,
                child: Material(
                  color: active ? p.accentSoft : Colors.transparent,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onTap,
                    child: Center(
                      child: Icon(
                        icon,
                        size: 21,
                        color: p.ink,
                      ),
                    ),
                  ),
                ),
              ),
            )),
            if (badgeCount > 0) _badge(p),
          ],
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
        : (p.dark ? const Color(0x962C2C32) : const Color(0xD9FFFFFF));
    final fg = primary
        ? (p.dark ? const Color(0xFF141416) : Colors.white)
        : p.ink;
    final caption = Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: compact ? HigTokens.subhead : HigTokens.body,
        fontWeight: FontWeight.w600,
        color: fg,
      ),
    );
    // 宽度有上限时文字可收缩省略；放在不限宽的 Row 里时 Flexible 会断言失败，只能按原宽排
    final label = LayoutBuilder(
      builder: (_, box) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: compact ? 17 : 18, color: fg),
            const SizedBox(width: 6),
          ],
          if (box.hasBoundedWidth) Flexible(child: caption) else caption,
        ],
      ),
    );
    final pad = EdgeInsets.symmetric(
      horizontal: compact ? 13 : 17,
      vertical: compact ? 8.5 : 11,
    );
    final radius = BorderRadius.circular(HigTokens.rControl);
    return _PressScale(
      enabled: onPressed != null,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          borderRadius: radius,
          // 次要按钮的高光描边要包住整个按钮（含内边距），不能只包住文字
          child: CustomPaint(
            foregroundPainter: primary
                ? null
                : _GlassRimPainter(
                    radius: HigTokens.rControl,
                    dark: p.dark,
                    width: 1.0,
                  ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: pad,
              decoration: BoxDecoration(
                color: onPressed == null ? bg.withValues(alpha: 0.45) : bg,
                borderRadius: radius,
                border: primary
                    ? Border.all(
                        color: p.dark
                            ? Colors.white.withValues(alpha: 0.42)
                            : Colors.white.withValues(alpha: 0.14),
                      )
                    : null,
              ),
              child: label,
            ),
          ),
        ),
      ),
    );
  }
}

/// Unified Apple HIG Segmented Pill Control used across dialogs, tabs, and menus.
class GlassSegmentedControl<T> extends StatelessWidget {
  final T value;
  final List<(T, String, IconData?)> segments;
  final ValueChanged<T> onChanged;

  const GlassSegmentedControl({
    super.key,
    required this.value,
    required this.segments,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: p.inputFill,
        borderRadius: BorderRadius.circular(HigTokens.rCard),
        border: Border.all(color: p.glassBorder),
      ),
      child: Row(
        children: [
          for (final seg in segments)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (value != seg.$1) onChanged(seg.$1);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.symmetric(vertical: 8.5, horizontal: 6),
                  decoration: BoxDecoration(
                    color: value == seg.$1 ? p.solidCardBg : Colors.transparent,
                    borderRadius: BorderRadius.circular(HigTokens.rControl),
                    boxShadow: value == seg.$1
                        ? [
                            BoxShadow(
                              color: p.dark
                                  ? const Color(0x40000000)
                                  : const Color(0x14000000),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : null,
                  ),
                  alignment: Alignment.center,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (seg.$3 != null) ...[
                        Icon(
                          seg.$3,
                          size: 16.5,
                          color: value == seg.$1 ? p.ink : p.muted,
                        ),
                        const SizedBox(width: 5),
                      ],
                      Flexible(
                        child: Text(
                          seg.$2,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: HigTokens.subhead,
                            fontWeight: value == seg.$1
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: value == seg.$1 ? p.ink : p.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 面板标题栏：窄屏时操作按钮换到标题下方，避免标题被挤成竖排；排成一行时按钮按自身宽度贴右端。
class SectionHeading extends StatelessWidget {
  final String title;
  final Widget? action;

  const SectionHeading({super.key, required this.title, this.action});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final heading = label(
        title,
        size: HigTokens.title2,
        weight: FontWeight.w700,
      );
      final act = action;
      if (act == null) return heading;
      if (box.maxWidth < 560) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [heading, const SizedBox(height: 10), act],
        );
      }
      // 不能用 Flexible 包按钮：它和标题的 Expanded 平分宽度，按钮会停在面板中间
      return Row(
        children: [
          Expanded(child: heading),
          const SizedBox(width: 12),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: box.maxWidth * 0.6),
            child: act,
          ),
        ],
      );
    },
  );
}

/// 常用预约模板一行：标题与地点时段占剩余宽度并省略，「一键发起」和删除按钮始终留在卡片内。
class BookingTemplateTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final VoidCallback onLaunch;
  final VoidCallback onDelete;

  const BookingTemplateTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.onLaunch,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
      decoration: BoxDecoration(
        color: p.cardFill,
        borderRadius: BorderRadius.circular(HigTokens.rCard),
        border: Border.all(color: p.glassBorder),
      ),
      child: Row(
        children: [
          Icon(Icons.bookmark_added_outlined, size: 18, color: p.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                label(
                  title,
                  size: HigTokens.subhead,
                  weight: FontWeight.w700,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                label(
                  subtitle,
                  size: HigTokens.footnote,
                  color: p.muted,
                  tabularFigures: true,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          GlassButton(
            compact: true,
            primary: true,
            text: '一键发起',
            onPressed: onLaunch,
          ),
          IconButton(
            tooltip: '删除模板',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.close_rounded, size: 18, color: p.muted),
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}

/// Illustrated Frosted-Glass Empty State with clear next-step guidance (A9).
class GlassEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final String? actionText;
  final IconData? actionIcon;
  final VoidCallback? onAction;

  const GlassEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle = '',
    this.actionText,
    this.actionIcon,
    this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: p.accentSoft,
              border: Border.all(color: p.glassBorder, width: 1.1),
            ),
            alignment: Alignment.center,
            child: Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: p.cardFill,
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 24, color: p.ink),
            ),
          ),
          const SizedBox(height: 14),
          label(
            title,
            size: HigTokens.headline,
            weight: FontWeight.w700,
            align: TextAlign.center,
          ),
          if (subtitle.isNotEmpty) ...[
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: label(
                subtitle,
                size: HigTokens.subhead,
                color: p.muted,
                align: TextAlign.center,
              ),
            ),
          ],
          if (actionText != null && onAction != null) ...[
            const SizedBox(height: 16),
            GlassButton(
              primary: true,
              compact: true,
              icon: actionIcon,
              text: actionText!,
              onPressed: onAction,
            ),
          ],
        ],
      ),
    );
  }
}

/// Shimmering Frosted-Glass Skeleton Loader shown while campus data syncs on startup (A9).
class GlassSkeletonView extends StatefulWidget {
  const GlassSkeletonView({super.key});

  @override
  State<GlassSkeletonView> createState() => _GlassSkeletonViewState();
}

class _GlassSkeletonViewState extends State<GlassSkeletonView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    return AnimatedBuilder(
      animation: _pulse,
      builder: (context, _) {
        final alpha = lerpDouble(0.28, 0.62, Curves.easeInOut.transform(_pulse.value))!;
        Widget bar(double widthFactor, double height) => FractionallySizedBox(
          widthFactor: widthFactor,
          alignment: Alignment.centerLeft,
          child: Container(
            height: height,
            decoration: BoxDecoration(
              color: p.muted.withValues(alpha: alpha * 0.36),
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        );

        return ListView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          children: [
            for (int card = 0; card < 2; card++)
              Container(
                margin: const EdgeInsets.only(bottom: 16),
                padding: const EdgeInsets.all(20),
                decoration: panel(context),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    bar(0.32, 20),
                    const SizedBox(height: 16),
                    for (int row = 0; row < 3; row++) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: p.muted.withValues(alpha: alpha * 0.32),
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  bar(0.55, 14),
                                  const SizedBox(height: 8),
                                  bar(0.82, 12),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 让 [GlassDialog] 以锚定小窗形式嵌入浮层：不居中、不加外边距，关闭按钮走 [onClose]。
class GlassMiniWindowScope extends InheritedWidget {
  final VoidCallback onClose;
  final double maxHeight;

  const GlassMiniWindowScope({
    super.key,
    required this.onClose,
    required this.maxHeight,
    required super.child,
  });

  static GlassMiniWindowScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassMiniWindowScope>();

  static bool isActive(BuildContext context) =>
      context.getInheritedWidgetOfExactType<GlassMiniWindowScope>() != null;

  @override
  bool updateShouldNotify(GlassMiniWindowScope old) =>
      old.maxHeight != maxHeight || old.onClose != onClose;
}

class GlassDialog extends StatelessWidget {
  final String title;
  final Widget? titleTrailing;
  final Widget content;
  final List<Widget> actions;
  final double maxWidth;
  final bool dismissible;
  final VoidCallback? onClose;

  const GlassDialog({
    super.key,
    required this.title,
    required this.content,
    this.titleTrailing,
    this.actions = const [],
    this.maxWidth = 460,
    this.dismissible = true,
    this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final p = CampusPalette.of(context);
    final mini = GlassMiniWindowScope.maybeOf(context);
    final close = onClose ?? mini?.onClose;
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    // 键盘弹起时可视高度很小：按钮跟内容一起滚动，否则按钮会被压在键盘下面够不着
    final actionsScroll = keyboardInset > 0 && actions.isNotEmpty;
    final actionBar = Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 8,
      children: actions,
    );
    final body = Material(
      color: Colors.transparent,
      child: Glass(
        radius: HigTokens.rModal,
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
        // 弹窗里有输入框：不在其下垫原生 UiKitView，触摸落到原生层会抢走焦点
        nativeIosGlass: false,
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
                      fontSize: HigTokens.title2,
                      fontWeight: FontWeight.w700,
                      color: p.ink,
                    ),
                  ),
                ),
                if (titleTrailing != null) ...[
                  titleTrailing!,
                  const SizedBox(width: 4),
                ],
                if (dismissible)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '关闭',
                    onPressed: close ?? () => Navigator.of(context).maybePop(),
                    icon: Icon(Icons.close_rounded, color: p.muted, size: 21),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Flexible(
              child: SingleChildScrollView(
                // 键盘升降时只追加/移走尾部按钮，content 始终是第一个子节点，输入框不会被重建而丢焦点
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    content,
                    if (actionsScroll) ...[
                      const SizedBox(height: 18),
                      actionBar,
                    ],
                  ],
                ),
              ),
            ),
            if (actions.isNotEmpty && !actionsScroll) ...[
              const SizedBox(height: 18),
              actionBar,
            ],
          ],
        ),
      ),
    );
    if (mini != null) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: mini.maxHeight),
        child: body,
      );
    }
    final screenH = MediaQuery.sizeOf(context).height;
    final topSafe = MediaQuery.paddingOf(context).top;
    final maxH = keyboardInset > 0
        ? (screenH - keyboardInset - topSafe - 16).clamp(160.0, double.infinity)
        : screenH * 0.86;
    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      padding: EdgeInsets.only(bottom: keyboardInset, top: keyboardInset > 0 ? topSafe : 0),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxH),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: body,
          ),
        ),
      ),
    );
  }
}

/// PointerInterceptor-protected Liquid Glass option picker modal (F1 safe).
Future<String?> showGlassOptionPicker({
  required BuildContext context,
  required String title,
  required Map<String, String> options,
  required String currentValue,
}) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  const rowExtent = 50.0;
  final selectedIdx = options.keys.toList().indexOf(currentValue);
  final scroll = ScrollController(
    initialScrollOffset: selectedIdx > 2 ? (selectedIdx - 2) * rowExtent : 0,
  );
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
              intercepting: interceptScenePointers,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => Navigator.of(c).maybePop(),
                child: const SizedBox.expand(),
              ),
            ),
          ),
          PointerInterceptor(
            intercepting: interceptScenePointers,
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
                      radius: HigTokens.rSheet,
                      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
                      nativeIosGlass: false,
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
                                  style: TextStyle(color: p.muted, fontSize: HigTokens.body),
                                ),
                              ),
                            )
                          else
                            Flexible(
                              child: ListView.builder(
                                controller: scroll,
                                shrinkWrap: true,
                                itemExtent: rowExtent,
                                itemCount: entries.length,
                                itemBuilder: (_, idx) {
                                  final e = entries[idx];
                                  final selected = e.key == currentValue;
                                  return Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 2),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(HigTokens.rControl),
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
                                          borderRadius: BorderRadius.circular(HigTokens.rControl),
                                        ),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                e.value,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: HigTokens.body,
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
  ).whenComplete(
    // 退场动画仍在使用列表，等它结束再释放
    () => Future<void>.delayed(const Duration(milliseconds: 400), scroll.dispose),
  );
}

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
                      fontSize: HigTokens.footnote,
                      color: p.muted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                Text(
                  display,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: HigTokens.body,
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
                fontSize: HigTokens.body,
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
          borderRadius: BorderRadius.circular(HigTokens.rControl),
          onTap: choices.isEmpty
              ? null
              : () async {
                  final picked = await showGlassOptionPicker(
                    context: context,
                    title: '选择$title',
                    options: choices,
                    currentValue: value,
                  );
                  if (!context.mounted || picked == null || picked == value) {
                    return;
                  }
                  onChanged(picked);
                },
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: 13,
              vertical: showLabelCaption ? 8 : 10.5,
            ),
            decoration: BoxDecoration(
              color: p.inputFill,
              borderRadius: BorderRadius.circular(HigTokens.rControl),
              border: Border.all(color: p.glassBorder),
            ),
            child: content,
          ),
        ),
      ),
    );
  }
}

/// 二级页「从屏幕左缘向右滑」返回（iOS 习惯；Android 另有系统返回/预测性返回，由 PopScope 处理）。
/// 只响应触摸、起点在左缘 [edge] 以内、以水平为主的滑动；用 Listener 旁观指针，不参与手势竞争，
/// 因此不会影响内部列表滚动与按钮点击。
class EdgeSwipeBack extends StatefulWidget {
  final VoidCallback onBack;
  final Widget child;
  const EdgeSwipeBack({super.key, required this.onBack, required this.child});

  @override
  State<EdgeSwipeBack> createState() => _EdgeSwipeBackState();
}

class _EdgeSwipeBackState extends State<EdgeSwipeBack> {
  static const double edge = 24;
  static const double trigger = 72;
  int? _pointer;
  Offset _start = Offset.zero;
  bool _fired = false;

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (e) {
      if (_pointer == null &&
          e.kind == PointerDeviceKind.touch &&
          e.localPosition.dx <= edge) {
        _pointer = e.pointer;
        _start = e.localPosition;
        _fired = false;
      }
    },
    onPointerMove: (e) {
      if (e.pointer != _pointer || _fired) return;
      final d = e.localPosition - _start;
      if (d.dx >= trigger && d.dx > d.dy.abs() * 1.5) {
        _fired = true;
        widget.onBack();
      }
    },
    onPointerUp: (e) {
      if (e.pointer == _pointer) _pointer = null;
    },
    onPointerCancel: (e) {
      if (e.pointer == _pointer) _pointer = null;
    },
    child: widget.child,
  );
}

import 'dart:ui_web' as ui;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

bool loadSavedDarkMode() {
  try {
    return web.window.localStorage.getItem('campus_dark_mode') == '1';
  } catch (_) {
    return false;
  }
}

void saveDarkMode(bool dark) {
  try {
    web.window.localStorage.setItem('campus_dark_mode', dark ? '1' : '0');
  } catch (_) {}
}

class SceneBlurLayer extends StatefulWidget {
  final double radius;
  final double sigma;
  const SceneBlurLayer({super.key, required this.radius, this.sigma = 22});
  @override
  State<SceneBlurLayer> createState() => _SceneBlurLayerState();
}

class _SceneBlurLayerState extends State<SceneBlurLayer> {
  static int _seq = 0;
  late final String _viewType = 'campus-glass-blur-${_seq++}';
  late final web.HTMLDivElement _div;

  void _applyStyle() {
    final r = widget.radius.toStringAsFixed(1);
    final b = widget.sigma.toStringAsFixed(1);
    _div.style.cssText =
        'width:100%;height:100%;pointer-events:none;border-radius:${r}px;'
        'backdrop-filter:blur(${b}px) saturate(145%);'
        '-webkit-backdrop-filter:blur(${b}px) saturate(145%);'
        'overflow:hidden;';
  }

  @override
  void initState() {
    super.initState();
    _div = web.HTMLDivElement();
    _applyStyle();
    ui.platformViewRegistry.registerViewFactory(_viewType, (_) => _div);
  }

  @override
  void didUpdateWidget(covariant SceneBlurLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.radius != widget.radius || oldWidget.sigma != widget.sigma) {
      _applyStyle();
    }
  }

  @override
  Widget build(BuildContext context) =>
      IgnorePointer(child: HtmlElementView(viewType: _viewType));
}

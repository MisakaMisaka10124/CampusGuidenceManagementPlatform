import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

bool get useAppleNativeLiquidGlass => false;

Future<bool> initSavedDarkMode() async => loadSavedDarkMode();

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

class AppleNativeGlassLayer extends StatelessWidget {
  final double radius;
  final bool dark;
  const AppleNativeGlassLayer({
    super.key,
    required this.radius,
    required this.dark,
  });
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

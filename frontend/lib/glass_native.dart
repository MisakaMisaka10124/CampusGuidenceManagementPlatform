import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'session_native.dart' show resolveCampusAppSupportDir;

/// On iOS, activates Apple's official OS-level UIGlassEffect (Liquid Glass) platform view.
/// On Android, uses our custom multi-layer Flutter refractive Liquid Glass widget.
bool get useAppleNativeLiquidGlass => Platform.isIOS;

bool _cachedDarkMode = false;
File? _resolvedThemeFile;

Future<File?> _themeFileAsync() async {
  if (_resolvedThemeFile != null) return _resolvedThemeFile;
  final dir = await resolveCampusAppSupportDir();
  if (dir == null) return null;
  _resolvedThemeFile = File(
    '${dir.path}${Platform.pathSeparator}campus_atlas_dark_mode.flag',
  );
  return _resolvedThemeFile;
}

/// Initializes saved dark-mode preference from the app-private support directory
/// (never touches Directory.systemTemp, F-45).
Future<bool> initSavedDarkMode() async {
  try {
    final file = await _themeFileAsync();
    if (file != null && await file.exists()) {
      _cachedDarkMode = (await file.readAsString()).trim() == '1';
    }
  } catch (_) {}
  return _cachedDarkMode;
}

bool loadSavedDarkMode() => _cachedDarkMode;

void saveDarkMode(bool dark) {
  _cachedDarkMode = dark;
  _themeFileAsync().then((file) async {
    if (file == null) return;
    try {
      await file.writeAsString(dark ? '1' : '0', flush: true);
    } catch (_) {}
  });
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
  Widget build(BuildContext context) {
    if (!Platform.isIOS) return const SizedBox.shrink();
    return IgnorePointer(
      child: UiKitView(
        key: ValueKey('ios-glass-$dark-${radius.round()}'),
        viewType: 'cn.campusatlas/liquid_glass',
        creationParams: <String, dynamic>{'radius': radius, 'dark': dark},
        creationParamsCodec: const StandardMessageCodec(),
      ),
    );
  }
}

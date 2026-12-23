import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'api_config.dart';
import 'session_native.dart' show resolveCampusAppSupportDir;

/// On iOS, activates Apple's official OS-level UIGlassEffect (Liquid Glass) platform view.
/// On Android, uses our custom multi-layer Flutter refractive Liquid Glass widget.
bool get useAppleNativeLiquidGlass => Platform.isIOS;

bool _cachedDarkMode = false;
String _cachedTemplatesJson = '';
File? _resolvedThemeFile;
File? _resolvedTemplatesFile;

bool get supportsBrowserFileUpload => false;

Future<File?> _themeFileAsync() async {
  if (_resolvedThemeFile != null) return _resolvedThemeFile;
  final dir = await resolveCampusAppSupportDir();
  if (dir == null) return null;
  _resolvedThemeFile = File(
    '${dir.path}${Platform.pathSeparator}campus_atlas_dark_mode.flag',
  );
  return _resolvedThemeFile;
}

Future<File?> _templatesFileAsync() async {
  if (_resolvedTemplatesFile != null) return _resolvedTemplatesFile;
  final dir = await resolveCampusAppSupportDir();
  if (dir == null) return null;
  _resolvedTemplatesFile = File(
    '${dir.path}${Platform.pathSeparator}campus_booking_templates.json',
  );
  return _resolvedTemplatesFile;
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

Future<String> initSavedBookingTemplates() async {
  try {
    final file = await _templatesFileAsync();
    if (file != null && await file.exists()) {
      _cachedTemplatesJson = await file.readAsString();
    }
  } catch (_) {}
  return _cachedTemplatesJson;
}

String loadSavedBookingTemplates() => _cachedTemplatesJson;

void saveBookingTemplates(String jsonStr) {
  _cachedTemplatesJson = jsonStr;
  _templatesFileAsync().then((file) async {
    if (file == null) return;
    try {
      await file.writeAsString(jsonStr, flush: true);
    } catch (_) {}
  });
}

Future<String?> pickLocalTextFile({String accept = '.csv,.json,.txt'}) async =>
    null;

Future<String?> readLocalTextFileByPath(String path) async {
  final clean = path.trim();
  if (clean.isEmpty) return null;
  final f = File(clean);
  if (!await f.exists()) {
    throw Exception('找不到指定文件：$clean');
  }
  final len = await f.length();
  if (len > 4 * 1024 * 1024) {
    throw Exception('文件超过 4MB 大小上限，请拆分后导入');
  }
  return f.readAsString();
}

/// A3: Save exported text file (.ics) into app-private support directory on native platforms.
Future<String?> downloadTextFile(
  String filename,
  String content, {
  String mimeType = 'text/calendar;charset=utf-8',
}) async {
  try {
    final dir = await resolveCampusAppSupportDir();
    if (dir == null) return null;
    final cleanName = filename.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final f = File('${dir.path}${Platform.pathSeparator}$cleanName');
    await f.writeAsString(content, flush: true);
    return f.path;
  } catch (_) {
    return null;
  }
}

/// B7: On native builds without image_picker plugin, returns null so UI displays path/skip gracefully.
Future<String?> pickLocalImageDataUrl() async => null;

/// A8: Build absolute deep-link URL pointing to the configured backend web origin
/// (the backend hosts the Web build, so the link opens in any browser).
/// Returns an empty string when only a loopback/emulator origin is known, because such a link
/// cannot be opened by anyone scanning the code.
String buildCampusShareUrl(Map<String, String> params, String fallbackOrigin) {
  final base = Uri.tryParse(fallbackOrigin.trim());
  if (base == null || base.host.isEmpty) return '';
  final host = base.host.toLowerCase();
  if (host == 'localhost' ||
      host == ApiHost.devLoopbackHost ||
      host == ApiHost.androidEmulatorHost) {
    return '';
  }
  return base.replace(queryParameters: params).toString();
}

Map<String, String> readInitialShareParams() => const {};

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

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';

import 'api_config.dart';
import 'glass_shapes.dart';
import 'photo_compress.dart';
import 'session_native.dart' show resolveCampusAppSupportDir;
import 'share_link.dart';

/// On iOS, activates Apple's official OS-level UIGlassEffect (Liquid Glass) platform view.
/// On Android, uses our custom multi-layer Flutter refractive Liquid Glass widget.
bool get useAppleNativeLiquidGlass => Platform.isIOS;

bool _cachedDarkMode = false;
String _cachedTemplatesJson = '';
String _cachedIgnoredUpdateVersion = '';
File? _resolvedThemeFile;
File? _resolvedTemplatesFile;
File? _resolvedIgnoredUpdateFile;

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

Future<File?> _ignoredUpdateFileAsync() async {
  if (_resolvedIgnoredUpdateFile != null) return _resolvedIgnoredUpdateFile;
  final dir = await resolveCampusAppSupportDir();
  if (dir == null) return null;
  _resolvedIgnoredUpdateFile = File(
    '${dir.path}${Platform.pathSeparator}campus_ignored_update_version.txt',
  );
  return _resolvedIgnoredUpdateFile;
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

/// 写盘串行排队：先发起的慢写入不能在后发起的写入之后落盘覆盖新值。
Future<void> _writeQueue = Future<void>.value();

void _enqueueWrite(Future<File?> Function() target, String content) {
  _writeQueue = _writeQueue.then((_) async {
    try {
      final file = await target();
      await file?.writeAsString(content, flush: true);
    } catch (_) {}
  });
}

void saveDarkMode(bool dark) {
  _cachedDarkMode = dark;
  _enqueueWrite(_themeFileAsync, dark ? '1' : '0');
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
  _enqueueWrite(_templatesFileAsync, jsonStr);
}

Future<String> initSavedIgnoredUpdateVersion() async {
  try {
    final file = await _ignoredUpdateFileAsync();
    if (file != null && await file.exists()) {
      _cachedIgnoredUpdateVersion = (await file.readAsString()).trim();
    }
  } catch (_) {}
  return _cachedIgnoredUpdateVersion;
}

String loadSavedIgnoredUpdateVersion() => _cachedIgnoredUpdateVersion;

void saveIgnoredUpdateVersion(String version) {
  _cachedIgnoredUpdateVersion = version.trim();
  _enqueueWrite(_ignoredUpdateFileAsync, _cachedIgnoredUpdateVersion);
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

/// A3: 原生端没有接入系统分享/文件导出插件，写进应用私有目录用户也拿不到，
/// 因此返回 null，由调用方走剪贴板并如实提示。
Future<String?> downloadTextFile(
  String filename,
  String content, {
  String mimeType = 'text/calendar;charset=utf-8',
}) async =>
    null;

/// B7: 原生端未接入相册插件，返回 null；调用方需提示用户改用 Web 端上传照片。
/// 拍照或从相册选图，压成 JPEG data URL；取消返回 null，权限被拒抛 [PhotoAccessDeniedException]。
Future<String?> pickLocalImageDataUrl({bool camera = false}) async {
  final XFile? file;
  try {
    file = await ImagePicker().pickImage(
      source: camera ? ImageSource.camera : ImageSource.gallery,
      maxWidth: 1600,
      maxHeight: 1600,
      imageQuality: 90,
    );
  } on PlatformException catch (e) {
    if (e.code.contains('access_denied')) throw const PhotoAccessDeniedException();
    return null;
  }
  if (file == null) return null;
  return compute(compressPhotoDataUrl, await file.readAsBytes());
}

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
  return composeShareUrl(base, params);
}

Map<String, String> readInitialShareParams() => const {};

/// [alpha] 作为原生玻璃的着色层不透明度（iOS 26 为 `UIGlassEffect.tintColor`，旧系统为模糊层上的底色）。
/// 模糊半径无法传给 `UIGlassEffect`，由系统决定，见 `Glass` 中的 debug 提示。
class AppleNativeGlassLayer extends StatelessWidget {
  final double radius;
  final bool dark;
  final double? alpha;
  final bool interactive;
  final Color? tint;
  const AppleNativeGlassLayer({
    super.key,
    required this.radius,
    required this.dark,
    this.alpha,
    this.interactive = false,
    this.tint,
  });

  @override
  Widget build(BuildContext context) {
    if (!Platform.isIOS) return const SizedBox.shrink();
    // 原生视图被触摸时会向框架要焦点，不排除的话会把输入框的焦点抢走、键盘收起
    return ExcludeFocus(
      child: IgnorePointer(
        child: UiKitView(
          key: ValueKey(
            'ios-glass-$dark-$radius-$alpha-$interactive-${tint?.toARGB32()}',
          ),
          viewType: 'cn.campusatlas/liquid_glass',
          creationParams: <String, dynamic>{
            'radius': radius,
            'dark': dark,
            'alpha': ?alpha,
            'interactive': interactive,
            'tint': ?tint?.toARGB32(),
          },
          creationParamsCodec: const StandardMessageCodec(),
        ),
      ),
    );
  }
}

/// 一个原生容器承载一组玻璃形状与原生玻璃按钮（iOS 26 `UIGlassContainerEffect`，相邻形状由系统融合）。
/// 形状随 [controller] 变化整体下发；按钮点击经 MethodChannel 回到 Dart。
class AppleNativeGlassGroupLayer extends StatefulWidget {
  final GlassShapesController controller;
  const AppleNativeGlassGroupLayer({super.key, required this.controller});

  @override
  State<AppleNativeGlassGroupLayer> createState() =>
      _AppleNativeGlassGroupLayerState();
}

class _AppleNativeGlassGroupLayerState
    extends State<AppleNativeGlassGroupLayer> {
  MethodChannel? _channel;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_push);
  }

  @override
  void didUpdateWidget(AppleNativeGlassGroupLayer old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_push);
      widget.controller.addListener(_push);
      _push();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_push);
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  void _push() {
    _channel
        ?.invokeMethod<void>('setShapes', widget.controller.serialize())
        .catchError((Object _) {});
  }

  void _created(int id) {
    _channel?.setMethodCallHandler(null);
    final ch = MethodChannel('cn.campusatlas/liquid_glass_group/$id');
    ch.setMethodCallHandler((call) async {
      if (call.method == 'tap' && call.arguments is String) {
        widget.controller.dispatchTap(call.arguments as String);
      }
    });
    _channel = ch;
    _push();
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isIOS) return const SizedBox.shrink();
    return ExcludeFocus(
      child: UiKitView(
        viewType: 'cn.campusatlas/liquid_glass_group',
        creationParams: const <String, dynamic>{},
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _created,
        // 按钮按下要立刻交给原生，系统的按压形变才会即时出现；非按钮区域由外层 hitTest 过滤掉
        gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
          Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
        },
      ),
    );
  }
}

import 'dart:async';
import 'dart:js_interop';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import 'glass_shapes.dart';
import 'share_link.dart';

bool get useAppleNativeLiquidGlass => false;
bool get supportsBrowserFileUpload => true;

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

Future<String> initSavedBookingTemplates() async => loadSavedBookingTemplates();

String loadSavedBookingTemplates() {
  try {
    return web.window.localStorage.getItem('campus_booking_templates') ?? '';
  } catch (_) {
    return '';
  }
}

void saveBookingTemplates(String jsonStr) {
  try {
    web.window.localStorage.setItem('campus_booking_templates', jsonStr);
  } catch (_) {}
}

Future<String> initSavedIgnoredUpdateVersion() async =>
    loadSavedIgnoredUpdateVersion();

String loadSavedIgnoredUpdateVersion() {
  try {
    return (web.window.localStorage.getItem('campus_ignored_update_version') ??
            '')
        .trim();
  } catch (_) {
    return '';
  }
}

void saveIgnoredUpdateVersion(String version) {
  try {
    web.window.localStorage.setItem(
      'campus_ignored_update_version',
      version.trim(),
    );
  } catch (_) {}
}

const int _maxTextBytes = 10 * 1024 * 1024;
const int _maxImageBytes = 25 * 1024 * 1024;

Future<String?> pickLocalTextFile({String accept = '.csv,.json,.txt'}) async {
  final completer = Completer<String?>();
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = accept;

  input.onchange = (web.Event _) {
    final files = input.files;
    if (files == null || files.length == 0) {
      if (!completer.isCompleted) completer.complete(null);
      return;
    }
    final file = files.item(0);
    if (file == null) {
      if (!completer.isCompleted) completer.complete(null);
      return;
    }
    final reader = web.FileReader();
    reader.onload = (web.Event _) {
      final result = reader.result;
      if (!completer.isCompleted) {
        completer.complete(result?.dartify()?.toString());
      }
    }.toJS;
    reader.onerror = (web.Event _) {
      if (!completer.isCompleted) completer.complete(null);
    }.toJS;
    reader.onabort = reader.onerror;
    if (file.size > _maxTextBytes) {
      completer.complete(null);
      return;
    }
    reader.readAsText(file, 'UTF-8');
  }.toJS;

  input.oncancel = (web.Event _) {
    if (!completer.isCompleted) completer.complete(null);
  }.toJS;

  input.click();
  return completer.future;
}

Future<String?> readLocalTextFileByPath(String path) async => null;

/// 触发浏览器下载并返回文件名；浏览器不回报是否真正保存，调用方只能提示「已开始下载」。
Future<String?> downloadTextFile(
  String filename,
  String content, {
  String mimeType = 'text/calendar;charset=utf-8',
}) async {
  try {
    final blob = web.Blob(
      [content.toJS].toJS,
      web.BlobPropertyBag(type: mimeType),
    );
    final url = web.URL.createObjectURL(blob);
    final anchor = web.HTMLAnchorElement()
      ..href = url
      ..download = filename
      ..style.display = 'none';
    web.document.body?.appendChild(anchor);
    anchor.click();
    anchor.remove();
    Future<void>.delayed(
      const Duration(seconds: 2),
      () => web.URL.revokeObjectURL(url),
    );
    return filename;
  } catch (_) {
    return null;
  }
}

/// B7: Pick a local image file in browser and compress via offscreen Canvas to JPEG <= 180KB data URL.
Future<String?> pickLocalImageDataUrl({bool camera = false}) async {
  final completer = Completer<String?>();
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = 'image/jpeg,image/png,image/webp';

  input.onchange = (web.Event _) {
    final files = input.files;
    if (files == null || files.length == 0) {
      if (!completer.isCompleted) completer.complete(null);
      return;
    }
    final file = files.item(0);
    if (file == null) {
      if (!completer.isCompleted) completer.complete(null);
      return;
    }
    final reader = web.FileReader();
    reader.onload = (web.Event _) {
      final rawUrl = reader.result?.dartify()?.toString();
      if (rawUrl == null || rawUrl.isEmpty) {
        if (!completer.isCompleted) completer.complete(null);
        return;
      }
      final img = web.HTMLImageElement();
      img.onload = (web.Event _) {
        try {
          final srcW = img.naturalWidth;
          final srcH = img.naturalHeight;
          if (srcW <= 0 || srcH <= 0) {
            if (!completer.isCompleted) completer.complete(null);
            return;
          }
          String? result;
          // 后端上限 320000 字符；压不下来就继续缩小尺寸，仍超限则返回 null
          for (
            var maxDim = 800;
            maxDim >= 280 && result == null;
            maxDim = (maxDim * 0.7).round()
          ) {
            final scale = math.min(1.0, maxDim / math.max(srcW, srcH));
            final w = math.max(1, (srcW * scale).round());
            final h = math.max(1, (srcH * scale).round());
            final cvs = web.HTMLCanvasElement()
              ..width = w
              ..height = h;
            final ctx = cvs.getContext('2d') as web.CanvasRenderingContext2D?;
            if (ctx == null) break;
            // JPEG 没有透明通道，先铺白底，免得透明 PNG 变成黑底
            ctx.fillStyle = '#ffffff'.toJS;
            ctx.fillRect(0, 0, w, h);
            ctx.drawImage(img, 0, 0, w, h);
            for (final q in const [0.72, 0.5]) {
              final out = cvs.toDataURL('image/jpeg', q.toJS);
              if (out.length <= 300000) {
                result = out;
                break;
              }
            }
          }
          if (!completer.isCompleted) completer.complete(result);
        } catch (_) {
          if (!completer.isCompleted) completer.complete(null);
        }
      }.toJS;
      img.onerror = (web.Event _) {
        if (!completer.isCompleted) completer.complete(null);
      }.toJS;
      img.src = rawUrl;
    }.toJS;
    reader.onerror = (web.Event _) {
      if (!completer.isCompleted) completer.complete(null);
    }.toJS;
    reader.onabort = reader.onerror;
    if (file.size > _maxImageBytes) {
      completer.complete(null);
      return;
    }
    reader.readAsDataURL(file);
  }.toJS;

  input.oncancel = (web.Event _) {
    if (!completer.isCompleted) completer.complete(null);
  }.toJS;

  input.click();
  return completer.future;
}

/// A8: Build absolute deep-link URL using current browser origin + path.
String buildCampusShareUrl(Map<String, String> params, String fallbackOrigin) {
  try {
    return composeShareUrl(Uri.parse(web.window.location.href), params);
  } catch (_) {
    return composeShareUrl(Uri.parse(fallbackOrigin), params);
  }
}

/// A8: Read initial browser deep-link query params (?share=building|room|route&...).
Map<String, String> readInitialShareParams() {
  try {
    final u = Uri.parse(web.window.location.href);
    return Map<String, String>.from(u.queryParameters);
  } catch (_) {
    return const {};
  }
}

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
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class AppleNativeGlassGroupLayer extends StatelessWidget {
  final GlassShapesController controller;
  const AppleNativeGlassGroupLayer({super.key, required this.controller});
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

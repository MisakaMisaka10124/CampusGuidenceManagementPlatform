import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import 'glass_shapes.dart';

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
    reader.readAsText(file, 'UTF-8');
  }.toJS;

  input.oncancel = (web.Event _) {
    if (!completer.isCompleted) completer.complete(null);
  }.toJS;

  input.click();
  return completer.future;
}

Future<String?> readLocalTextFileByPath(String path) async => null;

/// A3: Trigger browser file download (e.g. .ics standard calendar file).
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
Future<String?> pickLocalImageDataUrl() async {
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
          const maxDim = 800;
          var w = img.naturalWidth;
          var h = img.naturalHeight;
          if (w <= 0 || h <= 0) {
            if (!completer.isCompleted) completer.complete(null);
            return;
          }
          if (w > maxDim || h > maxDim) {
            if (w >= h) {
              h = (h * maxDim / w).round();
              w = maxDim;
            } else {
              w = (w * maxDim / h).round();
              h = maxDim;
            }
          }
          final cvs = web.HTMLCanvasElement()
            ..width = w
            ..height = h;
          final ctx = cvs.getContext('2d') as web.CanvasRenderingContext2D?;
          ctx?.drawImage(img, 0, 0, w, h);
          var out = cvs.toDataURL('image/jpeg', 0.72.toJS);
          if (out.length > 260000) {
            out = cvs.toDataURL('image/jpeg', 0.50.toJS);
          }
          if (!completer.isCompleted) completer.complete(out);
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
    final base = Uri.parse(web.window.location.href);
    return base.replace(queryParameters: params, fragment: '').toString();
  } catch (_) {
    final base = Uri.parse(fallbackOrigin);
    return base.replace(queryParameters: params).toString();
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

import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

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

import 'dart:io';

import 'package:flutter/widgets.dart';

File get _themeFile =>
    File('${Directory.systemTemp.path}/campus_atlas_dark_mode.flag');

bool loadSavedDarkMode() {
  try {
    return _themeFile.existsSync() &&
        _themeFile.readAsStringSync().trim() == '1';
  } catch (_) {
    return false;
  }
}

void saveDarkMode(bool dark) {
  try {
    _themeFile.writeAsStringSync(dark ? '1' : '0');
  } catch (_) {}
}

class SceneBlurLayer extends StatelessWidget {
  final double radius;
  final double sigma;
  const SceneBlurLayer({super.key, required this.radius, this.sigma = 22});
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

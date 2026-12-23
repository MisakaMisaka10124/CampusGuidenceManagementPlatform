import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'session_native.dart' show resolveCampusStorageDir;

//
//                       _oo0oo_
//                      o8888888o
//                      88" . "88
//                      (| -_- |)
//                      0\  =  /0
//                    ___/`---'\___
//                  .' \\|     |// '.
//                 / \\|||  :  |||// \
//                / _||||| -:- |||||- \
//               |   | \\\  -  /// |   |
//               | \_|  ''\---/''  |_/ |
//               \  .-\__  '-'  ___/-. /
//             ___'. .'  /--.--\  `. .'___
//          ."" '<  `.___\_<|>_/___.' >' "".
//         | | :  `- \`.;`\ _ /`;.`/ - ` : | |
//         \  \ `-.   \_ __\ /__ _/   .-` /  /
//     =====`-.____`.___ \_____/___.-`____.-'=====
//                       `=---='
//
//
//     ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
//
//               佛祖保佑         永无BUG
//

/// On iOS, activates Apple's official OS-level UIGlassEffect (Liquid Glass) platform view.
/// On Android, uses our custom multi-layer Flutter refractive Liquid Glass widget.
bool get useAppleNativeLiquidGlass => Platform.isIOS;

File get _themeFile =>
    File('${resolveCampusStorageDir().path}/campus_atlas_dark_mode.flag');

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
    _themeFile.writeAsStringSync(dark ? '1' : '0', flush: true);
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

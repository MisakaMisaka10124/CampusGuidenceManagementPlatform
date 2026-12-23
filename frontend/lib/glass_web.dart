import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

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

bool get useAppleNativeLiquidGlass => false;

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

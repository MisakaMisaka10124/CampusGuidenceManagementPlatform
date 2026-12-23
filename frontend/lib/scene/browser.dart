import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui_web' as ui;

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

const String kSceneAssetVersion = 'v=10';

class CampusScene extends StatefulWidget {
  final Map<String, dynamic> config;
  final ValueChanged<Map<String, dynamic>> onEvent;
  const CampusScene({super.key, required this.config, required this.onEvent});
  @override
  State<CampusScene> createState() => _Scene();
}

class _Scene extends State<CampusScene> {
  static int sequence = 0;
  late final String id = 'campus-scene-${sequence++}';
  late final web.HTMLIFrameElement frame;
  late final JSFunction listener;
  String _lastSentPayload = '';
  bool _sceneReady = false;

  @override
  void initState() {
    super.initState();
    frame = web.HTMLIFrameElement()
      ..src = 'scene.html?$kSceneAssetVersion'
      ..title = '三维校园'
      ..allowFullscreen = true;
    frame.style.cssText = 'border:0;width:100%;height:100%;display:block';
    ui.platformViewRegistry.registerViewFactory(id, (_) => frame);
    listener = ((web.MessageEvent e) {
      if (e.origin != web.window.location.origin ||
          e.source != frame.contentWindow) {
        return;
      }
      final data = e.data.dartify();
      if (data is! String) return;
      try {
        final decoded = jsonDecode(data);
        if (decoded is! Map<String, dynamic>) return;
        if (decoded['kind'] == 'ready') {
          _sceneReady = true;
          _lastSentPayload = '';
          send();
        } else {
          widget.onEvent(decoded);
        }
      } catch (_) {}
    }).toJS;
    web.window.addEventListener('message', listener);
  }

  void send() {
    if (!_sceneReady) return;
    final payload = jsonEncode(widget.config);
    if (payload == _lastSentPayload) return;
    _lastSentPayload = payload;
    frame.contentWindow?.postMessage(
      payload.toJS,
      web.window.location.origin.toJS,
    );
  }

  @override
  void didUpdateWidget(CampusScene old) {
    super.didUpdateWidget(old);
    send();
  }

  @override
  void dispose() {
    web.window.removeEventListener('message', listener);
    frame.src = 'about:blank';
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HtmlElementView(viewType: id);
}

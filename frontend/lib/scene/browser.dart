import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui_web' as ui;

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

const String kSceneAssetVersion = 'v=18';

class CampusScene extends StatefulWidget {
  final Map<String, dynamic> config;
  final ValueChanged<Map<String, dynamic>> onEvent;
  const CampusScene({super.key, required this.config, required this.onEvent});
  @override
  State<CampusScene> createState() => _Scene();
}

const String _viewType = 'campus-scene';
bool _factoryRegistered = false;
int _nextFrameKey = 0;
final Map<int, web.HTMLIFrameElement> _frames = {};

class _Scene extends State<CampusScene> {
  late final web.HTMLIFrameElement frame;
  final int _frameKey = _nextFrameKey++;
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
    _frames[_frameKey] = frame;
    // 工厂全局只注册一次（Flutter Web 不支持注销）。creationParams 要经平台通道编码，
    // 不能直接传 iframe 这种 JS 对象，否则视图创建失败、场景整块空白；这里只传整数编号
    if (!_factoryRegistered) {
      _factoryRegistered = true;
      ui.platformViewRegistry.registerViewFactory(
        _viewType,
        (int _, {Object? params}) => _frames[params! as int]!,
      );
    }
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
    final target = frame.contentWindow;
    if (target == null) return;
    try {
      target.postMessage(payload.toJS, web.window.location.origin.toJS);
      _lastSentPayload = payload;
    } catch (_) {}
  }

  @override
  void didUpdateWidget(CampusScene old) {
    super.didUpdateWidget(old);
    send();
  }

  @override
  void dispose() {
    web.window.removeEventListener('message', listener);
    _frames.remove(_frameKey);
    frame.src = 'about:blank';
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      HtmlElementView(viewType: _viewType, creationParams: _frameKey);
}

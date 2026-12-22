import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Serves bundled 3D WebGL2 campus assets (`web/scene.html`, `web/scene.js`, `web/scene-assets/*`)
/// over a local loopback HTTP server (`127.0.0.1:<ephemeral>`) into a hardware-accelerated
/// native platform WebView (`WKWebView` on iOS, `android.webkit.WebView` on Android).
class _LocalSceneAssetServer {
  static HttpServer? _server;
  static Future<int>? _starting;

  static Future<int> ensureRunning() {
    if (_server != null) return Future.value(_server!.port);
    if (_starting != null) return _starting!;
    final completer = Completer<int>();
    _starting = completer.future;
    () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server = srv;
      srv.listen((HttpRequest req) async {
        try {
          var path = req.uri.path;
          if (path == '/' || path.isEmpty) path = '/scene.html';
          final clean = path.startsWith('/') ? path.substring(1) : path;
          final assetKey = 'web/$clean';
          final byteData = await rootBundle.load(assetKey);
          final bytes = byteData.buffer.asUint8List(
            byteData.offsetInBytes,
            byteData.lengthInBytes,
          );
          final contentType = clean.endsWith('.html')
              ? ContentType.html
              : clean.endsWith('.js')
              ? ContentType('application', 'javascript', charset: 'utf-8')
              : clean.endsWith('.json')
              ? ContentType.json
              : clean.endsWith('.jpg')
              ? ContentType('image', 'jpeg')
              : clean.endsWith('.webp')
              ? ContentType('image', 'webp')
              : ContentType.binary;
          req.response.headers.contentType = contentType;
          req.response.headers.set('Cache-Control', 'no-cache');
          if (clean.endsWith('.gz')) {
            // Native iOS NSURLSession & Android WebView decompress HTTP gzip in C++ automatically
            req.response.headers.set('Content-Encoding', 'gzip');
          }
          req.response.add(bytes);
          await req.response.close();
        } catch (_) {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });
      completer.complete(srv.port);
    }();
    return _starting!;
  }
}

class CampusScene extends StatefulWidget {
  final Map<String, dynamic> config;
  final ValueChanged<Map<String, dynamic>> onEvent;
  const CampusScene({super.key, required this.config, required this.onEvent});
  @override
  State<CampusScene> createState() => _NativeWebGlCampusSceneState();
}

class _NativeWebGlCampusSceneState extends State<CampusScene> {
  String? _sceneUrl;
  MethodChannel? _channel;
  bool _sceneReady = false;
  String _lastSentPayload = '';

  @override
  void initState() {
    super.initState();
    _LocalSceneAssetServer.ensureRunning().then((port) {
      if (mounted) {
        setState(() => _sceneUrl = 'http://127.0.0.1:$port/scene.html?v=8');
      }
    });
  }

  void _onPlatformViewCreated(int id) {
    final ch = MethodChannel('cn.campusatlas/scene_webview_$id');
    _channel = ch;
    ch.setMethodCallHandler((call) async {
      if (call.method == 'onEvent' && call.arguments is String) {
        final event =
            jsonDecode(call.arguments as String) as Map<String, dynamic>;
        if (event['kind'] == 'ready') {
          _sceneReady = true;
          _lastSentPayload = '';
          _send();
        } else {
          widget.onEvent(event);
        }
      }
    });
  }

  void _send() {
    if (!_sceneReady || _channel == null) return;
    final payload = jsonEncode(widget.config);
    if (payload == _lastSentPayload) return;
    _lastSentPayload = payload;
    _channel!.invokeMethod('sendConfig', payload);
  }

  @override
  void didUpdateWidget(covariant CampusScene oldWidget) {
    super.didUpdateWidget(oldWidget);
    _send();
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final url = _sceneUrl;
    if (url == null) {
      return const ColoredBox(
        color: Color(0xFFDCE7F2),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final params = <String, dynamic>{'url': url};
    if (Platform.isIOS) {
      return UiKitView(
        viewType: 'cn.campusatlas/scene_webview',
        creationParams: params,
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _onPlatformViewCreated,
      );
    }
    if (Platform.isAndroid) {
      return AndroidView(
        viewType: 'cn.campusatlas/scene_webview',
        creationParams: params,
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _onPlatformViewCreated,
      );
    }
    return const SizedBox.shrink();
  }
}

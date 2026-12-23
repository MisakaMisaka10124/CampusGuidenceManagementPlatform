import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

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

/// Serves bundled 3D WebGL2 campus assets (`web/scene.html`, `web/scene.js`, `web/scene-assets/*`)
/// over a local loopback HTTP server (`127.0.0.1:<ephemeral>`) into a hardware-accelerated
/// native platform WebView (`WKWebView` on iOS, `android.webkit.WebView` on Android).
class _LocalSceneAssetServer {
  static HttpServer? _server;
  static Future<int>? _starting;
  static final Map<String, Uint8List> _smallAssetCache = {};

  static const Set<String> _allowedPaths = {
    'scene.html',
    'scene.js',
    'favicon.svg',
    'scene-assets/scene.json',
    'scene-assets/campus.bin.gz',
    'scene-assets/materials.jpg',
    'scene-assets/skybox.jpg',
    'scene-assets/campus.webp',
  };

  static Future<int> ensureRunning() {
    if (_server != null) return Future.value(_server!.port);
    if (_starting != null) return _starting!;
    final completer = Completer<int>();
    _starting = completer.future;
    () async {
      try {
        final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        _server = srv;
        srv.listen((HttpRequest req) async {
          try {
            var path = req.uri.path;
            if (path == '/' || path.isEmpty) path = '/scene.html';
            final clean = path.startsWith('/') ? path.substring(1) : path;
            if (!_allowedPaths.contains(clean)) {
              req.response.statusCode = HttpStatus.notFound;
              await req.response.close();
              return;
            }
            Uint8List bytes;
            final isSmall = !clean.endsWith('.gz') && !clean.endsWith('.jpg');
            if (isSmall && _smallAssetCache.containsKey(clean)) {
              bytes = _smallAssetCache[clean]!;
            } else {
              final byteData = await rootBundle.load('web/$clean');
              bytes = byteData.buffer.asUint8List(
                byteData.offsetInBytes,
                byteData.lengthInBytes,
              );
              if (isSmall) _smallAssetCache[clean] = bytes;
            }
            final contentType = clean.endsWith('.html')
                ? ContentType.html
                : clean.endsWith('.js')
                ? ContentType('application', 'javascript', charset: 'utf-8')
                : clean.endsWith('.json')
                ? ContentType.json
                : clean.endsWith('.svg')
                ? ContentType('image', 'svg+xml', charset: 'utf-8')
                : clean.endsWith('.jpg')
                ? ContentType('image', 'jpeg')
                : clean.endsWith('.webp')
                ? ContentType('image', 'webp')
                : ContentType.binary;
            req.response.headers.contentType = contentType;
            req.response.headers.set(
              'Cache-Control',
              clean.startsWith('scene-assets/')
                  ? 'public, max-age=86400'
                  : 'no-cache',
            );
            if (clean.endsWith('.gz')) {
              req.response.headers.set('Content-Encoding', 'gzip');
            }
            req.response.add(bytes);
            await req.response.close();
          } catch (_) {
            try {
              req.response.statusCode = HttpStatus.notFound;
              await req.response.close();
            } catch (_) {}
          }
        });
        completer.complete(srv.port);
      } catch (e, st) {
        _starting = null;
        if (!completer.isCompleted) {
          completer.completeError(e, st);
        }
      }
    }();
    return completer.future;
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
  String? _loadError;
  MethodChannel? _channel;
  bool _sceneReady = false;
  String _lastSentPayload = '';

  @override
  void initState() {
    super.initState();
    if (Platform.isIOS || Platform.isAndroid) {
      _startLocalServer();
    }
  }

  void _startLocalServer() {
    setState(() {
      _loadError = null;
      _sceneUrl = null;
    });
    _LocalSceneAssetServer.ensureRunning()
        .then((port) {
          if (mounted) {
            setState(
              () => _sceneUrl =
                  'http://127.0.0.1:$port/scene.html?$kSceneAssetVersion',
            );
          }
        })
        .catchError((Object err) {
          if (mounted) {
            setState(() => _loadError = '本地三维场景服务启动失败');
          }
        });
  }

  void _onPlatformViewCreated(int id) {
    final ch = MethodChannel('cn.campusatlas/scene_webview_$id');
    _channel = ch;
    ch.setMethodCallHandler((call) async {
      if (call.method == 'onEvent' && call.arguments is String) {
        try {
          final decoded = jsonDecode(call.arguments as String);
          if (decoded is! Map<String, dynamic>) return;
          if (decoded['kind'] == 'ready') {
            _sceneReady = true;
            _lastSentPayload = '';
            _send();
          } else {
            widget.onEvent(decoded);
          }
        } catch (_) {}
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
    final isDark = widget.config['dark'] == true;
    final bgColor = isDark ? const Color(0xFF111114) : const Color(0xFFF5F5F7);
    final fgColor = isDark ? const Color(0xFFF5F5F7) : const Color(0xFF141416);

    if (!Platform.isIOS && !Platform.isAndroid) {
      return _buildDesktopFallback(bgColor, fgColor);
    }

    if (_loadError != null) {
      return ColoredBox(
        color: bgColor,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded, size: 36, color: fgColor),
              const SizedBox(height: 12),
              Text(_loadError!, style: TextStyle(color: fgColor, fontSize: 16)),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _startLocalServer,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('点击重试'),
              ),
            ],
          ),
        ),
      );
    }

    final url = _sceneUrl;
    if (url == null) {
      return ColoredBox(
        color: bgColor,
        child: Center(child: CircularProgressIndicator(color: fgColor)),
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
    return AndroidView(
      viewType: 'cn.campusatlas/scene_webview',
      creationParams: params,
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _onPlatformViewCreated,
    );
  }

  Widget _buildDesktopFallback(Color bg, Color fg) {
    final rawBuildings = (widget.config['buildings'] as List?) ?? const [];
    final selectedId = (widget.config['selected'] as String?) ?? '';
    return ColoredBox(
      color: bg,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                for (final b in rawBuildings.whereType<Map>())
                  ActionChip(
                    avatar: Icon(
                      Icons.apartment_rounded,
                      size: 18,
                      color: b['id'] == selectedId ? bg : fg,
                    ),
                    backgroundColor: b['id'] == selectedId
                        ? fg
                        : fg.withValues(alpha: 0.08),
                    label: Text(
                      '${b['name'] ?? b['id']}',
                      style: TextStyle(
                        color: b['id'] == selectedId ? bg : fg,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    onPressed: () {
                      final id = b['id']?.toString();
                      if (id != null && id.isNotEmpty) {
                        widget.onEvent({'kind': 'select', 'id': id});
                      }
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api_config.dart';

const String kSceneAssetVersion = 'v=18';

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
        // 服务被系统回收（如进入后台后端口失效）时清掉记录，下次重新启动而不是继续拿死端口
        void reset() {
          if (identical(_server, srv)) {
            _server = null;
            _starting = null;
          }
        }
        srv.listen(onDone: reset, onError: (Object _) => reset(), (HttpRequest req) async {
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
  Timer? _readyTimer;
  static const _readyTimeout = Duration(seconds: 25);

  @override
  void initState() {
    super.initState();
    if (Platform.isIOS || Platform.isAndroid) {
      _startLocalServer();
    }
  }

  void _startLocalServer() {
    _readyTimer?.cancel();
    _channel?.setMethodCallHandler(null);
    _channel = null;
    _sceneReady = false;
    setState(() {
      _loadError = null;
      _sceneUrl = null;
    });
    _LocalSceneAssetServer.ensureRunning().then((port) {
      if (mounted) {
        setState(() => _sceneUrl =
            'http://${ApiHost.sceneLoopbackHost}:$port/scene.html?$kSceneAssetVersion');
      }
    }).catchError((Object err) {
      if (mounted) {
        setState(() => _loadError = '本地三维场景服务启动失败');
      }
    });
  }

  void _failScene(String message) {
    _readyTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _sceneReady = false;
      _loadError = message;
    });
  }

  void _onPlatformViewCreated(int id) {
    _channel?.setMethodCallHandler(null);
    _sceneReady = false;
    final ch = MethodChannel('cn.campusatlas/scene_webview_$id');
    _channel = ch;
    _readyTimer?.cancel();
    _readyTimer = Timer(_readyTimeout, () {
      if (!_sceneReady && identical(_channel, ch)) _failScene('三维场景加载超时');
    });
    ch.setMethodCallHandler((call) async {
      if (!identical(_channel, ch)) return;
      if (call.method == 'onLoadError') {
        _failScene('三维场景加载失败');
        return;
      }
      if (call.method == 'onEvent' && call.arguments is String) {
        try {
          final decoded = jsonDecode(call.arguments as String);
          if (decoded is! Map<String, dynamic>) return;
          if (decoded['kind'] == 'ready') {
            _readyTimer?.cancel();
            _sceneReady = true;
            _sendFailures = 0;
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
    _channel!.invokeMethod('sendConfig', payload).then((_) {
      _sendFailures = 0;
    }).catchError((Object _) {
      // A transient refusal keeps the scene ready; only a page reload (next 'ready') resets it.
      // 期间已发出更新的配置时不能清它的标记
      if (_lastSentPayload != payload) return;
      _lastSentPayload = '';
      if (!mounted || ++_sendFailures > 3) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _send();
      });
    });
  }

  int _sendFailures = 0;

  @override
  void didUpdateWidget(covariant CampusScene oldWidget) {
    super.didUpdateWidget(oldWidget);
    _send();
  }

  @override
  void dispose() {
    _readyTimer?.cancel();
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
        child: Center(
          child: CircularProgressIndicator(color: fgColor),
        ),
      );
    }

    final params = <String, dynamic>{'url': url};
    // 场景 WebView 没有输入控件；它被触摸或重新布局时会向框架要焦点，会把弹窗输入框的焦点抢走、键盘收起
    return ExcludeFocus(
      child: Platform.isIOS
          ? UiKitView(
              viewType: 'cn.campusatlas/scene_webview',
              creationParams: params,
              creationParamsCodec: const StandardMessageCodec(),
              onPlatformViewCreated: _onPlatformViewCreated,
            )
          : AndroidView(
              viewType: 'cn.campusatlas/scene_webview',
              creationParams: params,
              creationParamsCodec: const StandardMessageCodec(),
              onPlatformViewCreated: _onPlatformViewCreated,
            ),
    );
  }

  Widget _buildDesktopFallback(Color bg, Color fg) {
    final rawBuildings = (widget.config['buildings'] as List?) ?? const [];
    final buildings = rawBuildings.whereType<Map>().toList();
    final selectedId = (widget.config['selected'] as String?) ?? '';
    final rawRoute = (widget.config['route'] as List?) ?? const [];
    final evac = widget.config['evac'] is Map
        ? Map<String, dynamic>.from(widget.config['evac'] as Map)
        : null;

    return ColoredBox(
      color: bg,
      child: LayoutBuilder(
        builder: (context, constraints) {
          return Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(
                painter: _DesktopCampusMapPainter(
                  buildings: buildings,
                  selectedId: selectedId,
                  route: rawRoute,
                  evac: evac,
                  fg: fg,
                  bg: bg,
                ),
              ),
              // Clickable building node pins mapped to normalized campus bounds
              if (buildings.isNotEmpty)
                ..._buildDesktopMapPins(
                  buildings: buildings,
                  selectedId: selectedId,
                  size: Size(constraints.maxWidth, constraints.maxHeight),
                  bg: bg,
                  fg: fg,
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 14,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: fg.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: fg.withValues(alpha: 0.14)),
                    ),
                    child: Text(
                      '桌面二维平面沙盘模式',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: fg.withValues(alpha: 0.72),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _buildDesktopMapPins({
    required List<Map> buildings,
    required String selectedId,
    required Size size,
    required Color bg,
    required Color fg,
  }) {
    final bounds = _DesktopCampusMapPainter.computeBounds(buildings);
    final widgets = <Widget>[];
    for (final b in buildings) {
      final id = b['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final bx = ((b['x'] as num?) ?? 0).toDouble();
      final bz = ((b['z'] as num?) ?? 0).toDouble();
      final pt = _DesktopCampusMapPainter.project(bx, bz, bounds, size);
      final isSel = id == selectedId;
      widgets.add(
        Positioned(
          left: (pt.dx - 44).clamp(8.0, math.max(8.0, size.width - 96)),
          top: (pt.dy - 16).clamp(8.0, math.max(8.0, size.height - 56)),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => widget.onEvent({'kind': 'select', 'id': id}),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: isSel ? fg : bg.withValues(alpha: 0.86),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isSel ? fg : fg.withValues(alpha: 0.28),
                ),
              ),
              child: Text(
                '${b['name'] ?? id}',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: isSel ? bg : fg,
                ),
              ),
            ),
          ),
        ),
      );
    }
    return widgets;
  }
}

class _DesktopCampusMapPainter extends CustomPainter {
  final List<Map> buildings;
  final String selectedId;
  final List route;
  final Map<String, dynamic>? evac;
  final Color fg;
  final Color bg;

  const _DesktopCampusMapPainter({
    required this.buildings,
    required this.selectedId,
    required this.route,
    required this.evac,
    required this.fg,
    required this.bg,
  });

  static (double, double, double, double) computeBounds(List<Map> buildings) {
    if (buildings.isEmpty) return (-360, 360, -360, 520);
    double minX = double.infinity, maxX = -double.infinity;
    double minZ = double.infinity, maxZ = -double.infinity;
    for (final b in buildings) {
      final x = ((b['x'] as num?) ?? 0).toDouble();
      final z = ((b['z'] as num?) ?? 0).toDouble();
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (z < minZ) minZ = z;
      if (z > maxZ) maxZ = z;
    }
    final padX = math.max(80.0, (maxX - minX) * 0.18);
    final padZ = math.max(80.0, (maxZ - minZ) * 0.18);
    return (minX - padX, maxX + padX, minZ - padZ, maxZ + padZ);
  }

  static Offset project(
    double x,
    double z,
    (double, double, double, double) b,
    Size size,
  ) {
    final (minX, maxX, minZ, maxZ) = b;
    final usableW = math.max(1.0, size.width - 140);
    final usableH = math.max(1.0, size.height - 140);
    final nx = ((x - minX) / math.max(1.0, maxX - minX)).clamp(0.0, 1.0);
    final nz = ((z - minZ) / math.max(1.0, maxZ - minZ)).clamp(0.0, 1.0);
    return Offset(70 + nx * usableW, 60 + nz * usableH);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = fg.withValues(alpha: 0.06)
      ..strokeWidth = 1;
    const step = 48.0;
    for (double x = 0; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }
    for (double y = 0; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final bounds = computeBounds(buildings);
    final nodePaint = Paint()..color = fg.withValues(alpha: 0.22);
    for (final b in buildings) {
      final pt = project(
        ((b['x'] as num?) ?? 0).toDouble(),
        ((b['z'] as num?) ?? 0).toDouble(),
        bounds,
        size,
      );
      canvas.drawCircle(pt, b['id'] == selectedId ? 10 : 6, nodePaint);
    }

    void drawPolyline(List pts, Paint paint) {
      if (pts.length < 2) return;
      final path = Path();
      bool started = false;
      for (final raw in pts) {
        if (raw is! List || raw.length < 2) continue;
        final x = (raw[0] as num).toDouble();
        final z = (raw.length >= 3 ? raw[2] as num : raw[1] as num).toDouble();
        final p = project(x, z, bounds, size);
        if (!started) {
          path.moveTo(p.dx, p.dy);
          started = true;
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      if (started) canvas.drawPath(path, paint);
    }

    if (route.length >= 2) {
      drawPolyline(
        route,
        Paint()
          ..color = fg.withValues(alpha: 0.85)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    if (evac != null && evac!['active'] == true) {
      final inc = evac!['incident'];
      if (inc is List && inc.length >= 2) {
        final c = project(
          (inc[0] as num).toDouble(),
          (inc[1] as num).toDouble(),
          bounds,
          size,
        );
        canvas.drawCircle(
          c,
          36,
          Paint()
            ..color = const Color(0xFFD97706).withValues(alpha: 0.22)
            ..style = PaintingStyle.fill,
        );
        canvas.drawCircle(
          c,
          36,
          Paint()
            ..color = const Color(0xFFD97706)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }
      final routes = evac!['routes'];
      if (routes is List) {
        final ep = Paint()
          ..color = const Color(0xFFD97706)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..strokeCap = StrokeCap.round;
        for (final r in routes) {
          if (r is List) drawPolyline(r, ep);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DesktopCampusMapPainter oldDelegate) =>
      oldDelegate.selectedId != selectedId ||
      oldDelegate.fg != fg ||
      oldDelegate.bg != bg ||
      oldDelegate._contentSignature != _contentSignature;

  String get _contentSignature => jsonEncode([buildings, route, evac]);
}

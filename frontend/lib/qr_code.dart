import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import 'design.dart';

/// Pure-Dart ISO/IEC 18004 QR Code encoder (Versions 1–6, Byte mode, ECC Level L).
/// Supports up to 134 UTF-8 bytes with Reed-Solomon GF(256) error correction and
/// automatic mask penalty optimization — zero third-party packages required.
class QrMatrix {
  final int size;
  final List<bool> modules;
  const QrMatrix(this.size, this.modules);

  bool at(int x, int y) => modules[y * size + x];

  static const _spec = [
    // (version, size, totalData, ecPerBlock, numBlocks, alignCenter)
    (1, 21, 19, 7, 1, 0),
    (2, 25, 34, 10, 1, 18),
    (3, 29, 55, 15, 1, 22),
    (4, 33, 80, 20, 1, 26),
    (5, 37, 108, 26, 1, 30),
    (6, 41, 136, 18, 2, 34),
  ];

  // ISO/IEC 18004 format information bits for ECC Level L (01) and masks 0..7 (already XORed with 0x5412)
  static const _formatBitsL = [
    0x77C4,
    0x72F3,
    0x7DAA,
    0x789D,
    0x662F,
    0x6318,
    0x6C41,
    0x6976,
  ];

  static final Uint8List _gfExp = _initGfExp();
  static final Uint8List _gfLog = _initGfLog();

  static Uint8List _initGfExp() {
    final t = Uint8List(512);
    int v = 1;
    for (int i = 0; i < 255; i++) {
      t[i] = v;
      t[i + 255] = v;
      v <<= 1;
      if ((v & 0x100) != 0) v ^= 0x11D;
    }
    return t;
  }

  static Uint8List _initGfLog() {
    final t = Uint8List(256);
    for (int i = 0; i < 255; i++) {
      t[_gfExp[i]] = i;
    }
    return t;
  }

  static int _gfMul(int a, int b) =>
      (a == 0 || b == 0) ? 0 : _gfExp[_gfLog[a] + _gfLog[b]];

  static Uint8List _rsGenerator(int degree) {
    var poly = Uint8List.fromList([1]);
    for (int i = 0; i < degree; i++) {
      final next = Uint8List(poly.length + 1);
      final root = _gfExp[i];
      for (int j = 0; j < poly.length; j++) {
        next[j] ^= poly[j];
        next[j + 1] ^= _gfMul(poly[j], root);
      }
      poly = next;
    }
    return poly;
  }

  static Uint8List _rsEncode(Uint8List data, int ecLen) {
    final gen = _rsGenerator(ecLen);
    final rem = Uint8List(ecLen);
    for (final b in data) {
      final factor = b ^ rem[0];
      for (int i = 0; i < ecLen - 1; i++) {
        rem[i] = rem[i + 1];
      }
      rem[ecLen - 1] = 0;
      if (factor != 0) {
        for (int i = 0; i < ecLen; i++) {
          rem[i] ^= _gfMul(gen[i + 1], factor);
        }
      }
    }
    return rem;
  }

  static const int maxBytes = 134;

  static bool fits(String text) => utf8.encode(text).length <= maxBytes;

  /// Throws [ArgumentError] instead of silently truncating, since a truncated URL opens the wrong page.
  static QrMatrix encode(String text) {
    final bytes = Uint8List.fromList(utf8.encode(text));
    if (bytes.length > maxBytes) {
      throw ArgumentError('二维码内容超过 $maxBytes 字节上限');
    }

    // Pick smallest version whose data capacity fits 4-bit mode + 8-bit length + bytes + 4-bit terminator
    var chosen = _spec.last;
    for (final sp in _spec) {
      if (bytes.length + 2 <= sp.$3) {
        chosen = sp;
        break;
      }
    }
    final size = chosen.$2;
    final totalData = chosen.$3;
    final ecLen = chosen.$4;
    final blocks = chosen.$5;
    final alignCenter = chosen.$6;

    // 1. Bit stream: Byte mode (0100), 8-bit length, payload, terminator, byte padding, 0xEC/0x11 pad bytes
    final bits = <int>[];
    void pushBits(int val, int count) {
      for (int i = count - 1; i >= 0; i--) {
        bits.add((val >> i) & 1);
      }
    }

    pushBits(0x4, 4);
    pushBits(bytes.length, 8);
    for (final b in bytes) {
      pushBits(b, 8);
    }
    final maxBits = totalData * 8;
    for (int i = 0; i < 4 && bits.length < maxBits; i++) {
      bits.add(0);
    }
    while (bits.length % 8 != 0) {
      bits.add(0);
    }
    final dataBytes = Uint8List(totalData);
    int bytePos = 0;
    for (int i = 0; i < bits.length; i += 8) {
      int v = 0;
      for (int k = 0; k < 8; k++) {
        v = (v << 1) | bits[i + k];
      }
      dataBytes[bytePos++] = v;
    }
    const pads = [0xEC, 0x11];
    int padIdx = 0;
    while (bytePos < totalData) {
      dataBytes[bytePos++] = pads[padIdx++ & 1];
    }

    // 2. Reed-Solomon ECC & block interleaving
    final blockSize = totalData ~/ blocks;
    final dataBlocks = <Uint8List>[];
    final ecBlocks = <Uint8List>[];
    for (int b = 0; b < blocks; b++) {
      final slice = dataBytes.sublist(b * blockSize, (b + 1) * blockSize);
      dataBlocks.add(slice);
      ecBlocks.add(_rsEncode(slice, ecLen));
    }
    final codewords = <int>[];
    for (int i = 0; i < blockSize; i++) {
      for (int b = 0; b < blocks; b++) {
        codewords.add(dataBlocks[b][i]);
      }
    }
    for (int i = 0; i < ecLen; i++) {
      for (int b = 0; b < blocks; b++) {
        codewords.add(ecBlocks[b][i]);
      }
    }

    // 3. Function patterns
    final base = List<bool>.filled(size * size, false);
    final reserved = List<bool>.filled(size * size, false);

    void setFunc(int x, int y, bool dark) {
      if (x < 0 || y < 0 || x >= size || y >= size) return;
      base[y * size + x] = dark;
      reserved[y * size + x] = true;
    }

    void drawFinder(int ox, int oy) {
      for (int dy = -1; dy <= 7; dy++) {
        for (int dx = -1; dx <= 7; dx++) {
          final x = ox + dx, y = oy + dy;
          if (x < 0 || y < 0 || x >= size || y >= size) continue;
          final inside = dx >= 0 && dx <= 6 && dy >= 0 && dy <= 6;
          final dark =
              inside &&
              (dx == 0 ||
                  dx == 6 ||
                  dy == 0 ||
                  dy == 6 ||
                  (dx >= 2 && dx <= 4 && dy >= 2 && dy <= 4));
          setFunc(x, y, dark);
        }
      }
    }

    drawFinder(0, 0);
    drawFinder(size - 7, 0);
    drawFinder(0, size - 7);

    // Timing patterns
    for (int i = 8; i < size - 8; i++) {
      setFunc(i, 6, i % 2 == 0);
      setFunc(6, i, i % 2 == 0);
    }

    // Alignment pattern (Versions 2..6 have a single center at (alignCenter, alignCenter))
    if (alignCenter > 0) {
      for (int dy = -2; dy <= 2; dy++) {
        for (int dx = -2; dx <= 2; dx++) {
          final dist = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
          setFunc(alignCenter + dx, alignCenter + dy, dist != 1);
        }
      }
    }

    // Dark module & reserve format info strips
    setFunc(8, size - 8, true);
    for (int i = 0; i <= 8; i++) {
      if (i != 6) {
        reserved[8 * size + i] = true;
        reserved[i * size + 8] = true;
      }
    }
    for (int i = size - 8; i < size; i++) {
      reserved[8 * size + i] = true;
      reserved[i * size + 8] = true;
    }

    // 4. Zig-zag data placement
    final bitList = <bool>[];
    for (final cw in codewords) {
      for (int b = 7; b >= 0; b--) {
        bitList.add(((cw >> b) & 1) == 1);
      }
    }
    int bitCursor = 0;
    bool upward = true;
    for (int right = size - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5;
      for (int step = 0; step < size; step++) {
        final y = upward ? (size - 1 - step) : step;
        for (int dx = 0; dx < 2; dx++) {
          final x = right - dx;
          if (!reserved[y * size + x]) {
            base[y * size + x] =
                bitCursor < bitList.length ? bitList[bitCursor++] : false;
          }
        }
      }
      upward = !upward;
    }

    // 5. Evaluate all 8 standard masks and pick the lowest penalty
    List<bool>? bestGrid;
    int bestPenalty = 1 << 30;
    for (int mask = 0; mask < 8; mask++) {
      final g = List<bool>.from(base);
      for (int y = 0; y < size; y++) {
        for (int x = 0; x < size; x++) {
          if (reserved[y * size + x]) continue;
          final inv = switch (mask) {
            0 => (x + y) % 2 == 0,
            1 => y % 2 == 0,
            2 => x % 3 == 0,
            3 => (x + y) % 3 == 0,
            4 => ((y ~/ 2) + (x ~/ 3)) % 2 == 0,
            5 => ((x * y) % 2) + ((x * y) % 3) == 0,
            6 => (((x * y) % 2) + ((x * y) % 3)) % 2 == 0,
            _ => (((x + y) % 2) + ((x * y) % 3)) % 2 == 0,
          };
          if (inv) g[y * size + x] = !g[y * size + x];
        }
      }
      _writeFormatBits(g, size, _formatBitsL[mask]);
      final pen = _penalty(g, size);
      if (pen < bestPenalty) {
        bestPenalty = pen;
        bestGrid = g;
      }
    }
    return QrMatrix(size, bestGrid!);
  }

  static void _writeFormatBits(List<bool> g, int size, int fmt) {
    bool bit(int i) => ((fmt >> i) & 1) == 1;
    // Top-left around finder
    for (int i = 0; i <= 5; i++) {
      g[i * size + 8] = bit(i);
    }
    g[7 * size + 8] = bit(6);
    g[8 * size + 8] = bit(7);
    g[8 * size + 7] = bit(8);
    for (int i = 9; i < 15; i++) {
      g[8 * size + (14 - i)] = bit(i);
    }
    // Bottom-left & top-right copies
    for (int i = 0; i < 8; i++) {
      g[8 * size + (size - 1 - i)] = bit(i);
    }
    for (int i = 8; i < 15; i++) {
      g[(size - 15 + i) * size + 8] = bit(i);
    }
  }

  static int _penalty(List<bool> g, int size) {
    int score = 0;
    // Rule 1: 5+ same-color runs in rows & cols
    for (int y = 0; y < size; y++) {
      int run = 1;
      for (int x = 1; x < size; x++) {
        if (g[y * size + x] == g[y * size + x - 1]) {
          run++;
          if (run == 5) score += 3;
          else if (run > 5) score += 1;
        } else {
          run = 1;
        }
      }
    }
    for (int x = 0; x < size; x++) {
      int run = 1;
      for (int y = 1; y < size; y++) {
        if (g[y * size + x] == g[(y - 1) * size + x]) {
          run++;
          if (run == 5) score += 3;
          else if (run > 5) score += 1;
        } else {
          run = 1;
        }
      }
    }
    // Rule 2: 2x2 same-color blocks
    for (int y = 0; y < size - 1; y++) {
      for (int x = 0; x < size - 1; x++) {
        final v = g[y * size + x];
        if (v == g[y * size + x + 1] &&
            v == g[(y + 1) * size + x] &&
            v == g[(y + 1) * size + x + 1]) {
          score += 3;
        }
      }
    }
    // Rule 4: Dark/light balance
    int dark = 0;
    for (final v in g) {
      if (v) dark++;
    }
    final pct = (dark * 100) ~/ (size * size);
    score += ((pct - 50).abs() ~/ 5) * 10;
    return score;
  }
}

class QrCodeView extends StatelessWidget {
  final String data;
  final double dimension;
  const QrCodeView({super.key, required this.data, this.dimension = 216});

  @override
  Widget build(BuildContext context) {
    final matrix = QrMatrix.encode(data);
    return Container(
      width: dimension,
      height: dimension,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0x22000000), width: 1),
      ),
      child: CustomPaint(
        painter: _QrPainter(matrix, data),
        size: Size.square(dimension - 28),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  final QrMatrix matrix;
  final String data;
  const _QrPainter(this.matrix, this.data);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFF141416);
    final cell = size.width / matrix.size;
    for (int y = 0; y < matrix.size; y++) {
      for (int x = 0; x < matrix.size; x++) {
        if (matrix.at(x, y)) {
          canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cell, cell + 0.35, cell + 0.35),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) =>
      oldDelegate.data != data;
}

Future<void> showShareQrModal({
  required BuildContext context,
  required bool darkMode,
  required String title,
  required String subtitle,
  required String url,
  required ValueChanged<String> onNotice,
}) async {
  if (url.isEmpty) {
    onNotice('当前连接的是本机地址，别人打不开这个链接');
    return;
  }
  final qrFits = QrMatrix.fits(url);
  final p = CampusPalette(darkMode);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭分享弹窗',
    barrierColor: Colors.black.withValues(alpha: darkMode ? 0.48 : 0.24),
    transitionDuration: const Duration(milliseconds: 260),
    pageBuilder: (ctx, _, __) => Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: PointerInterceptor(
            intercepting: interceptScenePointers,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => Navigator.of(ctx).maybePop(),
              child: const SizedBox.expand(),
            ),
          ),
        ),
        Center(
          child: PointerInterceptor(
            intercepting: interceptScenePointers,
            child: GlassDialog(
              maxWidth: 400,
              title: title,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 13.5, color: p.muted),
                  ),
                  const SizedBox(height: 16),
                  if (qrFits)
                    Center(child: QrCodeView(data: url, dimension: 220))
                  else
                    Text(
                      '链接长度超过二维码容量（${QrMatrix.maxBytes} 字节），无法生成二维码，请直接复制下方链接分享。',
                      style: TextStyle(fontSize: 13, color: p.warnColor),
                    ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: p.inputFill,
                      borderRadius: BorderRadius.circular(HigTokens.rControl),
                      border: Border.all(color: p.glassBorder),
                    ),
                    child: SelectableText(
                      url,
                      style: TextStyle(
                        fontSize: HigTokens.footnote,
                        color: p.muted,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                GlassButton(
                  text: '关闭',
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
                GlassButton(
                  primary: true,
                  icon: Icons.link_rounded,
                  text: '复制直达链接',
                  onPressed: () async {
                    try {
                      await Clipboard.setData(ClipboardData(text: url));
                      onNotice('链接已复制');
                    } catch (_) {
                      onNotice('复制失败，请长按链接手动复制');
                      return;
                    }
                    if (ctx.mounted) Navigator.of(ctx).pop();
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    ),
    transitionBuilder: (_, anim, __, child) {
      final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}

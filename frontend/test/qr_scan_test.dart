import 'dart:typed_data';

import 'package:campus_atlas/qr_code.dart';
import 'package:campus_atlas/qr_scan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Uint8List _render(String text, {bool inverted = false}) {
  final m = QrMatrix.encode(text);
  const cell = 8, quiet = 4;
  final side = (m.size + quiet * 2) * cell;
  final light = inverted ? img.ColorRgb8(0, 0, 0) : img.ColorRgb8(255, 255, 255);
  final dark = inverted ? img.ColorRgb8(255, 255, 255) : img.ColorRgb8(0, 0, 0);
  final image = img.Image(width: side, height: side);
  img.fill(image, color: light);
  for (var y = 0; y < m.size; y++) {
    for (var x = 0; x < m.size; x++) {
      if (!m.at(x, y)) continue;
      img.fillRect(
        image,
        x1: (x + quiet) * cell,
        y1: (y + quiet) * cell,
        x2: (x + quiet + 1) * cell - 1,
        y2: (y + quiet + 1) * cell - 1,
        color: dark,
      );
    }
  }
  return img.encodePng(image);
}

void main() {
  const url = 'https://campus.bang-dream.icu/?share=room&id=A-101';

  test('从图片识别分享二维码', () async {
    expect(await decodeQrImage(_render(url)), url);
  });

  test('反色二维码也能识别', () async {
    expect(await decodeQrImage(_render(url, inverted: true)), url);
  });

  test('没有二维码或不是图片时返回空', () async {
    final blank = img.encodePng(img.Image(width: 64, height: 64));
    expect(await decodeQrImage(blank), isNull);
    expect(await decodeQrImage(Uint8List.fromList([1, 2, 3])), isNull);
  });
}

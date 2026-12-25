import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:campus_atlas/photo_compress.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

img.Image _decode(String dataUrl) =>
    img.decodeJpg(base64Decode(dataUrl.substring(dataUrl.indexOf(',') + 1)))!;

void main() {
  test('大图压到上限以内并缩到长边 800', () {
    final rnd = math.Random(7);
    final src = img.Image(width: 3000, height: 2000);
    for (final p in src) {
      p.setRgb(rnd.nextInt(256), rnd.nextInt(256), rnd.nextInt(256));
    }
    final out = compressPhotoDataUrl(Uint8List.fromList(img.encodePng(src)));
    expect(out, isNotNull);
    expect(out!.startsWith('data:image/jpeg;base64,'), isTrue);
    expect(out.length, lessThanOrEqualTo(maxPhotoDataUrlLength));
    expect(math.max(_decode(out).width, _decode(out).height), lessThanOrEqualTo(800));
  });

  test('小图不放大，透明 PNG 铺白底', () {
    final src = img.Image(width: 40, height: 30, numChannels: 4)
      ..clear(img.ColorRgba8(0, 0, 0, 0));
    final out = compressPhotoDataUrl(Uint8List.fromList(img.encodePng(src)));
    final decoded = _decode(out!);
    expect(decoded.width, 40);
    expect(decoded.getPixel(5, 5).r, greaterThan(240));
  });

  test('无法解码返回 null', () {
    expect(compressPhotoDataUrl(Uint8List.fromList([1, 2, 3, 4])), isNull);
  });
}

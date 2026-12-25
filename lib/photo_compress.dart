import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// 后端报修照片上限 320000 字符，留一点余量。
const int maxPhotoDataUrlLength = 300000;

/// 系统拒绝了相机或相册权限。
class PhotoAccessDeniedException implements Exception {
  const PhotoAccessDeniedException();
}

/// 把任意 JPG / PNG / WebP 等图片压成不超过 [maxPhotoDataUrlLength] 的 JPEG data URL，
/// 规则与网页端一致：长边从 800 开始逐步缩小到 280，每档先试质量 72 再试 50；仍超限或无法解码返回 null。
String? compressPhotoDataUrl(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
    return null;
  }
  final src = img.bakeOrientation(decoded);
  for (
    var maxDim = 800;
    maxDim >= 280;
    maxDim = (maxDim * 0.7).round()
  ) {
    final scale = math.min(1.0, maxDim / math.max(src.width, src.height));
    final w = math.max(1, (src.width * scale).round());
    final h = math.max(1, (src.height * scale).round());
    final resized = scale < 1
        ? img.copyResize(src, width: w, height: h, interpolation: img.Interpolation.average)
        : src;
    // JPEG 没有透明通道，先铺白底，免得透明 PNG 变成黑底
    final canvas = img.Image(width: resized.width, height: resized.height, numChannels: 3)
      ..clear(img.ColorRgb8(255, 255, 255));
    img.compositeImage(canvas, resized);
    for (final q in const [72, 50]) {
      final out = 'data:image/jpeg;base64,${base64Encode(img.encodeJpg(canvas, quality: q))}';
      if (out.length <= maxPhotoDataUrlLength) return out;
    }
  }
  return null;
}

import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:image/image.dart' as img;

/// 后台解码第一帧，按显示方向返回 8 位 RGB 或 RGBA，不经过显卡。
img.Image? decodeCpuImage(Uint8List bytes) {
  var source = img.decodeImage(bytes, frame: 0);
  if (source == null) return null;
  if ((source.exif.imageIfd.orientation ?? 1) != 1) source = img.bakeOrientation(source);
  if (source.hasPalette || source.format != img.Format.uint8 || source.numChannels < 3) {
    source = source.convert(format: img.Format.uint8, numChannels: 4);
  }
  return source;
}

/// 从原图按浮点坐标取样，避免聚焦区域换算到原图时取整导致偏移。
/// 缩小时按覆盖面积平均，放大时取一个像素宽的窗口，等价于双线性插值。
/// 只在插值时按透明度加权，同尺寸直接保留原始 RGBA（包括隐藏色）。
Uint8List sampleRgba(img.Image image, int width, int height, {Rect? source}) {
  final full = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
  final rect = source?.intersect(full) ?? full;
  if (rect.isEmpty || width <= 0 || height <= 0) throw ArgumentError('Invalid image size');
  if (rect == full && width == image.width && height == image.height) {
    return image.getBytes(order: img.ChannelOrder.rgba);
  }
  final bytes = image.toUint8List();
  final channels = image.numChannels;
  assert(channels == 3 || channels == 4);
  final out = Uint8List(width * height * 4);
  final dx = rect.width / width, dy = rect.height / height;
  final sw = min(rect.width, max(1.0, dx)), sh = min(rect.height, max(1.0, dy));
  var i = 0;
  for (var y = 0; y < height; y++) {
    final top = rect.top + ((y + 0.5) * dy - sh / 2).clamp(0.0, rect.height - sh);
    final bottom = min(top + sh, image.height.toDouble());
    for (var x = 0; x < width; x++, i += 4) {
      final left = rect.left + ((x + 0.5) * dx - sw / 2).clamp(0.0, rect.width - sw);
      final right = min(left + sw, image.width.toDouble());
      var r = 0.0, g = 0.0, b = 0.0, a = 0.0;
      for (var sy = top.floor(); sy < bottom; sy++) {
        final wy = min(sy + 1.0, bottom) - max(sy, top);
        for (var sx = left.floor(); sx < right; sx++) {
          final p = (sy * image.width + sx) * channels;
          final wx = min(sx + 1.0, right) - max(sx, left);
          final weight = wx * wy * (channels == 4 ? bytes[p + 3] : 255);
          r += bytes[p] * weight;
          g += bytes[p + 1] * weight;
          b += bytes[p + 2] * weight;
          a += weight;
        }
      }
      if (a == 0) continue;
      out[i] = (r / a).round();
      out[i + 1] = (g / a).round();
      out[i + 2] = (b / a).round();
      out[i + 3] = (a / (sw * sh)).round().clamp(0, 255);
    }
  }
  return out;
}

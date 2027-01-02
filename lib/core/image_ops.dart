// 图生图和局部重绘要用的图片处理：读尺寸、缩放成 PNG、画蒙版。
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../l10n/language.dart';
import 'cpu_image.dart';
import 'inpaint.dart' show encodePng;
import 'pixel_snap.dart';

/// 读图片的像素尺寸，不完整解码。读不出来会抛异常。
Future<(int, int)> readImageSize(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final size = (descriptor.width, descriptor.height);
    descriptor.dispose();
    return size;
  } finally {
    buffer.dispose();
  }
}

bool _isPng(Uint8List b) =>
    b.length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47;

/// 把图缩放成 [width] × [height] 的 PNG，比例不同时会拉伸。
/// 本来就是这个尺寸的 PNG 时原样返回，不重新编码。
Future<Uint8List> fitToPng(Uint8List bytes, int width, int height) async {
  final (w, h) = await readImageSize(bytes);
  if (w == width && h == height && _isPng(bytes)) return bytes;

  final codec = await ui.instantiateImageCodec(bytes);
  final source = (await codec.getNextFrame()).image;
  codec.dispose();
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
    source,
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.high,
  );
  source.dispose();
  return _encodePng(recorder.endRecording(), width, height);
}

Future<Uint8List> _encodePng(ui.Picture picture, int width, int height) async {
  final image = await picture.toImage(width, height);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

Future<ui.Image> _decode(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

/// 任意格式的图转成 PNG（已经是 PNG 就原样返回）。
Future<Uint8List> toPng(Uint8List bytes) async {
  if (_isPng(bytes)) return bytes;
  final image = await _decode(bytes);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

/// 精准参考图按官网的方式缩放：V4.5 等比缩进 [width] × [height] 留黑边，V5 等比放大后居中裁切。
Future<Uint8List> fitReference(
  Uint8List bytes,
  int width,
  int height, {
  required bool cover,
}) async {
  final (w, h) = await readImageSize(bytes);
  if (cover && w == width && h == height && _isPng(bytes)) return bytes;
  final source = await _decode(bytes);
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final paint = ui.Paint()..filterQuality = ui.FilterQuality.high;
  final double scale;
  if (cover) {
    scale = (width / w) > (height / h) ? width / w : height / h;
  } else {
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()..color = const ui.Color(0xFF000000),
    );
    scale = (width / w) < (height / h) ? width / w : height / h;
  }
  final dw = w * scale, dh = h * scale;
  canvas.drawImageRect(
    source,
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Rect.fromLTWH((width - dw) / 2, (height - dh) / 2, dw, dh),
    paint,
  );
  source.dispose();
  return _encodePng(recorder.endRecording(), width, height);
}

/// 从图里裁出 [crop]（原图像素），缩放成 [width] × [height] 的 PNG。聚焦重绘用。
Future<Uint8List> cropToPng(Uint8List bytes, ui.Rect crop, int width, int height) async {
  final source = await _decode(bytes);
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
    source,
    crop,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.high,
  );
  source.dispose();
  return _encodePng(recorder.endRecording(), width, height);
}

/// 贴回用的画布和请求区域。请求图和蒙版合成使用同一次采样的结果。
Future<({Uint8List canvas, Uint8List input, Uint8List png})> prepareInpaintImage(
  Uint8List bytes,
  int width,
  int height, {
  ({ui.Rect source, int width, int height})? focus,
}) async {
  if (Platform.isWindows) {
    final input = await _windowsPixels(
      bytes,
      focus?.width ?? width,
      focus?.height ?? height,
      source: focus?.source,
      withPng: true,
    );
    final canvas = focus == null ? input.rgba : await decodeRgba(bytes, width, height);
    // 原尺寸 PNG 直接发原文件，避免把它从后台再传回来。
    return (canvas: canvas, input: input.rgba, png: input.png ?? bytes);
  }
  final canvas = await decodeRgba(bytes, width, height);
  if (focus == null) {
    return (canvas: canvas, input: canvas, png: await fitToPng(bytes, width, height));
  }
  return (
    canvas: canvas,
    input: await decodeRgba(bytes, focus.width, focus.height, source: focus.source),
    png: await cropToPng(bytes, focus.source, focus.width, focus.height),
  );
}

/// 同尺寸原图保留非预乘颜色，避免蒙版外的半透明像素被改写。
/// 裁剪、缩放交给 Skia。回读失败或全透明时用原始数据复核，允许合法的透明扩图。
Future<({Uint8List rgba, Uint8List? png})> _windowsPixels(
  Uint8List bytes,
  int width,
  int height, {
  ui.Rect? source,
  bool withPng = false,
}) async {
  if (!ui.ImageFilter.isShaderFilterSupported) {
    ui.Image? scaled;
    try {
      if (source != null || await readImageSize(bytes) != (width, height)) {
        scaled = await _drawRegion(bytes, width, height, source);
        final rgba = await _straightPixels(scaled);
        if (scaled.width == width && scaled.height == height && _hasVisiblePixel(rgba)) {
          final png = withPng ? await scaled.toByteData(format: ui.ImageByteFormat.png) : null;
          if (!withPng || png != null) return (rgba: rgba, png: png?.buffer.asUint8List());
        }
      }
    } on Exception {
      // 显卡资源不足或读回失败时仍能用原图完成处理。
    } finally {
      scaled?.dispose();
    }
  }
  return Isolate.run(() {
    final image = decodeCpuImage(bytes);
    if (image == null) throw FormatException(tr.imageUnreadable);
    final rgba = sampleRgba(image, width, height, source: source);
    final reuse = source == null && image.width == width && image.height == height && _isPng(bytes);
    return (rgba: rgba, png: withPng && !reuse ? encodePng(rgba, width, height) : null);
  });
}

bool _hasVisiblePixel(Uint8List rgba) {
  for (var i = 3; i < rgba.length; i += 4) {
    if (rgba[i] != 0) return true;
  }
  return false;
}

Future<Uint8List> _straightPixels(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  if (data == null) throw FormatException(tr.imageUnreadable);
  return data.buffer.asUint8List();
}

/// 用独立的图像做离屏绘制，不从界面正在显示的纹理上读回。
Future<ui.Image> _drawRegion(Uint8List bytes, int width, int height, ui.Rect? source) async {
  final image = await _decode(bytes);
  final full = ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
  if ((source == null || source == full) && image.width == width && image.height == height) {
    return image;
  }
  try {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      image,
      source ?? full,
      ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()
        ..filterQuality = ui.FilterQuality.high
        ..blendMode = ui.BlendMode.src,
    );
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  } finally {
    image.dispose();
  }
}

/// 解码成 [width] × [height] 的 RGBA（非预乘）。给了 [source] 时只取原图的这一块；尺寸不同时缩放。
Future<Uint8List> decodeRgba(Uint8List bytes, int width, int height, {ui.Rect? source}) async {
  if (Platform.isWindows) {
    return (await _windowsPixels(bytes, width, height, source: source)).rgba;
  }
  final image = await _drawRegion(bytes, width, height, source);
  try {
    return await _straightPixels(image);
  } finally {
    image.dispose();
  }
}

/// 缩小成最长边 [maxSide] 的 PNG，做缩略图用。
Future<Uint8List> thumbnailPng(Uint8List bytes, {int maxSide = 256}) async {
  final (w, h) = await readImageSize(bytes);
  final scale = maxSide / (w > h ? w : h);
  if (scale >= 1) return toPng(bytes);
  return fitToPng(
    bytes,
    (w * scale).round().clamp(1, maxSide),
    (h * scale).round().clamp(1, maxSide),
  );
}

/// 解码、修整和编码在同一个后台 isolate 完成，避免 Windows 上纹理回读得到全零像素。
Future<Uint8List> pixelSnapPng(
  Uint8List bytes,
  PixelSnapOptions options, {
  required bool upscale,
}) => Isolate.run(() {
  final image = decodeCpuImage(bytes);
  if (image == null) throw FormatException(tr.imageUnreadable);
  final w = image.width, h = image.height;
  final result = pixelSnap(sampleRgba(image, w, h), w, h, options);
  return encodePixelArt(result, upscale ? pixelSnapUpscaleFactor(w, h, result) : 1);
});

/// 每格复制成 [factor] × [factor] 个像素。PNG 直接用未预乘的颜色，保留半透明边缘。
Uint8List encodePixelArt(PixelSnapResult r, int factor) {
  if (r.alpha?.every((a) => a == 0) ?? false) throw PixelSnapException.transparent;
  final w = r.width * factor, h = r.height * factor;
  final rgba = Uint8List(w * h * 4);
  var offset = 0;
  for (var y = 0; y < h; y++) {
    final row = y ~/ factor * r.width;
    for (var x = 0; x < w; x++) {
      final i = row + x ~/ factor;
      rgba[offset++] = r.rgb[i * 3];
      rgba[offset++] = r.rgb[i * 3 + 1];
      rgba[offset++] = r.rgb[i * 3 + 2];
      rgba[offset++] = r.alpha?[i] ?? 255;
    }
  }
  return encodePng(rgba, w, h);
}

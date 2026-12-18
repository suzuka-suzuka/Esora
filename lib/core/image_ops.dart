// 图生图和局部重绘要用的图片处理：读尺寸、缩放成 PNG、画蒙版。
import 'dart:async';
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

/// Windows 上 Impeller 的纹理回读可能卡住，或成功返回全零像素。
/// 一次解码得到贴回用的画布和请求区域，发图时也直接使用这份像素。
Future<({Uint8List canvas, Uint8List input, Uint8List png})> prepareInpaintImage(
  Uint8List bytes,
  int width,
  int height, {
  ({ui.Rect source, int width, int height})? focus,
}) async {
  if (Platform.isWindows) {
    return Isolate.run(() {
      final image = decodeCpuImage(bytes);
      if (image == null) throw FormatException(tr.imageUnreadable);
      final canvas = sampleRgba(image, width, height);
      if (focus == null) {
        final reuse = _isPng(bytes) && image.width == width && image.height == height;
        return (
          canvas: canvas,
          input: canvas,
          png: reuse ? bytes : encodePng(canvas, width, height),
        );
      }
      final input = sampleRgba(image, focus.width, focus.height, source: focus.source);
      return (canvas: canvas, input: input, png: encodePng(input, focus.width, focus.height));
    });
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

/// 解码成 [width] × [height] 的 RGBA（非预乘）。给了 [source] 时只取原图的这一块；尺寸不同时缩放。
Future<Uint8List> decodeRgba(Uint8List bytes, int width, int height, {ui.Rect? source}) async {
  if (Platform.isWindows) {
    return Isolate.run(() {
      final image = decodeCpuImage(bytes);
      if (image == null) throw FormatException(tr.imageUnreadable);
      return sampleRgba(image, width, height, source: source);
    });
  }
  final image = await _decode(bytes);
  try {
    final src = source ?? ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
    if (src == ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()) &&
        image.width == width &&
        image.height == height) {
      return (await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!.buffer
          .asUint8List();
    }
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      image,
      src,
      ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()
        ..filterQuality = ui.FilterQuality.high
        ..blendMode = ui.BlendMode.src,
    );
    final scaled = await recorder.endRecording().toImage(width, height);
    try {
      return (await scaled.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!.buffer
          .asUint8List();
    } finally {
      scaled.dispose();
    }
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

/// 解码成未预乘的 RGBA（像素修整要用原始颜色）。返回像素、宽、高。
Future<(Uint8List, int, int)> decodeStraightRgba(Uint8List bytes) async {
  final image = await _decode(bytes);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    return (data!.buffer.asUint8List(), image.width, image.height);
  } finally {
    image.dispose();
  }
}

/// 把像素修整的结果（每格一个像素）编码成 PNG，按 [factor] 倍用最近邻放大。
Future<Uint8List> encodePixelArt(PixelSnapResult r, int factor) async {
  final n = r.width * r.height;
  final rgba = Uint8List(n * 4);
  for (var i = 0; i < n; i++) {
    final a = r.alpha?[i] ?? 255;
    // decodeImageFromPixels 要预乘过的数据。
    rgba[i * 4] = r.rgb[i * 3] * a ~/ 255;
    rgba[i * 4 + 1] = r.rgb[i * 3 + 1] * a ~/ 255;
    rgba[i * 4 + 2] = r.rgb[i * 3 + 2] * a ~/ 255;
    rgba[i * 4 + 3] = a;
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(rgba, r.width, r.height, ui.PixelFormat.rgba8888, completer.complete);
  final small = await completer.future;
  final w = r.width * factor, h = r.height * factor;
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
    small,
    ui.Rect.fromLTWH(0, 0, r.width.toDouble(), r.height.toDouble()),
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.none,
  );
  small.dispose();
  return _encodePng(recorder.endRecording(), w, h);
}

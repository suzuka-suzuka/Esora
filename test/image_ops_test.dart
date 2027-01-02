import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart' show getCrc32;

import 'package:esora/core/cpu_image.dart';
import 'package:esora/core/image_ops.dart';
import 'package:esora/core/inpaint.dart';
import 'package:esora/core/mask_grid.dart';
import 'package:esora/core/pixel_snap.dart';
import 'package:esora/core/png_metadata.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// 纯色 PNG，测试用。要在 tester.runAsync 里调用。
Future<Uint8List> solidPng(
  int width,
  int height, [
  ui.Color color = const ui.Color(0xFFCC3344),
]) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = color,
  );
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

/// 一个 CRC 正确的 tEXt 块（含长度和 CRC）。
Uint8List textChunk(String key, String value) {
  final data = [...latin1.encode(key), 0, ...utf8.encode(value)];
  final typed = [...ascii.encode('tEXt'), ...data];
  return (BytesBuilder()
        ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
        ..add(typed)
        ..add((ByteData(4)..setUint32(0, getCrc32(typed))).buffer.asUint8List()))
      .takeBytes();
}

/// 读 PNG 里 (x, y) 处的红色通道。
Future<int> redAt(Uint8List png, int x, int y) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final rgba = (await image.toByteData())!;
  final value = rgba.getUint8((y * image.width + x) * 4);
  image.dispose();
  return value;
}

void main() {
  test('像素修整保存原始颜色和透明度，整数放大只复制像素，拒绝全透明结果', () {
    final result = PixelSnapResult(
      rgb: Uint8List.fromList([213, 67, 19, 0, 0, 0, 51, 60, 192, 255, 254, 3]),
      alpha: Uint8List.fromList([128, 0, 255, 1]),
      width: 2,
      height: 2,
      pitchX: 3,
      pitchY: 3,
      paletteSize: null,
    );
    for (final factor in [1, 3]) {
      final image = decodeCpuImage(encodePixelArt(result, factor))!;
      expect((image.width, image.height), (2 * factor, 2 * factor));
      for (final pixel in image) {
        final i = pixel.y ~/ factor * 2 + pixel.x ~/ factor;
        expect([pixel.r, pixel.g, pixel.b], result.rgb.sublist(i * 3, i * 3 + 3));
        expect(pixel.a, result.alpha![i]);
      }
    }
    result.alpha!.fillRange(0, 4, 0);
    expect(() => encodePixelArt(result, 1), throwsA(PixelSnapException.transparent));
  });

  test('CPU 读取保留原始半透明像素，缩放时不混入完全透明的隐藏色', () {
    final rgba = Uint8List.fromList([200, 0, 0, 128, 0, 255, 0, 0]);
    final src = decodeCpuImage(encodePng(rgba, 2, 1))!;
    expect(sampleRgba(src, 2, 1), rgba);
    expect(sampleRgba(src, 1, 1), [200, 0, 0, 64]);
    expect(sampleRgba(src, 3, 1).sublist(4, 8), [200, 0, 0, 64]);
  });

  test('CPU 聚焦裁剪按小数坐标取样，放大不掺入框外颜色，RGB 补足不透明度', () {
    final src = img.Image(width: 4, height: 1)
      ..setPixelRgb(0, 0, 0, 255, 0)
      ..setPixelRgb(1, 0, 255, 0, 0)
      ..setPixelRgb(2, 0, 0, 0, 255)
      ..setPixelRgb(3, 0, 0, 255, 0);
    final crop = sampleRgba(src, 3, 1, source: const ui.Rect.fromLTWH(1, 0, 2, 1));
    expect(crop, [255, 0, 0, 255, 128, 0, 128, 255, 0, 0, 255, 255]);
    expect(sampleRgba(src, 1, 1, source: const ui.Rect.fromLTWH(1.25, 0, 1, 1)), [191, 0, 64, 255]);
  });

  testWidgets('Windows 重绘同尺寸保留半透明和隐藏色，聚焦框允许全透明', (tester) async {
    await tester.runAsync(() async {
      final pixels = Uint8List.fromList([21, 139, 88, 2, 83, 211, 10, 0, 0, 0, 0, 0]);
      final bytes = encodePng(pixels, 3, 1);
      final full = await prepareInpaintImage(bytes, 3, 1);
      expect(full.png, same(bytes));
      expect(full.canvas, pixels);
      expect(full.input, same(full.canvas));
      final focus = await prepareInpaintImage(
        bytes,
        3,
        1,
        focus: (source: const ui.Rect.fromLTWH(2, 0, 1, 1), width: 4, height: 4),
      );
      expect(focus.canvas, pixels);
      expect(focus.input, Uint8List(4 * 4 * 4));
      expect(sampleRgba(decodeCpuImage(focus.png)!, 4, 4), focus.input);
    });
  }, skip: !Platform.isWindows);

  testWidgets('重绘缩放和聚焦裁剪时请求 PNG 与合成区域一致', (tester) async {
    await tester.runAsync(() async {
      final original = img.Image(width: 64, height: 32)..clear(img.ColorRgb8(255, 0, 0));
      for (final p in original) {
        if (p.x >= 32) p.setRgb(0, 0, 255);
      }
      final bytes = img.encodePng(original);
      final full = await prepareInpaintImage(bytes, 32, 16);
      expect(full.canvas, sampleRgba(decodeCpuImage(full.png)!, 32, 16));
      expect(full.canvas.sublist(0, 4), [255, 0, 0, 255]);
      expect(full.canvas.sublist(full.canvas.length - 4), [0, 0, 255, 255]);
      final focus = await prepareInpaintImage(
        bytes,
        32,
        16,
        focus: (source: const ui.Rect.fromLTWH(36.25, 4.5, 18, 20), width: 36, height: 40),
      );
      expect(focus.canvas, full.canvas);
      expect(focus.input.sublist(0, 4), [0, 0, 255, 255]);
      expect(focus.input, sampleRgba(decodeCpuImage(focus.png)!, 36, 40));
    });
  });

  testWidgets('读尺寸；尺寸对的 PNG 原样返回，不对的缩放', (tester) async {
    await tester.runAsync(() async {
      final png = await solidPng(40, 60);
      expect(await readImageSize(png), (40, 60));
      expect(identical(await fitToPng(png, 40, 60), png), true);
      final resized = await fitToPng(png, 64, 128);
      expect(await readImageSize(resized), (64, 128));
      expect(await redAt(resized, 32, 64), 0xCC);
    });
  });

  testWidgets('不是图片时读尺寸报错', (tester) async {
    await tester.runAsync(() async {
      await expectLater(readImageSize(Uint8List.fromList([1, 2, 3])), throwsA(anything));
    });
  });

  testWidgets('精准参考：V4.5 留黑边，V5 裁满', (tester) async {
    await tester.runAsync(() async {
      final wide = await solidPng(200, 100);
      final letterbox = await fitReference(wide, 100, 100, cover: false);
      expect(await readImageSize(letterbox), (100, 100));
      expect(await redAt(letterbox, 50, 5), 0);
      expect(await redAt(letterbox, 50, 50), 0xCC);
      final cover = await fitReference(wide, 100, 100, cover: true);
      expect(await redAt(cover, 50, 5), 0xCC);
    });
  });

  testWidgets('聚焦重绘：从原图裁一块', (tester) async {
    await tester.runAsync(() async {
      final original = await solidPng(200, 200, const ui.Color(0xFF000000));
      const crop = ui.Rect.fromLTWH(100, 100, 100, 100);
      final piece = await cropToPng(original, crop, 64, 64);
      expect(await readImageSize(piece), (64, 64));
    });
  });

  testWidgets('解码成 RGBA：可以只取一块并缩放', (tester) async {
    await tester.runAsync(() async {
      final png = await solidPng(100, 50);
      final full = await decodeRgba(png, 100, 50);
      expect(full.length, 100 * 50 * 4);
      expect(full.sublist(0, 4), [0xCC, 0x33, 0x44, 0xFF]);
      final part = await decodeRgba(png, 20, 20, source: const ui.Rect.fromLTWH(10, 10, 40, 40));
      expect(part.length, 20 * 20 * 4);
      expect(part[(10 * 20 + 10) * 4], 0xCC);
    });
  });

  testWidgets('局部重绘贴回：涂过的地方换成新图，远处一个像素都不变，生成参数带过去', (tester) async {
    await tester.runAsync(() async {
      const w = 240, h = 240;
      final base = await decodeRgba(await solidPng(w, h, const ui.Color(0xFF000000)), w, h);
      final generated = await decodeRgba(await solidPng(w, h, const ui.Color(0xFFFF0000)), w, h);
      final grid = MaskGrid.forCanvas(w, h)..stamp(15, 15, 4);
      final coverage = compositeCoverage(grid.toRgba(), w, h, base: base);
      final mixed = compositeInpainting(base, generated, coverage);
      final png = encodePng(
        mixed,
        w,
        h,
        textChunks: [
          textChunk('Comment', jsonEncode({'seed': 7})),
        ],
      );
      expect(await readImageSize(png), (w, h));
      expect(await redAt(png, 120, 120), 255);
      expect(await redAt(png, 2, 2), 0);
      expect(seedFromPng(png), 7);
    });
  });

  testWidgets('缩略图最长边不超过上限', (tester) async {
    await tester.runAsync(() async {
      final thumb = await thumbnailPng(await solidPng(600, 300), maxSide: 128);
      expect(await readImageSize(thumb), (128, 64));
    });
  });
}

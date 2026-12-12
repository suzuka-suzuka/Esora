import 'dart:io';
import 'dart:typed_data';

import 'package:esora/core/inpaint.dart' show encodePng;
import 'package:esora/core/local_image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('连续加载多张图及其缩略图，每一张都有对应的像素，原图保持原尺寸', () async {
    final results = await Future.wait([
      for (var i = 0; i < 4; i++)
        for (final width in [240, null])
          LocalImageProvider(
            bytes: img.encodePng(
              img.Image(width: 320, height: 480)..clear(img.ColorRgb8(i * 50, 20, 10)),
            ),
            width: width,
          ).decodeImage(),
    ]);
    for (final (index, image) in results.indexed) {
      expect((image.width, image.height), index.isEven ? (240, 360) : (320, 480));
      final data = (await image.toByteData())!;
      expect(data.getUint8(0), (index ~/ 2) * 50);
      expect(data.getUint8(3), 255);
      image.dispose();
    }
  });

  test('透明 PNG 缩小前先预乘，隐藏的绿色不会渗进红色边缘', () async {
    final bytes = encodePng(Uint8List.fromList([255, 0, 0, 255, 0, 255, 0, 0]), 2, 1);
    final image = await LocalImageProvider(bytes: bytes, width: 1).decodeImage();
    expect((image.width, image.height), (1, 1));
    final data = (await image.toByteData())!;
    expect(data.getUint8(0), inInclusiveRange(126, 128));
    expect(data.getUint8(1), 0);
    expect(data.getUint8(3), inInclusiveRange(126, 128));
    image.dispose();
  });

  test('历史大图和缩略图各自缓存，保留原图尺寸、颜色和全透明内容', () async {
    final temp = Directory.systemTemp.createTempSync('esora_full_image_');
    addTearDown(() => temp.deleteSync(recursive: true));
    for (final alpha in [255, 0]) {
      final file = File('${temp.path}/$alpha.png');
      final source = img.Image(width: 320, height: 480, numChannels: 4)
        ..clear(img.ColorRgba8(42, 125, 64, alpha));
      await file.writeAsBytes(img.encodePng(source));
      final original = LocalImageProvider(path: file.path);
      final thumb = LocalImageProvider(path: file.path, width: 240);
      expect(thumb, isNot(original));
      expect(thumb, LocalImageProvider(path: file.path, width: 240));
      final result = await original.decodeImage();
      expect((result.width, result.height), (320, 480));
      final data = (await result.toByteData())!;
      expect(data.getUint8(3), alpha);
      expect(data.getUint8(0), alpha == 0 ? 0 : 42);
      result.dispose();
    }
  });

  test('图库详情按宽高等比缩小，PNG、JPEG 和 WebP 都有实际像素', () async {
    final src = img.Image(width: 128, height: 96)..clear(img.ColorRgb8(30, 120, 210));
    for (final bytes in [img.encodePng(src), img.encodeJpg(src), img.encodeWebP(src)]) {
      final image = await LocalImageProvider(bytes: bytes, width: 100, height: 60).decodeImage();
      expect((image.width, image.height), (80, 60));
      final rgba = (await image.toByteData())!;
      expect(rgba.getUint8(2), closeTo(210, 5));
      expect(rgba.getUint8(3), 255);
      image.dispose();
    }
  });
}

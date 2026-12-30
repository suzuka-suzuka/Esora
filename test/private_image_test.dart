import 'dart:typed_data';

import 'package:esora/core/png_metadata.dart';
import 'package:esora/core/private_image.dart';
import 'package:esora/core/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('分享副本移除 PNG 文本和隐写 alpha，保持原图、RGB、透明背景和像素尺寸', () async {
    final image = img.Image(width: 64, height: 64, numChannels: 4);
    for (final pixel in image) {
      pixel.setRgba(112, 45, 89, 255);
    }
    final bits = 'stealth_pngcomp'.codeUnits.map((b) => b.toRadixString(2).padLeft(8, '0')).join();
    for (var i = 0; i < bits.length; i++) {
      image.getPixel(i ~/ 64, i % 64).a = 254 + int.parse(bits[i]);
    }
    image.getPixel(60, 60).a = 0;
    image.getPixel(61, 60).a = 121;
    final original = writePngText(img.encodePng(image), {
      'Comment': '{"prompt":"secret"}',
      'Description': 'secret',
      'Source': 'NovelAI',
      'vibe': 'private',
    });
    final copy = await privateImage(original);
    expect(readPngText(original)['Description'], 'secret');
    expect(readPngText(copy), isEmpty);
    final decoded = img.decodePng(copy)!;
    expect((decoded.width, decoded.height), (64, 64));
    for (var i = 0; i < bits.length; i++) {
      final pixel = decoded.getPixel(i ~/ 64, i % 64);
      expect([pixel.r, pixel.g, pixel.b, pixel.a], [112, 45, 89, 255]);
    }
    expect(decoded.getPixel(60, 60).a, 0);
    expect(decoded.getPixel(61, 60).a, closeTo(121, 1));
  });

  test('无法处理的图片不能当作干净副本发出', () async {
    await expectLater(privateImage(Uint8List(32)), throwsFormatException);
  });

  test('旧设置默认保护复制分享，另存和 ZIP 可独立选择', () {
    final settings = AppSettings.fromJson({'lockGalleryZoom': true});
    expect(settings.privateCopy, isTrue);
    expect(settings.privateExport, isFalse);
    expect(settings.toJson(), isNot(contains('lockGalleryZoom')));
    expect(settings.showGalleryInfo, isTrue);
    settings
      ..privateCopy = false
      ..privateExport = true
      ..showGalleryInfo = false;
    final restored = AppSettings.fromJson(settings.toJson());
    expect(restored.privateCopy, isFalse);
    expect(restored.privateExport, isTrue);
    expect(restored.showGalleryInfo, isFalse);
  });
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:esora/core/image_fields.dart';
import 'package:esora/core/png_metadata.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// 各种格式的小图，用别的软件存的：jpeg、webp、png 的参数在 EXIF 备注里
/// （编码分别是 ASCII、没写、UTF-16，两种字节序都有），hiddenWebp 藏在透明度里。
final Map<String, Uint8List> sampleImages = {
  for (final e
      in (jsonDecode(File('test/fixtures/image_fields.json').readAsStringSync()) as Map).entries)
    e.key as String: base64Decode(e.value as String),
};

const hiddenFields = {
  'Software': 'NovelAI',
  'Source': 'NovelAI Diffusion V4 37442FCA',
  'Comment': '{"prompt":"风","seed":31}',
};

/// 参数藏在透明度里、没有文字块的 PNG。
Uint8List hiddenPng({
  Map<String, String> fields = hiddenFields,
  int width = 32,
  int height = 128,
  img.PngFilter filter = img.PngFilter.paeth,
}) {
  final packed = gzip.encode(utf8.encode(jsonEncode(fields)));
  final size = ByteData(4)..setUint32(0, packed.length * 8);
  final data = [...ascii.encode('stealth_pngcomp'), ...size.buffer.asUint8List(), ...packed];
  final image = img.Image(width: width, height: height, numChannels: 4);
  for (final p in image) {
    final at = p.x * height + p.y;
    final bit = at < data.length * 8 ? data[at >> 3] >> (7 - at % 8) & 1 : 1;
    p.setRgba(p.x * 7, p.y, 90, 254 + bit);
  }
  return img.encodePng(image, filter: filter);
}

void main() {
  test('没有 PNG 文字块时读 EXIF 备注，认得各种格式、编码和字节序', () {
    for (final type in ['jpeg', 'webp', 'png']) {
      final comment = naiComment(readImageFields(sampleImages[type]!));
      expect((comment?['prompt'], comment?['seed']), ('女孩, rain', 77), reason: type);
    }
  });

  test('再没有就读透明度里藏的，PNG 和 WebP 都认', () async {
    for (final filter in img.PngFilter.values) {
      expect(readImageFields(hiddenPng(filter: filter)), hiddenFields, reason: filter.name);
    }
    // 第一列放不下开头的标记。
    expect(readImageFields(hiddenPng(width: 64, height: 64)), hiddenFields);
    final webp = await loadImageFields(sampleImages['hiddenWebp']!);
    expect(naiComment(webp)?['prompt'], '1girl, 风');
  });

  test('前一处有就不看后一处', () {
    final text = {'Software': 'NovelAI', 'Comment': '{"seed":5}'};
    expect(readImageFields(writePngText(hiddenPng(), text)), text);
    expect(naiComment(readImageFields(writePngText(sampleImages['png']!, text)))?['seed'], 5);
  });

  test('没有参数、不是 NovelAI 的图和坏图都不报错', () {
    final plain = img.encodePng(img.Image(width: 32, height: 128, numChannels: 4));
    expect(readImageFields(plain), isEmpty);
    expect(readImageFields(Uint8List(0)), isEmpty);
    expect(
      naiComment(readImageFields(hiddenPng(fields: {...hiddenFields, 'Software': 'X'}))),
      null,
    );
    for (final bytes in [...sampleImages.values, hiddenPng()]) {
      for (var end = 0; end < bytes.length; end += 7) {
        expect(() => readImageFields(Uint8List.sublistView(bytes, 0, end)), returnsNormally);
      }
    }
  });
}

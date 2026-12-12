import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:esora/core/png_metadata.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> _chunk(String type, List<int> data) {
  final length = ByteData(4)..setUint32(0, data.length);
  return [...length.buffer.asUint8List(), ...ascii.encode(type), ...data, 0, 0, 0, 0];
}

/// 拼一个只有文字块的 PNG（不校验 CRC，所以用 0 填）。
Uint8List fakePng({Map<String, Object?>? comment, Map<String, String> itxt = const {}}) {
  return Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
    ..._chunk('IHDR', List.filled(13, 0)),
    ..._chunk('tEXt', [...latin1.encode('Software'), 0, ...latin1.encode('NovelAI')]),
    if (comment != null)
      ..._chunk('tEXt', [...latin1.encode('Comment'), 0, ...utf8.encode(jsonEncode(comment))]),
    for (final e in itxt.entries)
      ..._chunk('iTXt', [
        ...latin1.encode(e.key), 0, 1, 0, 0, 0, //
        ...zlib.encode(utf8.encode(e.value)),
      ]),
    ..._chunk('IEND', []),
  ]);
}

void main() {
  test('读 tEXt 和压缩的 iTXt', () {
    final png = fakePng(comment: {'seed': 1}, itxt: {'Title': '标题'});
    final text = readPngText(png);
    expect(text['Software'], 'NovelAI');
    expect(text['Title'], '标题');
  });

  test('从 Comment 里读种子，中文也不乱码', () {
    final png = fakePng(comment: {'seed': 123456, 'prompt': '女孩'});
    expect(seedFromPng(png), 123456);
    expect(readNovelAiComment(png)?['prompt'], '女孩');
  });

  test('不是 PNG 或没有参数时返回空', () {
    expect(readPngText(Uint8List.fromList([1, 2, 3])), isEmpty);
    expect(seedFromPng(fakePng()), isNull);
  });

  test('截断的文件不报错', () {
    final png = fakePng(comment: {'seed': 1});
    expect(() => readPngText(Uint8List.sublistView(png, 0, png.length - 20)), returnsNormally);
  });
}

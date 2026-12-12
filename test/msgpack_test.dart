import 'dart:convert';
import 'dart:typed_data';

import 'package:esora/api/msgpack.dart';
import 'package:flutter_test/flutter_test.dart';

/// 测试用的最小 MessagePack 编码（只覆盖流式事件用到的类型）。
Uint8List encodeMsgpack(Object? value) {
  final out = BytesBuilder();
  void u8(int b) => out.addByte(b);
  void u32(int v) => out.add((ByteData(4)..setUint32(0, v)).buffer.asUint8List());
  void write(Object? v) {
    switch (v) {
      case null:
        u8(0xc0);
      case bool b:
        u8(b ? 0xc3 : 0xc2);
      case int i when i >= 0 && i < 128:
        u8(i);
      case int i:
        u8(0xd2);
        out.add((ByteData(4)..setInt32(0, i)).buffer.asUint8List());
      case double d:
        u8(0xcb);
        out.add((ByteData(8)..setFloat64(0, d)).buffer.asUint8List());
      case String s:
        final bytes = utf8.encode(s);
        u8(0xdb);
        u32(bytes.length);
        out.add(bytes);
      case Uint8List b:
        u8(0xc6);
        u32(b.length);
        out.add(b);
      case List<Object?> list:
        u8(0xdd);
        u32(list.length);
        list.forEach(write);
      case Map<Object?, Object?> map:
        u8(0xdf);
        u32(map.length);
        map.forEach((k, v) {
          write(k);
          write(v);
        });
      default:
        throw ArgumentError('不支持的类型 $v');
    }
  }

  write(value);
  return out.toBytes();
}

/// 加上 4 字节大端长度前缀。
Uint8List frame(Uint8List payload) => Uint8List.fromList([
  ...(ByteData(4)..setUint32(0, payload.length)).buffer.asUint8List(),
  ...payload,
]);

void main() {
  test('解码字典、字符串、数字、二进制', () {
    final data = encodeMsgpack({
      'event_type': 'final',
      'samp_ix': 1,
      'step_ix': 27,
      'neg': -5,
      'f': 0.5,
      'ok': true,
      'nil': null,
      'image': Uint8List.fromList([1, 2, 3]),
      'list': [1, 'a'],
    });
    final value = decodeMsgpack(data) as Map;
    expect(value['event_type'], 'final');
    expect(value['samp_ix'], 1);
    expect(value['step_ix'], 27);
    expect(value['neg'], -5);
    expect(value['f'], 0.5);
    expect(value['ok'], true);
    expect(value.containsKey('nil'), true);
    expect(value['image'], [1, 2, 3]);
    expect(value['list'], [1, 'a']);
  });

  test('短格式：fixmap、fixstr、负的 fixint', () {
    // {"a": -1}
    expect(decodeMsgpack(Uint8List.fromList([0x81, 0xa1, 0x61, 0xff])), {'a': -1});
  });

  test('数据不完整时报 FormatException', () {
    final data = encodeMsgpack({'image': Uint8List(10)});
    expect(
      () => decodeMsgpack(Uint8List.sublistView(data, 0, data.length - 3)),
      throwsFormatException,
    );
  });

  test('FrameSplitter 跨块拼帧', () {
    final a = frame(encodeMsgpack({'n': 1}));
    final b = frame(encodeMsgpack({'n': 2}));
    final all = [...a, ...b];
    final splitter = FrameSplitter();
    final frames = <Uint8List>[];
    for (var i = 0; i < all.length; i += 3) {
      frames.addAll(splitter.add(all.sublist(i, i + 3 > all.length ? all.length : i + 3)));
    }
    expect(splitter.hasRemainder, false);
    expect([for (final f in frames) (decodeMsgpack(f) as Map)['n']], [1, 2]);

    final partial = FrameSplitter()..add(a.sublist(0, a.length - 1));
    expect(partial.hasRemainder, true);
  });
}

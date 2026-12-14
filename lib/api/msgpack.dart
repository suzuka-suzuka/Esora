import 'dart:convert';
import 'dart:typed_data';

import '../l10n/language.dart';

/// 最小的 MessagePack 解码，只为读 NovelAI 流式生成的事件。
/// 支持 nil、布尔、整数、浮点、字符串、二进制、数组和字典；扩展类型跳过并返回 null。
Object? decodeMsgpack(Uint8List bytes) {
  try {
    return _Reader(bytes).read();
  } on RangeError {
    throw FormatException(tr.incompleteMessagePack);
  }
}

class _Reader {
  _Reader(this.bytes) : view = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData view;
  int offset = 0;

  int _u8() => view.getUint8(offset++);

  int _u16() {
    final v = view.getUint16(offset);
    offset += 2;
    return v;
  }

  int _u32() {
    final v = view.getUint32(offset);
    offset += 4;
    return v;
  }

  Uint8List _take(int n) {
    if (offset + n > bytes.length) throw FormatException(tr.incompleteMessagePack);
    final out = Uint8List.sublistView(bytes, offset, offset + n);
    offset += n;
    return out;
  }

  String _str(int n) => utf8.decode(_take(n), allowMalformed: true);

  List<Object?> _array(int n) => [for (var i = 0; i < n; i++) read()];

  Map<Object?, Object?> _map(int n) {
    final map = <Object?, Object?>{};
    for (var i = 0; i < n; i++) {
      final key = read();
      map[key] = read();
    }
    return map;
  }

  Object? read() {
    final b = _u8();
    if (b <= 0x7f) return b;
    if (b >= 0xe0) return b - 0x100;
    if (b & 0xf0 == 0x80) return _map(b & 0x0f);
    if (b & 0xf0 == 0x90) return _array(b & 0x0f);
    if (b & 0xe0 == 0xa0) return _str(b & 0x1f);
    switch (b) {
      case 0xc0:
        return null;
      case 0xc2:
        return false;
      case 0xc3:
        return true;
      case 0xc4:
        return Uint8List.fromList(_take(_u8()));
      case 0xc5:
        return Uint8List.fromList(_take(_u16()));
      case 0xc6:
        return Uint8List.fromList(_take(_u32()));
      case 0xc7:
        _take(_u8() + 1);
        return null;
      case 0xc8:
        _take(_u16() + 1);
        return null;
      case 0xc9:
        _take(_u32() + 1);
        return null;
      case 0xca:
        final v = view.getFloat32(offset);
        offset += 4;
        return v;
      case 0xcb:
        final v = view.getFloat64(offset);
        offset += 8;
        return v;
      case 0xcc:
        return _u8();
      case 0xcd:
        return _u16();
      case 0xce:
        return _u32();
      case 0xcf:
        final v = view.getUint64(offset);
        offset += 8;
        return v;
      case 0xd0:
        return view.getInt8(offset++);
      case 0xd1:
        final v = view.getInt16(offset);
        offset += 2;
        return v;
      case 0xd2:
        final v = view.getInt32(offset);
        offset += 4;
        return v;
      case 0xd3:
        final v = view.getInt64(offset);
        offset += 8;
        return v;
      case 0xd4:
        _take(2);
        return null;
      case 0xd5:
        _take(3);
        return null;
      case 0xd6:
        _take(5);
        return null;
      case 0xd7:
        _take(9);
        return null;
      case 0xd8:
        _take(17);
        return null;
      case 0xd9:
        return _str(_u8());
      case 0xda:
        return _str(_u16());
      case 0xdb:
        return _str(_u32());
      case 0xdc:
        return _array(_u16());
      case 0xdd:
        return _array(_u32());
      case 0xde:
        return _map(_u16());
      case 0xdf:
        return _map(_u32());
    }
    throw FormatException(tr.unknownMessagePackType(b.toRadixString(16)));
  }
}

/// 把网络上分块到达的数据切成「4 字节大端长度 + 内容」的帧。
class FrameSplitter {
  final _buffer = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);

  /// 喂进一块数据，返回凑齐的完整帧。
  List<Uint8List> add(List<int> chunk) {
    _buffer
      ..add(_pending)
      ..add(chunk);
    var data = _buffer.takeBytes();
    final frames = <Uint8List>[];
    var offset = 0;
    while (data.length - offset >= 4) {
      final length = ByteData.sublistView(data, offset, offset + 4).getUint32(0);
      if (length == 0 || length > 64 * 1024 * 1024) {
        throw FormatException(tr.invalidStreamFrame);
      }
      if (data.length - offset - 4 < length) break;
      frames.add(Uint8List.fromList(Uint8List.sublistView(data, offset + 4, offset + 4 + length)));
      offset += 4 + length;
    }
    _pending = Uint8List.fromList(Uint8List.sublistView(data, offset));
    data = Uint8List(0);
    return frames;
  }

  /// 数据流结束时还有没凑齐的帧。
  bool get hasRemainder => _pending.isNotEmpty;
}

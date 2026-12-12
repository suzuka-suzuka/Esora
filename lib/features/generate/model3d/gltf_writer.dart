// 在内存里拼 glTF：PMX 转成 glb、VRM 0.x 改写成 1.0 时用。纯 Dart，不碰渲染。
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// 把 glTF JSON 和二进制块打成 .glb。
Uint8List writeGlb(Map<String, dynamic> json, Uint8List? bin) {
  final text = utf8.encode(jsonEncode(json));
  final jsonLen = (text.length + 3) & ~3;
  final binLen = bin == null ? 0 : (bin.length + 3) & ~3;
  final total = 12 + 8 + jsonLen + (bin == null ? 0 : 8 + binLen);
  final out = Uint8List(total);
  final d = ByteData.sublistView(out);
  d.setUint32(0, 0x46546C67, Endian.little); // glTF
  d.setUint32(4, 2, Endian.little);
  d.setUint32(8, total, Endian.little);
  d.setUint32(12, jsonLen, Endian.little);
  d.setUint32(16, 0x4E4F534A, Endian.little); // JSON
  out.setRange(20, 20 + text.length, text);
  out.fillRange(20 + text.length, 20 + jsonLen, 0x20);
  if (bin != null) {
    final at = 20 + jsonLen;
    d.setUint32(at, binLen, Endian.little);
    d.setUint32(at + 4, 0x004E4942, Endian.little); // BIN
    out.setRange(at + 8, at + 8 + bin.length, bin);
  }
  return out;
}

/// 往一个 glTF 的二进制块里加数据，同时记下 bufferViews 和 accessors。
class GltfBinBuilder {
  final _chunks = BytesBuilder(copy: false);
  int _length = 0;
  final bufferViews = <Map<String, dynamic>>[];
  final accessors = <Map<String, dynamic>>[];

  int _view(Uint8List bytes, {int? target}) {
    final pad = (4 - _length % 4) % 4;
    if (pad > 0) {
      _chunks.add(Uint8List(pad));
      _length += pad;
    }
    bufferViews.add({
      'buffer': 0,
      'byteOffset': _length,
      'byteLength': bytes.length,
      'target': ?target,
    });
    _chunks.add(bytes);
    _length += bytes.length;
    return bufferViews.length - 1;
  }

  /// 放一段原样的字节（图片），返回 bufferView 序号。
  int addBytes(Uint8List bytes) => _view(bytes);

  int _accessor(
    Uint8List bytes,
    int componentType,
    int count,
    String type, {
    int? target,
    List<double>? min,
    List<double>? max,
    bool normalized = false,
  }) {
    accessors.add({
      'bufferView': _view(bytes, target: target),
      'componentType': componentType,
      'count': count,
      'type': type,
      'min': ?min,
      'max': ?max,
      if (normalized) 'normalized': true,
    });
    return accessors.length - 1;
  }

  /// float 顶点数据（VEC2 / VEC3 / VEC4 / MAT4）。[withBounds] 时写上 min/max（POSITION 要）。
  int addFloats(Float32List data, String type, {bool vertex = true, bool withBounds = false}) {
    final n = _components[type]!;
    final count = data.length ~/ n;
    List<double>? lo, hi;
    if (withBounds && count > 0) {
      lo = List.filled(n, double.infinity);
      hi = List.filled(n, -double.infinity);
      for (var i = 0; i < data.length; i++) {
        final c = i % n;
        if (data[i] < lo[c]) lo[c] = data[i];
        if (data[i] > hi[c]) hi[c] = data[i];
      }
    }
    return _accessor(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      5126,
      count,
      type,
      target: vertex ? 34962 : null,
      min: lo,
      max: hi,
    );
  }

  /// JOINTS_0（VEC4，按骨骼数选 u8 / u16）。
  int addJoints(Uint16List data, {required bool wide}) {
    final bytes = wide
        ? data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes)
        : Uint8List.fromList(data);
    return _accessor(bytes, wide ? 5123 : 5121, data.length ~/ 4, 'VEC4', target: 34962);
  }

  /// 三角形下标。
  int addIndices(Uint32List data) {
    final count = data.length;
    var maxIndex = 0;
    for (final i in data) {
      if (i > maxIndex) maxIndex = i;
    }
    if (maxIndex < 65535) {
      final small = Uint16List.fromList(data);
      return _accessor(small.buffer.asUint8List(), 5123, count, 'SCALAR', target: 34963);
    }
    return _accessor(data.buffer.asUint8List(), 5125, count, 'SCALAR', target: 34963);
  }

  Uint8List takeBytes() {
    final pad = (4 - _length % 4) % 4;
    if (pad > 0) _chunks.add(Uint8List(pad));
    _length += pad;
    return _chunks.takeBytes();
  }

  int get length => _length;

  static const _components = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4, 'MAT4': 16};
}

/// sRGB（0~1）转线性。
double srgbToLinear(double c) {
  if (c <= 0.04045) return c / 12.92;
  return math.pow((c + 0.055) / 1.055, 2.4).toDouble();
}

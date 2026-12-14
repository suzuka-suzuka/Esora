// PMX 贴图：认格式、解 TGA、看透明度（决定按不透明 / 镂空 / 半透明画）、取 toon 的暗面颜色。
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../../l10n/language.dart';
import 'pmx.dart';

/// 把一张贴图准备成能放进 glb 的样子；格式不支持（比如 DDS）时返回 null。
/// [toon] 时顺便取最底下一行的颜色。
Future<PmxTexture?> preparePmxTexture(Uint8List bytes, String path, {bool toon = false}) async {
  final kind = _sniff(bytes, path);
  switch (kind) {
    case null:
      return null;
    case 'tga':
      final img = decodeTga(bytes);
      if (img == null) return null;
      final png = await _encodePng(img.rgba, img.width, img.height);
      return PmxTexture(
        bytes: png,
        mimeType: 'image/png',
        alpha: classifyAlpha(img.rgba),
        toonShadow: toon ? toonShadowOf(img.rgba, img.width, img.height) : null,
      );
    case 'jpeg' when !toon:
      return PmxTexture(bytes: bytes, mimeType: 'image/jpeg');
    case 'png' when !toon && !_pngMayHaveAlpha(bytes):
      return PmxTexture(bytes: bytes, mimeType: 'image/png');
  }
  // 其余的解出来看看（大图缩到 1024 以内再看，够判断了）。
  final rgba = await _decode(bytes, toon ? null : 1024);
  if (rgba == null) return null;
  return PmxTexture(
    bytes: bytes,
    mimeType: 'image/$kind',
    alpha: classifyAlpha(rgba.data),
    toonShadow: toon ? toonShadowOf(rgba.data, rgba.width, rgba.height) : null,
  );
}

String? _sniff(Uint8List b, String path) {
  bool starts(List<int> magic) {
    if (b.length < magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (b[i] != magic[i]) return false;
    }
    return true;
  }

  if (starts(const [0x89, 0x50, 0x4E, 0x47])) return 'png';
  if (starts(const [0xFF, 0xD8])) return 'jpeg';
  if (starts(const [0x42, 0x4D])) return 'bmp';
  if (starts(const [0x47, 0x49, 0x46, 0x38])) return 'gif';
  if (starts(const [0x52, 0x49, 0x46, 0x46])) return 'webp';
  if (starts(const [0x44, 0x44, 0x53, 0x20])) return null; // DDS
  if (path.toLowerCase().endsWith('.tga')) return 'tga';
  return null;
}

/// PNG 文件头是带 alpha 的颜色类型，或者有 tRNS 块。
bool _pngMayHaveAlpha(Uint8List b) {
  if (b.length < 33) return true;
  final colorType = b[25];
  if (colorType == 4 || colorType == 6) return true;
  final d = ByteData.sublistView(b);
  var pos = 8;
  while (pos + 8 <= b.length) {
    final len = d.getUint32(pos);
    final type = String.fromCharCodes(b, pos + 4, pos + 8);
    if (type == 'tRNS') return true;
    if (type == 'IDAT' || type == 'IEND') return false;
    pos += 12 + len;
  }
  return false;
}

Future<({Uint8List data, int width, int height})?> _decode(Uint8List bytes, int? maxSide) async {
  try {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final desc = await ui.ImageDescriptor.encoded(buffer);
    var w = desc.width, h = desc.height;
    if (maxSide != null && (w > maxSide || h > maxSide)) {
      final s = maxSide / (w > h ? w : h);
      w = (w * s).round().clamp(1, maxSide);
      h = (h * s).round().clamp(1, maxSide);
    }
    final codec = await desc.instantiateCodec(targetWidth: w, targetHeight: h);
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    final out = (
      data: data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      width: frame.image.width,
      height: frame.image.height,
    );
    frame.image.dispose();
    codec.dispose();
    desc.dispose();
    buffer.dispose();
    return out;
  } catch (_) {
    return null;
  }
}

Future<Uint8List> _encodePng(Uint8List rgba, int width, int height) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
  final desc = ui.ImageDescriptor.raw(
    buffer,
    width: width,
    height: height,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final codec = await desc.instantiateCodec();
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
  frame.image.dispose();
  codec.dispose();
  desc.dispose();
  buffer.dispose();
  return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

/// 透明像素很少就当不透明；透明的里面半透明占多数就是 [PmxAlpha.soft]，否则是镂空。
PmxAlpha classifyAlpha(Uint8List rgba) {
  final n = rgba.length ~/ 4;
  if (n == 0) return PmxAlpha.none;
  var transparent = 0, soft = 0;
  for (var i = 3; i < rgba.length; i += 4) {
    final a = rgba[i];
    if (a < 250) {
      transparent++;
      if (a >= 8 && a < 248) soft++;
    }
  }
  if (transparent < n * 0.0005) return PmxAlpha.none;
  return soft > transparent * 0.4 ? PmxAlpha.soft : PmxAlpha.binary;
}

/// toon 贴图最底下一行中间的颜色（MMD 背光处取这里）。
List<double> toonShadowOf(Uint8List rgba, int width, int height) {
  final i = ((height - 1) * width + width ~/ 2) * 4;
  return [rgba[i] / 255, rgba[i + 1] / 255, rgba[i + 2] / 255];
}

/// 解 TGA（真彩色、灰度、调色板，带不带 RLE 都行），输出从上到下的 RGBA。
({Uint8List rgba, int width, int height})? decodeTga(Uint8List b) {
  if (b.length < 18) return null;
  final d = ByteData.sublistView(b);
  final idLen = b[0], mapType = b[1], type = b[2];
  final mapFirst = d.getUint16(3, Endian.little), mapLen = d.getUint16(5, Endian.little);
  final mapBits = b[7];
  final width = d.getUint16(12, Endian.little), height = d.getUint16(14, Endian.little);
  final bits = b[16], desc = b[17];
  if (width == 0 || height == 0 || width * height > 16384 * 16384) return null;
  final rle = type >= 9;
  final base = type & 7;
  if (base != 1 && base != 2 && base != 3) return null;
  var pos = 18 + idLen;

  List<int> readColor(int bitsPer, int at) {
    switch (bitsPer) {
      case 8:
        final g = b[at];
        return [g, g, g, 255];
      case 15 || 16:
        final v = b[at] | (b[at + 1] << 8);
        int c(int x) => (x << 3) | (x >> 2);
        return [
          c((v >> 10) & 31),
          c((v >> 5) & 31),
          c(v & 31),
          bitsPer == 16 && v & 0x8000 == 0 ? 0 : 255,
        ];
      case 24:
        return [b[at + 2], b[at + 1], b[at], 255];
      case 32:
        return [b[at + 2], b[at + 1], b[at], b[at + 3]];
    }
    throw FormatException(tr.unsupportedTga);
  }

  final palette = <List<int>>[];
  if (mapType == 1) {
    final entry = (mapBits + 7) ~/ 8;
    for (var i = 0; i < mapLen; i++) {
      palette.add(readColor(mapBits, pos + i * entry));
    }
    pos += mapLen * entry;
  }
  final bpp = (bits + 7) ~/ 8;
  final n = width * height;
  final pixels = Uint8List(n * 4);
  var alphaSeen = false;
  void put(int i, int at) {
    final List<int> c;
    if (base == 1) {
      final idx = (bpp == 2 ? b[at] | (b[at + 1] << 8) : b[at]) - mapFirst;
      c = idx >= 0 && idx < palette.length ? palette[idx] : const [0, 0, 0, 255];
    } else if (base == 3) {
      c = [b[at], b[at], b[at], bits == 16 ? b[at + 1] : 255];
    } else {
      c = readColor(bits, at);
    }
    pixels.setRange(i * 4, i * 4 + 4, c);
    if (c[3] != 0) alphaSeen = true;
  }

  try {
    if (!rle) {
      for (var i = 0; i < n; i++) {
        put(i, pos + i * bpp);
      }
    } else {
      var i = 0;
      while (i < n) {
        final head = b[pos++];
        final count = (head & 0x7F) + 1;
        if (head & 0x80 != 0) {
          for (var k = 0; k < count && i < n; k++) {
            put(i++, pos);
          }
          pos += bpp;
        } else {
          for (var k = 0; k < count && i < n; k++) {
            put(i++, pos);
            pos += bpp;
          }
        }
      }
    }
  } on RangeError {
    return null;
  }
  // 32 位但 alpha 全是 0 的（不少工具这么存）：当不透明。
  if (!alphaSeen) {
    for (var i = 3; i < pixels.length; i += 4) {
      pixels[i] = 255;
    }
  }
  // 默认从下往上存；描述字节第 5 位表示从上往下。
  if (desc & 0x20 == 0) {
    final row = width * 4;
    final tmp = Uint8List(row);
    for (var y = 0; y < height ~/ 2; y++) {
      final a = y * row, z = (height - 1 - y) * row;
      tmp.setRange(0, row, pixels, a);
      pixels.setRange(a, a + row, pixels, z);
      pixels.setRange(z, z + row, tmp);
    }
  }
  return (rgba: pixels, width: width, height: height);
}

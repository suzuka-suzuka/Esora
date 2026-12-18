// 局部重绘的结果合成，照官网的做法：
// 发给服务器的是 8 像素一格的黑白蒙版（add_original_image 关掉），
// 结果回来后在本地用柔化过的蒙版贴回原图，柔化边缘以外的像素一个都不变。
// 这里都是纯 Dart 的像素运算，可以放进 Isolate.run 里跑。
import 'dart:io' show ZLibCodec;
import 'dart:math';
import 'dart:typed_data';

import '../l10n/language.dart';

/// 整数像素区域。
typedef PixelRect = ({int x, int y, int width, int height});

/// 蒙版太小：一格都没选中。
class MaskTooSmall implements Exception {
  @override
  String toString() => tr.smallMask;
}

/// 一个像素「涂了多少」：R 通道乘不透明度。
int _maskValue(Uint8List rgba, int i) => rgba[i] * rgba[i + 3] ~/ 255;

/// 贴回原图时每个像素用多少新内容（0 到 255）：把选中的格子往外扩 4 格，再做两遍半径 20 的方框模糊。
/// [base] 给了时，原图完全透明、又被选中的像素直接全换掉，免得留下半透明的缝。
Uint8List compositeCoverage(Uint8List request, int width, int height, {Uint8List? base}) {
  final lw = width ~/ 8, lh = height ~/ 8;
  var latent = Uint8List(lw * lh);
  for (var y = 0; y < lh; y++) {
    for (var x = 0; x < lw; x++) {
      latent[y * lw + x] = request[(y * 8 * width + x * 8) * 4];
    }
  }
  for (var round = 0; round < 4; round++) {
    final grown = Uint8List(latent.length);
    for (var y = 0; y < lh; y++) {
      for (var x = 0; x < lw; x++) {
        var hit = false;
        for (var dy = -1; dy <= 1 && !hit; dy++) {
          final ny = y + dy;
          if (ny < 0 || ny >= lh) continue;
          for (var dx = -1; dx <= 1; dx++) {
            final nx = x + dx;
            if (nx >= 0 && nx < lw && latent[ny * lw + nx] != 0) {
              hit = true;
              break;
            }
          }
        }
        grown[y * lw + x] = hit ? 255 : 0;
      }
    }
    latent = grown;
  }
  final coverage = Uint8List(width * height);
  for (var y = 0; y < height; y++) {
    final row = (y ~/ 8) * lw;
    for (var x = 0; x < width; x++) {
      coverage[y * width + x] = latent[row + x ~/ 8];
    }
  }
  _blur(coverage, width, height);
  if (base != null) {
    for (var p = 0, i = 0; p < coverage.length; p++, i += 4) {
      if (base[i + 3] == 0 && request[i] == 255) coverage[p] = 255;
    }
  }
  return coverage;
}

/// 边缘夹紧的方框模糊，半径、遍数和整数归一化都和官网一样。
void _blur(Uint8List coverage, int width, int height) {
  const radius = 20;
  final horizontal = Int32List(coverage.length);
  for (var round = 0; round < 2; round++) {
    for (var y = 0; y < height; y++) {
      final row = y * width;
      var sum = 0;
      for (var dx = -radius; dx <= radius; dx++) {
        sum += coverage[row + dx.clamp(0, width - 1)];
      }
      for (var x = 0; x < width; x++) {
        horizontal[row + x] = sum;
        sum += coverage[row + min(width - 1, x + radius + 1)] - coverage[row + max(0, x - radius)];
      }
    }
    for (var x = 0; x < width; x++) {
      var sum = 0;
      for (var dy = -radius; dy <= radius; dy++) {
        sum += horizontal[dy.clamp(0, height - 1) * width + x];
      }
      for (var y = 0; y < height; y++) {
        coverage[y * width + x] = min(255, (sum * 39) >> 16);
        sum +=
            horizontal[min(height - 1, y + radius + 1) * width + x] -
            horizontal[max(0, y - radius) * width + x];
      }
    }
  }
}

/// 按 [coverage] 把 [generated] 混进 [base]（都是非预乘的 RGBA，尺寸一样）。
/// coverage 为 0 的像素原样保留，255 的整个换成新的，中间的按不透明度加权混合。
Uint8List compositeInpainting(Uint8List base, Uint8List generated, Uint8List coverage) {
  if (base.length != generated.length || base.length != coverage.length * 4) {
    throw ArgumentError(tr.maskSizeMismatch);
  }
  final out = Uint8List.fromList(base);
  for (var p = 0, i = 0; p < coverage.length; p++, i += 4) {
    final c = coverage[p];
    if (c == 0) continue;
    if (c == 255) {
      out[i] = generated[i];
      out[i + 1] = generated[i + 1];
      out[i + 2] = generated[i + 2];
      out[i + 3] = generated[i + 3];
      continue;
    }
    final weight = c / 255;
    final sourceWeight = (1 - weight) * base[i + 3] / 255;
    final generatedWeight = weight * generated[i + 3] / 255;
    final alpha = sourceWeight + generatedWeight;
    for (var k = 0; k < 3; k++) {
      out[i + k] = alpha == 0
          ? 0
          : ((base[i + k] * sourceWeight + generated[i + k] * generatedWeight) / alpha).round();
    }
    out[i + 3] = (alpha * 255).round();
  }
  return out;
}

/// 单通道双线性缩放，柔化蒙版从画布尺寸缩到聚焦区域的实际尺寸用。
Uint8List resizeChannel(Uint8List src, int sw, int sh, int dw, int dh) {
  if (sw == dw && sh == dh) return Uint8List.fromList(src);
  final out = Uint8List(dw * dh);
  for (var y = 0; y < dh; y++) {
    final fy = ((y + 0.5) * sh / dh - 0.5).clamp(0, sh - 1).toDouble();
    final y0 = fy.floor(), y1 = min(y0 + 1, sh - 1);
    final ty = fy - y0;
    for (var x = 0; x < dw; x++) {
      final fx = ((x + 0.5) * sw / dw - 0.5).clamp(0, sw - 1).toDouble();
      final x0 = fx.floor(), x1 = min(x0 + 1, sw - 1);
      final tx = fx - x0;
      final top = src[y0 * sw + x0] * (1 - tx) + src[y0 * sw + x1] * tx;
      final bottom = src[y1 * sw + x0] * (1 - tx) + src[y1 * sw + x1] * tx;
      out[y * dw + x] = (top * (1 - ty) + bottom * ty).round();
    }
  }
  return out;
}

/// 聚焦重绘贴回：结果 [patch]（已缩放成区域尺寸）按 [coverage] 混进原图 [base] 的 [crop] 位置。
/// [cropMask] 是区域内原尺寸的蒙版 RGBA，原图透明又被涂了的像素整个换掉。
Uint8List compositeFocused({
  required Uint8List base,
  required int width,
  required PixelRect crop,
  required Uint8List patch,
  required Uint8List coverage,
  required Uint8List cropMask,
}) {
  final cw = crop.width, ch = crop.height;
  final cropBase = Uint8List(cw * ch * 4);
  for (var y = 0; y < ch; y++) {
    final from = ((crop.y + y) * width + crop.x) * 4;
    cropBase.setRange(y * cw * 4, (y + 1) * cw * 4, base, from);
  }
  final blend = Uint8List.fromList(coverage);
  for (var p = 0, i = 0; p < blend.length; p++, i += 4) {
    if (cropBase[i + 3] == 0 && _maskValue(cropMask, i) > 155) blend[p] = 255;
  }
  final mixed = compositeInpainting(cropBase, patch, blend);
  final out = Uint8List.fromList(base);
  for (var y = 0; y < ch; y++) {
    out.setRange(
      ((crop.y + y) * width + crop.x) * 4,
      ((crop.y + y) * width + crop.x + cw) * 4,
      mixed,
      y * cw * 4,
    );
  }
  return out;
}

// ---------------------------------------------------------------- PNG

/// 只检查最终合成图，原图和蒙版区域都可以透明。空白结果不能当作成功出图写入历史。
Uint8List encodeInpaintResult(Uint8List rgba, int width, int height, List<Uint8List> chunks) {
  for (var i = 3; i < rgba.length; i += 4) {
    if (rgba[i] != 0) return encodePng(rgba, width, height, textChunks: chunks);
  }
  throw const _EmptyInpaintResult();
}

class _EmptyInpaintResult implements Exception {
  const _EmptyInpaintResult();

  @override
  String toString() => tr.fullyTransparent;
}

final _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc(Uint8List bytes, int start, int end) {
  var c = 0xFFFFFFFF;
  for (var i = start; i < end; i++) {
    c = _crcTable[(c ^ bytes[i]) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

Uint8List _chunk(String type, List<int> data) {
  final out = Uint8List(12 + data.length);
  final view = ByteData.sublistView(out);
  view.setUint32(0, data.length);
  out.setAll(4, type.codeUnits);
  out.setAll(8, data);
  view.setUint32(8 + data.length, _crc(out, 4, 8 + data.length));
  return out;
}

int _paeth(int a, int b, int c) {
  final p = a + b - c;
  final pa = (p - a).abs(), pb = (p - b).abs(), pc = (p - c).abs();
  if (pa <= pb && pa <= pc) return a;
  return pb <= pc ? b : c;
}

/// 把非预乘的 RGBA 编成 PNG。[textChunks] 是要原样带上的文字块（含长度和 CRC 的整块）。
Uint8List encodePng(
  Uint8List rgba,
  int width,
  int height, {
  List<Uint8List> textChunks = const [],
}) {
  const bpp = 4;
  final stride = width * bpp;
  final raw = Uint8List((stride + 1) * height);
  for (var y = 0; y < height; y++) {
    final row = y * stride;
    final o = y * (stride + 1);
    raw[o] = 4; // Paeth
    for (var x = 0; x < stride; x++) {
      final a = x >= bpp ? rgba[row + x - bpp] : 0;
      final b = y > 0 ? rgba[row - stride + x] : 0;
      final c = x >= bpp && y > 0 ? rgba[row - stride + x - bpp] : 0;
      raw[o + 1 + x] = (rgba[row + x] - _paeth(a, b, c)) & 0xFF;
    }
  }
  final header = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // 位深
    ..setUint8(9, 6); // RGBA
  final builder = BytesBuilder(copy: false)
    ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(_chunk('IHDR', header.buffer.asUint8List()));
  for (final c in textChunks) {
    builder.add(c);
  }
  builder
    ..add(_chunk('IDAT', ZLibCodec(level: 6).encode(raw)))
    ..add(_chunk('IEND', const []));
  return builder.takeBytes();
}

/// PNG 里所有文字块（tEXt / iTXt / zTXt）的原始字节，贴回原图后用来保留生成参数。
List<Uint8List> pngTextChunks(Uint8List png) {
  const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (png.length < 8) return const [];
  for (var i = 0; i < 8; i++) {
    if (png[i] != signature[i]) return const [];
  }
  final view = ByteData.sublistView(png);
  final out = <Uint8List>[];
  var pos = 8;
  while (pos + 12 <= png.length) {
    final length = view.getUint32(pos);
    final end = pos + 12 + length;
    if (end > png.length) break;
    final type = String.fromCharCodes(png, pos + 4, pos + 8);
    if (type == 'tEXt' || type == 'iTXt' || type == 'zTXt') {
      out.add(Uint8List.fromList(Uint8List.sublistView(png, pos, end)));
    } else if (type == 'IEND') {
      break;
    }
    pos = end;
  }
  return out;
}

import 'dart:typed_data';

import 'package:esora/api/nai_client.dart' show TagSuggestion;
import 'package:esora/core/inpaint.dart';
import 'package:esora/core/mask_grid.dart';
import 'package:esora/features/generate/generate_controller.dart' show filterTags;
import 'package:flutter_test/flutter_test.dart';

import 'image_ops_test.dart' show textChunk;

/// [width] × [height] 的 RGBA，[white] 里的像素涂白，其余黑。
Uint8List _mask(int width, int height, bool Function(int x, int y) white) {
  final out = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      final v = white(x, y) ? 255 : 0;
      out[i] = out[i + 1] = out[i + 2] = v;
      out[i + 3] = 255;
    }
  }
  return out;
}

Uint8List _solid(int width, int height, List<int> rgba) {
  final out = Uint8List(width * height * 4);
  for (var i = 0; i < out.length; i += 4) {
    out.setRange(i, i + 4, rgba);
  }
  return out;
}

void main() {
  group('蒙版格子', () {
    test('8 像素一格：发给服务器时选中的格子整格白', () {
      final grid = MaskGrid(2, 2)..cells[0] = 1;
      final rgba = grid.toRgba();
      int at(int x, int y) => rgba[(y * 16 + x) * 4];
      expect(at(0, 0), 255);
      expect(at(7, 7), 255);
      expect(at(8, 0), 0);
      expect(at(15, 15), 0);
      expect(MaskGrid.forCanvas(832, 1216).width, 104);
    });

    test('圆笔刷、方笔刷、橡皮', () {
      final grid = MaskGrid(20, 20)..stamp(10, 10, 4);
      expect(grid.at(10, 10), true);
      expect(grid.at(9, 9), true);
      expect(grid.at(7, 10), false);
      expect(grid.at(14, 14), false);
      grid.stamp(10, 10, 4, erase: true);
      expect(grid.isEmpty, true);
      grid.stamp(10, 10, 4, square: true);
      expect(grid.at(8, 8), true);
      expect(grid.at(11, 11), true);
      expect(grid.at(12, 12), false);
      // 小于一格时至少盖住所在的那一格。
      expect((MaskGrid(4, 4)..stamp(2.5, 2.5, 0.5)).at(2, 2), true);
    });

    test('拖动连成线；填充只填相连的空格子', () {
      final grid = MaskGrid(30, 10)..line(2, 5, 27, 5, 2);
      for (var x = 3; x < 27; x++) {
        expect(grid.at(x, 5), true, reason: 'x=$x');
      }
      // 画一圈框，框里填充只填框里。
      final box = MaskGrid(10, 10);
      for (var i = 2; i <= 6; i++) {
        box.cells[2 * 10 + i] = box.cells[6 * 10 + i] = box.cells[i * 10 + 2] =
            box.cells[i * 10 + 6] = 1;
      }
      box.fill(4, 4);
      expect(box.at(4, 4), true);
      expect(box.at(0, 0), false);
      box.fill(4, 4);
      expect(box.cells.where((c) => c == 1).length, 25);
    });

    test('改画布尺寸时按比例重新分格；外框和裁剪', () {
      final grid = MaskGrid(4, 4)..cells[5] = 1;
      final big = grid.resized(8, 8);
      expect(big.at(2, 2) && big.at(3, 3), true);
      expect(big.at(0, 0), false);
      expect(big.bounds(), (x: 2, y: 2, width: 2, height: 2));
      expect(MaskGrid(3, 3).bounds(), isNull);
      final piece = big.crop((x: 2, y: 2, width: 3, height: 3));
      expect(piece.at(0, 0) && piece.at(1, 1), true);
      expect(piece.at(2, 2), false);
    });

    test('聚焦区域：往里缩上下文范围，框里没涂时整块都算，框外的蒙版去掉', () {
      const area = (x: 0, y: 0, width: 40, height: 30);
      final inner = focusInner(area, 96)!;
      expect(inner, (x: 12, y: 12, width: 16, height: 6));
      expect(focusInner((x: 0, y: 0, width: 20, height: 20), 96), isNull);

      final grid = MaskGrid(40, 30)..cells[0] = 1;
      grid.clipTo(inner);
      expect(grid.at(0, 0), false);
      expect(grid.at(12, 12) && grid.at(27, 17), true);
      expect(grid.at(28, 17), false);

      final kept = MaskGrid(40, 30)..cells[15 * 40 + 15] = 1;
      kept.clipTo(inner);
      expect(kept.cells.where((c) => c == 1).length, 1);
    });

    test('聚焦重绘的画布：按区域比例放大到约 1MP，取 64 的倍数', () {
      expect(focusTargetSize(256, 256), (1024, 1024));
      expect(focusTargetSize(768, 384), (1408, 704));
      expect(focusTargetSize(1024, 900), (1024, 900));
    });
  });

  group('贴回原图', () {
    test('柔化范围：选中处全换，往外慢慢过渡，远处完全不动', () {
      const size = 320;
      final request = _mask(size, size, (x, y) => (x - 160).abs() < 24 && (y - 160).abs() < 24);
      final coverage = compositeCoverage(request, size, size);
      int at(int x, int y) => coverage[y * size + x];
      expect(at(160, 160), 255);
      expect(at(5, 5), 0);
      // 从中心往外不会变多。
      var last = 255;
      for (var x = 160; x < size; x += 8) {
        expect(at(x, 160), lessThanOrEqualTo(last));
        last = at(x, 160);
      }
      expect(last, 0);
    });

    test('原图透明又被涂了的地方整个换掉', () {
      const size = 64;
      final request = _mask(size, size, (x, y) => true);
      final transparent = Uint8List(size * size * 4);
      final coverage = compositeCoverage(request, size, size, base: transparent);
      expect(coverage.every((v) => v == 255), true);
    });

    test('按覆盖程度混合，覆盖 0 的像素和原图一模一样', () {
      final base = _solid(2, 1, [10, 20, 30, 255]);
      final generated = _solid(2, 1, [200, 100, 50, 255]);
      final mixed = compositeInpainting(base, generated, Uint8List.fromList([255, 0]));
      expect(mixed.sublist(0, 4), [200, 100, 50, 255]);
      expect(mixed.sublist(4, 8), [10, 20, 30, 255]);
    });
  });

  group('聚焦重绘', () {
    test('单通道缩放：同尺寸原样，常数图缩完还是常数', () {
      final src = Uint8List.fromList(List.filled(16, 77));
      expect(resizeChannel(src, 4, 4, 4, 4), src);
      expect(resizeChannel(src, 4, 4, 9, 3).every((v) => v == 77), true);
    });

    test('贴回：只改区域里的像素', () {
      final base = _solid(64, 64, [0, 0, 0, 255]);
      const crop = (x: 16, y: 16, width: 32, height: 32);
      final out = compositeFocused(
        base: base,
        width: 64,
        crop: crop,
        patch: _solid(32, 32, [255, 0, 0, 255]),
        coverage: Uint8List.fromList(List.filled(32 * 32, 255)),
        cropMask: _mask(32, 32, (x, y) => true),
      );
      int red(int x, int y) => out[(y * 64 + x) * 4];
      expect(red(20, 20), 255);
      expect(red(47, 47), 255);
      expect(red(15, 15), 0);
      expect(red(48, 30), 0);
    });
  });

  test('PNG：文字块原样带上，也能再读出来', () {
    final chunk = textChunk('Comment', '{"seed":1}');
    final png = encodePng(_solid(3, 2, [1, 2, 3, 255]), 3, 2, textChunks: [chunk]);
    expect(png.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    final chunks = pngTextChunks(png);
    expect(chunks, hasLength(1));
    expect(chunks.single, chunk);
    expect(pngTextChunks(Uint8List.fromList([1, 2, 3])), isEmpty);
  });

  test('补全过滤：从词头或某个词开头匹配，下划线当空格', () {
    const tags = [
      TagSuggestion('long_hair'),
      TagSuggestion('very long hair'),
      TagSuggestion('belong'),
    ];
    expect(filterTags(tags, 'long h').map((t) => t.tag), ['long_hair', 'very long hair']);
    expect(filterTags(tags, 'LONG').map((t) => t.tag), ['long_hair', 'very long hair']);
    expect(filterTags(tags, ''), tags);
  });
}

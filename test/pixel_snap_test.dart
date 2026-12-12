import 'dart:math';
import 'dart:typed_data';

import 'package:esora/core/pixel_snap.dart';
import 'package:flutter_test/flutter_test.dart';

/// 造一张「放大过的像素画」：随机色块按非整数倍放大，再加一点噪声。
({Uint8List rgba, int w, int h, List<List<int>> cells}) _fake(
  int cw,
  int ch,
  double pitch, {
  int seed = 1,
  bool holes = false,
}) {
  final r = Random(seed);
  final palette = [
    for (var i = 0; i < 10; i++) [r.nextInt(256), r.nextInt(256), r.nextInt(256)],
  ];
  final cells = <List<int>>[];
  for (var i = 0; i < cw * ch; i++) {
    cells.add(i % cw > 0 && r.nextDouble() < 0.5 ? cells.last : palette[r.nextInt(palette.length)]);
  }
  final w = (cw * pitch).round(), h = (ch * pitch).round();
  final out = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final cx = min(cw - 1, ((x + 0.5) / pitch).floor());
      final cy = min(ch - 1, ((y + 0.5) / pitch).floor());
      final c = cells[cy * cw + cx];
      final i = (y * w + x) * 4;
      for (var k = 0; k < 3; k++) {
        out[i + k] = (c[k] + r.nextInt(13) - 6).clamp(0, 255);
      }
      out[i + 3] = holes && (cx + cy) % 7 == 0 ? 0 : 255;
    }
  }
  return (rgba: out, w: w, h: h, cells: cells);
}

void main() {
  test('还原非整数倍放大的像素画：格子数、间距和颜色', () {
    final f = _fake(40, 30, 7.3);
    final r = pixelSnap(f.rgba, f.w, f.h, const PixelSnapOptions(palette: PixelSnapPalette.off));
    expect(r.width, 40);
    expect(r.height, 30);
    expect(r.pitchX, closeTo(7.3, 0.15));
    expect(r.pitchY, closeTo(7.3, 0.15));
    expect(r.alpha, isNull);
    var off = 0;
    for (var i = 0; i < 40 * 30; i++) {
      for (var k = 0; k < 3; k++) {
        if ((r.rgb[i * 3 + k] - f.cells[i][k]).abs() > 6) off++;
      }
    }
    expect(off, lessThan(40 * 30 * 3 * 0.02));
  });

  test('透明的格子保留透明', () {
    final f = _fake(32, 24, 5, seed: 7, holes: true);
    final r = pixelSnap(f.rgba, f.w, f.h, const PixelSnapOptions(palette: PixelSnapPalette.off));
    expect((r.width, r.height), (32, 24));
    expect(r.alpha, isNotNull);
    expect(r.alpha![0], 0); // (0,0) 那格是透明的
    expect(r.alpha![1], 255);
  });

  test('自定义颜色数不超过设定值，自动减色合并相近的颜色', () {
    final f = _fake(24, 36, 11.6, seed: 3);
    final custom = pixelSnap(
      f.rgba,
      f.w,
      f.h,
      const PixelSnapOptions(palette: PixelSnapPalette.custom, colors: 6),
    );
    expect((custom.width, custom.height), (24, 36));
    expect(custom.paletteSize, lessThanOrEqualTo(6));
    final auto = pixelSnap(f.rgba, f.w, f.h, const PixelSnapOptions());
    // 原图 10 种颜色加噪声；自动减色后应该接近原来的色数。
    expect(auto.paletteSize, inInclusiveRange(6, 12));
  });

  test('纯色图找不到网格时报错', () {
    const w = 64, h = 64;
    final rgba = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      rgba
        ..[i * 4] = 120
        ..[i * 4 + 1] = 80
        ..[i * 4 + 2] = 200
        ..[i * 4 + 3] = 255;
    }
    expect(
      () => pixelSnap(rgba, w, h, const PixelSnapOptions(palette: PixelSnapPalette.off)),
      throwsA(isA<PixelSnapException>()),
    );
  });

  test('放大倍数按原图和格子数算', () {
    final r = PixelSnapResult(
      rgb: Uint8List(3),
      alpha: null,
      width: 40,
      height: 30,
      pitchX: 7.3,
      pitchY: 7.3,
      paletteSize: null,
    );
    expect(pixelSnapUpscaleFactor(292, 219, r), 7);
  });
}

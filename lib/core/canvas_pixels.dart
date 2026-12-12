import 'dart:math';
import 'dart:typed_data';

/// 画布编辑器里要逐像素算的几件事（数据都是 RGBA，每像素 4 字节），照官网的算法。

/// 官网的填充：从 ([x], [y]) 开始，把和起点颜色相近、连在一起的像素换成 [color]（RGBA）。
/// 相近指 RGBA 四个分量差的平方和不超过 [tolerance] 的平方。返回有没有改动。
bool floodFill(
  Uint8List rgba,
  int width,
  int height,
  int x,
  int y,
  (int, int, int, int) color,
  int tolerance,
) {
  if (x < 0 || y < 0 || x >= width || y >= height) return false;
  final start = (y * width + x) * 4;
  final sr = rgba[start], sg = rgba[start + 1], sb = rgba[start + 2], sa = rgba[start + 3];
  final (cr, cg, cb, ca) = color;
  if (sr == cr && sg == cg && sb == cb && sa == ca) return false;
  final limit = tolerance * tolerance;
  bool near(int i) {
    final dr = rgba[i] - sr, dg = rgba[i + 1] - sg, db = rgba[i + 2] - sb, da = rgba[i + 3] - sa;
    return dr * dr + dg * dg + db * db + da * da <= limit;
  }

  void paint(int i) {
    rgba[i] = cr;
    rgba[i + 1] = cg;
    rgba[i + 2] = cb;
    rgba[i + 3] = ca;
  }

  // 按行扫描填充，和官网一样用一个访问标记避免重复。
  final seen = Uint8List(width * height);
  final stack = <int>[x, y];
  seen[y * width + x] = 1;
  while (stack.isNotEmpty) {
    final row = stack.removeLast();
    final col = stack.removeLast();
    final base = row * width;
    var left = col;
    while (left > 0 && seen[base + left - 1] == 0 && near((base + left - 1) * 4)) {
      seen[base + --left] = 1;
    }
    var right = col;
    while (right < width - 1 && seen[base + right + 1] == 0 && near((base + right + 1) * 4)) {
      seen[base + ++right] = 1;
    }
    for (var cx = left; cx <= right; cx++) {
      paint((base + cx) * 4);
      if (row > 0) {
        final i = (row - 1) * width + cx;
        if (seen[i] == 0 && near(i * 4)) {
          seen[i] = 1;
          stack
            ..add(cx)
            ..add(row - 1);
        }
      }
      if (row < height - 1) {
        final i = (row + 1) * width + cx;
        if (seen[i] == 0 && near(i * 4)) {
          seen[i] = 1;
          stack
            ..add(cx)
            ..add(row + 1);
        }
      }
    }
  }
  return true;
}

/// 官网「HSV 调整」：色相加 [hue] 度（-180–180），饱和度、明度各乘以 1 + 百分比 / 100。
/// 全透明的像素不动。返回新的一份数据。
Uint8List adjustHsv(Uint8List rgba, double hue, double saturation, double brightness) {
  final out = Uint8List.fromList(rgba);
  if (hue == 0 && saturation == 0 && brightness == 0) return out;
  final sk = 1 + saturation / 100, vk = 1 + brightness / 100;
  for (var i = 0; i < rgba.length; i += 4) {
    if (rgba[i + 3] == 0) continue;
    final r = rgba[i] / 255, g = rgba[i + 1] / 255, b = rgba[i + 2] / 255;
    final mx = max(r, max(g, b)), d = mx - min(r, min(g, b));
    var h = 0.0;
    if (d != 0) {
      if (mx == r) {
        h = ((g - b) / d + (g < b ? 6 : 0)) * 60;
      } else if (mx == g) {
        h = ((b - r) / d + 2) * 60;
      } else {
        h = ((r - g) / d + 4) * 60;
      }
    }
    final s = mx == 0 ? 0.0 : d / mx;
    final (nr, ng, nb) = hsvToRgb(h + hue, (s * sk).clamp(0, 1), (mx * vk).clamp(0, 1));
    out[i] = nr;
    out[i + 1] = ng;
    out[i + 2] = nb;
  }
  return out;
}

/// 色相（度）、饱和度、明度（0–1）→ 0–255 的 RGB。
(int, int, int) hsvToRgb(double h, double s, double v) {
  h = (h % 360 + 360) % 360;
  final c = v * s, x = c * (1 - ((h / 60) % 2 - 1).abs()), m = v - c;
  var r = 0.0, g = 0.0, b = 0.0;
  if (h < 60) {
    r = c;
    g = x;
  } else if (h < 120) {
    r = x;
    g = c;
  } else if (h < 180) {
    g = c;
    b = x;
  } else if (h < 240) {
    g = x;
    b = c;
  } else if (h < 300) {
    r = x;
    b = c;
  } else {
    r = c;
    b = x;
  }
  return (((r + m) * 255).round(), ((g + m) * 255).round(), ((b + m) * 255).round());
}

/// 「改画布大小」对话框里四边各挪多少（正数加宽、负数裁掉）。
typedef EdgeShift = ({int top, int left, int right, int bottom});

/// 官网「裁到最近的合法生成尺寸」：宽高各往下取到 [multiple] 的倍数，从两边平均裁。
EdgeShift cropToMultiple(int width, int height, int multiple) {
  final dw = (width ~/ multiple) * multiple - width;
  final dh = (height ~/ multiple) * multiple - height;
  return (
    left: (dw / 2).floor(),
    top: (dh / 2).floor(),
    right: (dw / 2).ceil(),
    bottom: (dh / 2).ceil(),
  );
}

/// 官网 [ ] 键改笔刷大小的步长：越大跳得越多。
double brushSizeStep(double size, {required bool up}) {
  if (up) {
    if (size < 5) return 5;
    if (size < 20) return size + 5;
    if (size < 50) return size + 10;
    if (size < 100) return size + 25;
    return size + 50;
  }
  if (size <= 5) return 1;
  if (size <= 20) return size - 5;
  if (size <= 50) return size - 10;
  if (size <= 100) return size - 25;
  return size - 50;
}

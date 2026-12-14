// 局部重绘蒙版，和官网一样按 8 像素一格：画布是 W × H 时蒙版是 (W/8) × (H/8) 格，
// 每格要么选中要么没选中。笔刷、橡皮、填充、聚焦区域都按格子算。
import 'dart:math';
import 'dart:typed_data';

import '../l10n/language.dart';

/// 格子坐标的矩形（含 [x]、[y]，宽高至少 1）。
typedef CellRect = ({int x, int y, int width, int height});

class MaskGrid {
  MaskGrid(this.width, this.height, [Uint8List? cells])
    : cells = cells ?? Uint8List(width * height) {
    if (this.cells.length != width * height) throw ArgumentError(tr.invalidGridSize);
  }

  /// 画布 [canvasWidth] × [canvasHeight] 像素对应的空蒙版。
  factory MaskGrid.forCanvas(int canvasWidth, int canvasHeight) =>
      MaskGrid(max(1, canvasWidth ~/ 8), max(1, canvasHeight ~/ 8));

  final int width;
  final int height;

  /// 每格 0 或 1，按行存。
  final Uint8List cells;

  bool get isEmpty => !cells.contains(1);
  bool get isNotEmpty => !isEmpty;

  bool at(int x, int y) => x >= 0 && y >= 0 && x < width && y < height && cells[y * width + x] != 0;

  void _set(int x, int y, bool on) {
    if (x < 0 || y < 0 || x >= width || y >= height) return;
    cells[y * width + x] = on ? 1 : 0;
  }

  MaskGrid copy() => MaskGrid(width, height, Uint8List.fromList(cells));

  /// 照官网的笔刷盖一个章：[size] 格的圆（或正方形），中心在 ([cx], [cy])。
  void stamp(double cx, double cy, double size, {bool square = false, bool erase = false}) {
    if (square) {
      final r = squareStamp(cx, cy, size);
      for (var y = r.y; y < r.y + r.height; y++) {
        for (var x = r.x; x < r.x + r.width; x++) {
          _set(x, y, !erase);
        }
      }
      return;
    }
    final x0 = cx.floor(), y0 = cy.floor();
    for (final (dx, dy) in discOffsets(discRadius(size))) {
      _set(x0 + dx, y0 + dy, !erase);
    }
  }

  /// 官网方形笔刷盖住的格子。
  static CellRect squareStamp(double cx, double cy, double size) {
    final n = max(1, size.round());
    return (x: (cx - size / 2).round(), y: (cy - size / 2).round(), width: n, height: n);
  }

  /// 官网圆形笔刷的半径（格）：大小的一半取整，至少 1（官网圆形笔刷最小是 2）。
  static int discRadius(double size) => max(1, (size / 2).round());

  static final _discs = <int, List<(int, int)>>{};

  /// 官网圆形笔刷盖住的格子，相对鼠标所在那一格：以那一格为中心、直径 2r+1 格的对称圆，
  /// 一格离中心最近或最远的那个角在半径以内就算（r = 1 时是 3×3，r = 2 时是 5×5 去掉四角）。
  static List<(int, int)> discOffsets(int r) => _discs[r] ??= () {
    final out = <(int, int)>{};
    for (var dy = 0; dy <= r; dy++) {
      for (var dx = 0; dx <= r; dx++) {
        final near = sqrt((dx - 0.5) * (dx - 0.5) + (dy - 0.5) * (dy - 0.5));
        final far = sqrt((dx + 0.5) * (dx + 0.5) + (dy + 0.5) * (dy + 0.5));
        if (min(near, far) <= r) out.addAll([(dx, dy), (-dx, dy), (dx, -dy), (-dx, -dy)]);
      }
    }
    return out.toList();
  }();

  /// 从 [from] 拖到 [to]：沿线每隔半个笔刷盖一个章。
  void line(
    double fx,
    double fy,
    double tx,
    double ty,
    double size, {
    bool square = false,
    bool erase = false,
  }) {
    final dx = tx - fx, dy = ty - fy;
    final steps = max(1, (sqrt(dx * dx + dy * dy) / max(1, size / 4)).ceil());
    for (var i = 1; i <= steps; i++) {
      final t = i / steps;
      stamp(fx + dx * t, fy + dy * t, size, square: square, erase: erase);
    }
  }

  /// 官网的蒙版填充：从 ([x], [y]) 开始把相连的没选中的格子都选上。点在已选中的格子上什么都不做。
  void fill(int x, int y) {
    if (x < 0 || y < 0 || x >= width || y >= height || at(x, y)) return;
    final stack = <int>[y * width + x];
    while (stack.isNotEmpty) {
      final i = stack.removeLast();
      if (cells[i] != 0) continue;
      cells[i] = 1;
      final cx = i % width, cy = i ~/ width;
      if (cx > 0) stack.add(i - 1);
      if (cx < width - 1) stack.add(i + 1);
      if (cy > 0) stack.add(i - width);
      if (cy < height - 1) stack.add(i + width);
    }
  }

  void clear() => cells.fillRange(0, cells.length, 0);

  /// 选中格子的外框；什么都没选时返回 null。
  CellRect? bounds() {
    var left = width, top = height, right = -1, bottom = -1;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (cells[y * width + x] == 0) continue;
        if (x < left) left = x;
        if (x > right) right = x;
        if (y < top) top = y;
        if (y > bottom) bottom = y;
      }
    }
    if (right < 0) return null;
    return (x: left, y: top, width: right - left + 1, height: bottom - top + 1);
  }

  /// 官网保存聚焦重绘时的处理：只留 [inner] 里面的格子；[inner] 里一格都没选时整块选上。
  /// [inner] 是空的（聚焦区域比两倍上下文还窄）时蒙版清空。
  void clipTo(CellRect? inner) {
    if (inner == null || inner.width <= 0 || inner.height <= 0) {
      clear();
      return;
    }
    var any = false;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final inside =
            x >= inner.x && x < inner.x + inner.width && y >= inner.y && y < inner.y + inner.height;
        if (!inside) {
          cells[y * width + x] = 0;
        } else if (cells[y * width + x] != 0) {
          any = true;
        }
      }
    }
    if (any) return;
    for (var y = max(0, inner.y); y < min(height, inner.y + inner.height); y++) {
      for (var x = max(0, inner.x); x < min(width, inner.x + inner.width); x++) {
        cells[y * width + x] = 1;
      }
    }
  }

  /// 换成 [w] × [h] 格（画布尺寸改了时），最近邻取样。
  MaskGrid resized(int w, int h) {
    if (w == width && h == height) return copy();
    final out = MaskGrid(w, h);
    for (var y = 0; y < h; y++) {
      final sy = min(height - 1, (y * height / h).floor());
      for (var x = 0; x < w; x++) {
        final sx = min(width - 1, (x * width / w).floor());
        out.cells[y * w + x] = cells[sy * width + sx];
      }
    }
    return out;
  }

  /// 官网拖画布边改大小：四边各加（正）或裁掉（负）多少格，原来的格子位置不变。
  /// [fillNew] 为真时照官网把新加出来的地方连同往里一格都选上（扩图）。
  MaskGrid shifted(int top, int left, int right, int bottom, {bool fillNew = false}) {
    final w = max(1, width + left + right), h = max(1, height + top + bottom);
    final out = MaskGrid(w, h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (at(x - left, y - top)) out.cells[y * w + x] = 1;
      }
    }
    if (!fillNew) return out;
    void fillRect(int x0, int y0, int x1, int y1) {
      for (var y = max(0, y0); y < min(h, y1); y++) {
        for (var x = max(0, x0); x < min(w, x1); x++) {
          out.cells[y * w + x] = 1;
        }
      }
    }

    // 原来的格子在新蒙版里占的范围。
    final int ox = max(0, left), oy = max(0, top);
    final int ow = min(w - ox, width - max(0, -left)), oh = min(h - oy, height - max(0, -top));
    if (left > 0) fillRect(0, 0, ox + 1, h);
    if (top > 0) fillRect(0, 0, w, oy + 1);
    if (right > 0) fillRect(ox + ow - 1, 0, w, h);
    if (bottom > 0) fillRect(0, oy + oh - 1, w, h);
    return out;
  }

  /// 取出 [r] 这一块（超出范围的部分当没选中）。
  MaskGrid crop(CellRect r) {
    final out = MaskGrid(r.width, r.height);
    for (var y = 0; y < r.height; y++) {
      for (var x = 0; x < r.width; x++) {
        if (at(r.x + x, r.y + y)) out.cells[y * r.width + x] = 1;
      }
    }
    return out;
  }

  /// 发给服务器的蒙版：(width×8) × (height×8) 的 RGBA，选中的格子整格白、其余黑。
  Uint8List toRgba() {
    final w = width * 8, h = height * 8;
    final out = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      final row = (y ~/ 8) * width;
      for (var x = 0; x < w; x++) {
        final v = cells[row + x ~/ 8] != 0 ? 255 : 0;
        final i = (y * w + x) * 4;
        out[i] = out[i + 1] = out[i + 2] = v;
        out[i + 3] = 255;
      }
    }
    return out;
  }
}

/// 聚焦区域按格子算的最大面积：官网限制在 768 × 768 像素以内。
const maxFocusCells = 589824 ~/ 64;

/// 聚焦区域往里缩「最小上下文范围」后剩下的部分（蒙版只能在这里面）。[context] 按像素算。
CellRect? focusInner(CellRect area, int context) {
  final c = context / 8;
  final x = (area.x + c).ceil(), y = (area.y + c).ceil();
  final r = (area.x + area.width - c).floor(), b = (area.y + area.height - c).floor();
  if (r <= x || b <= y) return null;
  return (x: x, y: y, width: r - x, height: b - y);
}

/// 官网聚焦重绘的画布尺寸：区域按原比例放大到约 1MP，宽高取 64 的倍数（已经够大就不放大）。
(int, int) focusTargetSize(int width, int height) {
  final area = width * height;
  if (area >= 0.8 * 1048576) return (width, height);
  final r = sqrt(1048576 / area);
  return ((width * r).floor() ~/ 64 * 64, (height * r).floor() ~/ 64 * 64);
}

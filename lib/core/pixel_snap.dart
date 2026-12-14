// 官网导演工具「Pixel Snap」（ドット絵お直し）：把 AI 画的、放大过又有点糊的像素画
// 还原成一格一格的真像素画。官网在浏览器里本地算（不花点数），这里照它的 CPU 算法逐步移植：
// 先按相邻像素的差找出网格间距的候选，再细找间距和起点，用动态规划定每条格线，
// 每格取中间部分的中值颜色，最后可选减色（八叉树 + Lab 空间合并）。
import 'dart:math' as math;
import 'dart:typed_data';

import '../l10n/language.dart';

/// 减色方式：关、自动（按色差合并到够少为止）、指定颜色数。
enum PixelSnapPalette { off, auto, custom }

class PixelSnapOptions {
  const PixelSnapOptions({
    this.palette = PixelSnapPalette.auto,
    this.colors = 64,
    this.avoidOverRefining = false,
  });

  final PixelSnapPalette palette;

  /// 「自定义」时的颜色数（官网 16–256，步长 16）。
  final int colors;

  /// 官网「Avoid Over-Refining」：开了就一直用检测到的像素大小，不试更细的。
  final bool avoidOverRefining;
}

class PixelSnapResult {
  PixelSnapResult({
    required this.rgb,
    required this.alpha,
    required this.width,
    required this.height,
    required this.pitchX,
    required this.pitchY,
    required this.paletteSize,
  });

  /// 每格一个像素的颜色，[width] × [height] × 3。
  final Uint8List rgb;

  /// 有透明时每格的不透明度；原图完全不透明时为空。
  final Uint8List? alpha;
  final int width;
  final int height;
  final double pitchX;
  final double pitchY;
  final int? paletteSize;
}

/// 工作 isolate 只传回失败原因，由显示错误的 isolate 选择语言。
enum PixelSnapException implements Exception {
  transparent,
  tooSmall,
  noGrid;

  String get message => switch (this) {
    transparent => tr.fullyTransparent,
    tooSmall => tr.imageTooSmall,
    noGrid => tr.pixelGridNotFound,
  };

  @override
  String toString() => message;
}

/// 官网 CPU 版最多算 400 万像素，再大先按最近邻缩小。
const pixelSnapMaxPixels = 4000000;

/// 对一张图做 Pixel Snap。[rgba] 是未预乘的 RGBA，[width] × [height]。
PixelSnapResult pixelSnap(Uint8List rgba, int width, int height, PixelSnapOptions options) {
  var w = width, h = height;
  var rgb = Float64List(w * h * 3);
  Uint8List? alpha = Uint8List(w * h);
  var hasAlpha = false, blank = true;
  for (var i = 0; i < w * h; i++) {
    final a = rgba[i * 4 + 3];
    alpha[i] = a;
    if (a < 255) hasAlpha = true;
    if (a != 0) {
      blank = false;
      rgb[i * 3] = rgba[i * 4].toDouble();
      rgb[i * 3 + 1] = rgba[i * 4 + 1].toDouble();
      rgb[i * 3 + 2] = rgba[i * 4 + 2].toDouble();
    }
  }
  if (blank) throw PixelSnapException.transparent;
  if (!hasAlpha) alpha = null;
  if (w * h > pixelSnapMaxPixels) {
    final s = math.sqrt(pixelSnapMaxPixels / (w * h));
    final nw = math.max(1, (w * s).floor()), nh = math.max(1, (h * s).floor());
    rgb = _nearest(rgb, h, w, nw, nh, 3) as Float64List;
    if (alpha != null) alpha = _nearest(alpha, h, w, nw, nh, 1) as Uint8List;
    w = nw;
    h = nh;
  }
  return _snap(
    rgb,
    h,
    w,
    colors: switch (options.palette) {
      PixelSnapPalette.off => 0,
      PixelSnapPalette.auto => -1,
      PixelSnapPalette.custom => options.colors,
    },
    autoTol: 6.5,
    maxDetail: options.avoidOverRefining ? null : 0.2,
    alpha: alpha,
  );
}

/// 结果放大回接近原图的倍数（官网「Upscale」开着时用）。
int pixelSnapUpscaleFactor(int originalWidth, int originalHeight, PixelSnapResult r) =>
    math.max(1, ((originalWidth / r.width + originalHeight / r.height) / 2).round());

TypedData _nearest(TypedData src, int h, int w, int nw, int nh, int ch) {
  final out = ch == 1 ? Uint8List(nw * nh) : Float64List(nw * nh * ch);
  final s = src as List<num>;
  final o = out as List<num>;
  for (var y = 0; y < nh; y++) {
    final sy = math.min(h - 1, y * h ~/ nh);
    for (var x = 0; x < nw; x++) {
      final sx = math.min(w - 1, x * w ~/ nw);
      final si = (sy * w + sx) * ch, oi = (y * nw + x) * ch;
      for (var c = 0; c < ch; c++) {
        o[oi + c] = s[si + c];
      }
    }
  }
  return out;
}

// ------------------------------------------------------------------ 小工具

final _f32 = Float32List(1);

/// JS 的 Math.fround。
double _fround(double v) {
  _f32[0] = v;
  return _f32[0];
}

/// 四舍六入五成双（官网的取整）。
int _roundEven(double e) {
  final t = e.floor();
  final r = e - t;
  if (r < 0.5) return t;
  if (r > 0.5) return t + 1;
  return t.isEven ? t : t + 1;
}

double _mod(double e, double t) {
  final r = e % t;
  return r < 0 ? r + t : r;
}

Float64List _linspace(double a, double b, int n) {
  final out = Float64List(n);
  if (n == 1) {
    out[0] = a;
    return out;
  }
  final step = (b - a) / (n - 1);
  for (var i = 0; i < n; i++) {
    out[i] = i * step + a;
  }
  out[n - 1] = b;
  return out;
}

double _percentile(List<double> e, double p) {
  final r = Float64List.fromList(e)..sort();
  final n = r.length;
  if (n == 0) return double.nan;
  if (n == 1) return r[0];
  final a = p / 100 * (n - 1);
  final l = a.floor(), o = a.ceil();
  return r[l] + (r[o] - r[l]) * (a - l);
}

/// 官网的分块求和（结果的舍入和它一致）。
double _sum(List<double> e, int t, int r) {
  if (r < 8) {
    var n = 0.0;
    for (var a = 0; a < r; a++) {
      n += e[t + a];
    }
    return n;
  }
  if (r <= 128) {
    var a = e[t], l = e[t + 1], o = e[t + 2], i = e[t + 3];
    var u = e[t + 4], s = e[t + 5], f = e[t + 6], c = e[t + 7];
    var n = 8;
    for (; n < r - r % 8; n += 8) {
      a += e[t + n];
      l += e[t + n + 1];
      o += e[t + n + 2];
      i += e[t + n + 3];
      u += e[t + n + 4];
      s += e[t + n + 5];
      f += e[t + n + 6];
      c += e[t + n + 7];
    }
    var h = a + l + (o + i) + (u + s + (f + c));
    for (; n < r; n++) {
      h += e[t + n];
    }
    return h;
  }
  var n = r ~/ 2;
  n -= n % 8;
  return _sum(e, t, n) + _sum(e, t + n, r - n);
}

Float64List _phases(int n) {
  final out = Float64List(n);
  for (var i = 0; i < n; i++) {
    out[i] = i / n;
  }
  return out;
}

int _argmin(Float32List e, int t, int r) {
  var n = 0;
  var a = e[t];
  for (var l = 1; l < r; l++) {
    final v = e[t + l];
    if (v < a) {
      a = v;
      n = l;
    }
  }
  return n;
}

// ------------------------------------------------------------- 格子范围

/// 一批格子的范围：B 个间距 × P 个起点 × K 格，每格 [lo, hi)，sel 标出参与计算的格子。
class _Ranges {
  _Ranges(this.lo, this.hi, this.sel, this.b, this.p, this.k);

  final Int32List lo;
  final Int32List hi;
  final Uint8List sel;
  final int b;
  final int p;
  final int k;
}

_Ranges _inner(double e, double t, List<double> pitches, List<List<double>> phases, int stride) {
  final l = pitches.length, o = phases[0].length;
  var minPitch = double.infinity;
  for (final p in pitches) {
    if (p < minPitch) minPitch = p;
  }
  final u = ((t - e) / minPitch).ceil() + 3;
  final lo = Int32List(l * o * u), hi = Int32List(l * o * u), sel = Uint8List(l * o * u);
  for (var i = 0; i < l; i++) {
    final pitch = pitches[i];
    final h = math.max(1.0, 0.27 * pitch);
    for (var r = 0; r < o; r++) {
      final g = e + _mod(phases[i][r], 1) * pitch - pitch;
      var d = -1;
      final m = (i * o + r) * u;
      for (var k = 0; k < u; k++) {
        final n = g + k * pitch;
        final inside = n >= e - 1e-9 && n + pitch <= t + 1e-9;
        var a = (n + h).floor(), b = (n + pitch - h).ceil();
        if (b - a < 2) {
          final c = (n + pitch / 2).floor();
          a = c - 1;
          b = c + 1;
        }
        lo[m + k] = a;
        hi[m + k] = b;
        var w = 0;
        if (inside && (d += 1) % stride == 0) w = 1;
        sel[m + k] = w;
      }
    }
  }
  return _Ranges(lo, hi, sel, l, o, u);
}

_Ranges _outer(double e, double t, List<double> pitches, List<double> phases, int stride) =>
    _inner(e, t, pitches, [
      for (final p in phases) [p],
    ], stride);

/// 官网的 JS 计算核：对每个间距和起点，算所有格子里颜色的标准差的平均（越小越像网格）。
class _Engine {
  _Engine(this.sat, this.w1);

  final Uint32List sat;
  final int w1;

  Float32List spread(_Ranges inner, _Ranges outer, bool innerIsCol) {
    final e = sat, r = w1, len = sat.length;
    final u = inner.b, s = inner.p, c = inner.k, m = outer.k;
    final w = Float32List(u * s);
    for (var t = 0; t < u; t++) {
      final n0 = t * m;
      var outerCount = 0;
      for (var q = 0; q < m; q++) {
        outerCount += outer.sel[n0 + q];
      }
      for (var p = 0; p < s; p++) {
        final b0 = (t * s + p) * c;
        var innerCount = 0;
        for (var q = 0; q < c; q++) {
          innerCount += inner.sel[b0 + q];
        }
        if (innerCount < 3 || outerCount < 3) {
          w[t * s + p] = 1e18;
          continue;
        }
        var acc = 0.0;
        for (var t2 = 0; t2 < m; t2++) {
          if (outer.sel[n0 + t2] == 0) continue;
          final oLo = outer.lo[n0 + t2], oHi = outer.hi[n0 + t2];
          for (var t3 = 0; t3 < c; t3++) {
            if (inner.sel[b0 + t3] == 0) continue;
            final iLo = inner.lo[b0 + t3], iHi = inner.hi[b0 + t3];
            final int r0, r1, c0, c1;
            if (innerIsCol) {
              r0 = oLo;
              r1 = oHi;
              c0 = iLo;
              c1 = iHi;
            } else {
              r0 = iLo;
              r1 = iHi;
              c0 = oLo;
              c1 = oHi;
            }
            final n = (r1 - r0) * (c1 - c0);
            final o11 = (r1 * r + c1) * 6, o10 = (r1 * r + c0) * 6;
            final o01 = (r0 * r + c1) * 6, o00 = (r0 * r + c0) * 6;
            // 官网 JS 读到范围外得到 undefined，算出来是 0；这里照样处理。
            final valid =
                o11 >= 0 &&
                o10 >= 0 &&
                o01 >= 0 &&
                o00 >= 0 &&
                o11 < len &&
                o10 < len &&
                o01 < len &&
                o00 < len;
            var sd = 0.0;
            for (var ch = 0; ch < 3; ch++) {
              final q3 = ch + 3;
              final s1 = valid
                  ? (e[o11 + ch] - e[o10 + ch] - e[o01 + ch] + e[o00 + ch]) & 0xFFFFFFFF
                  : 0;
              final s2 = valid
                  ? (e[o11 + q3] - e[o10 + q3] - e[o01 + q3] + e[o00 + q3]) & 0xFFFFFFFF
                  : 0;
              var v = n * s2 - s1 * s1;
              if (v < 0) v = 0;
              sd = _fround(
                sd + _fround(_fround(math.sqrt(_fround(v.toDouble()))) / _fround(n.toDouble())),
              );
            }
            acc = _fround(acc + _fround(sd / 3));
          }
        }
        w[t * s + p] = _fround(
          acc / _fround(_fround(outerCount.toDouble()) * _fround(innerCount.toDouble())),
        );
      }
    }
    return w;
  }

  Float32List rows(_Ranges inner, _Ranges outer) => spread(inner, outer, true);
  Float32List cols(_Ranges inner, _Ranges outer) => spread(inner, outer, false);
}

// --------------------------------------------------------------- 找网格

(Float64List, Float64List) _bestPhases(
  _Engine e,
  Float64List pitches,
  int width,
  int height,
  int phaseCount,
  int stride,
) {
  final o = pitches.length;
  final i = _phases(phaseCount);
  final u = List.filled(o, i as List<double>);
  final s = _outer(0, height.toDouble(), pitches, List.filled(o, 0.37), stride);
  final f = _inner(0, width.toDouble(), pitches, u, stride);
  final c = e.rows(f, s);
  final h = Float64List(o);
  for (var k = 0; k < o; k++) {
    h[k] = i[_argmin(c, k * phaseCount, phaseCount)];
  }
  final g = _outer(0, width.toDouble(), pitches, h, stride);
  final d = _inner(0, height.toDouble(), pitches, u, stride);
  final m = e.cols(d, g);
  final w = Float64List(o);
  for (var k = 0; k < o; k++) {
    w[k] = i[_argmin(m, k * phaseCount, phaseCount)];
  }
  return (h, w);
}

/// 对每个候选间距细扫：[spread, 间距, x 起点, y 起点]。
List<List<double>> _scan(
  _Engine e,
  List<double> t,
  int width,
  int height,
  int variants,
  int phaseCount,
  int stride,
  bool fine,
) {
  final u = t.length;
  final s = Float64List(u * variants);
  for (var k = 0; k < u; k++) {
    s.setAll(k * variants, _linspace(0.965 * t[k], 1.035 * t[k], variants));
  }
  final (f, c) = _bestPhases(e, s, width, height, phaseCount, stride);
  final h = fine ? const [-0.04, 0.0, 0.04] : const [0.0];
  final g = h.length;
  final d = u * variants * g;
  final m = Float64List(d), w = Float64List(d);
  final p = <List<double>>[];
  for (var k = 0; k < d; k++) {
    final t2 = k ~/ g;
    m[k] = s[t2];
    w[k] = c[t2] + h[k % g];
    p.add([for (final x in h) f[t2] + x]);
  }
  final y = e.rows(
    _inner(0, width.toDouble(), m, p, stride),
    _outer(0, height.toDouble(), m, w, stride),
  );
  final a = variants * g * g;
  final out = <List<double>>[];
  for (var k = 0; k < u; k++) {
    final r = k * a;
    var n = 0;
    var best = y[r];
    for (var q = 1; q < a; q++) {
      final v = y[r + q];
      if (v < best) {
        best = v;
        n = q;
      }
    }
    if (best >= 1e18) {
      out.add([1e18, t[k], 0, 0]);
      continue;
    }
    final l = r + n, o = l ~/ g, i = l % g, uu = o ~/ g, dd = o % g;
    out.add([best, s[uu], f[uu] + h[i], c[uu] + h[dd]]);
  }
  return out;
}

List<double> _selectPitch(_Engine e, int width, int height, List<double> n) {
  final l = _scan(e, n, width, height, 7, 10, 2, false);
  final o = l.map((x) => x[0]).reduce(math.min);
  final i = 1.35 * math.max(1.25 * o, o + 0.5);
  final u = <double>[
    for (var k = 0; k < n.length; k++)
      if (l[k][0] <= i) n[k],
  ];
  final order = [for (var k = 0; k < n.length; k++) (l[k][0], n[k])]
    ..sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  final s = [for (final x in order) x.$2];
  for (final x in s.take(4)) {
    if (!u.contains(x)) u.add(x);
  }
  var f = u;
  if (f.length > 12) {
    final rank = {for (var k = 0; k < s.length; k++) s[k]: k};
    f = [...f]..sort((a, b) => rank[a]!.compareTo(rank[b]!));
    f = f.sublist(0, 12);
  }
  f = [...f]..sort();
  final c = _scan(e, f, width, height, 15, 14, 1, true);
  final h = c.map((x) => x[0]).reduce(math.min);
  final g = math.max(1.25 * h, h + 0.5);
  List<double>? d;
  for (final x in c) {
    if (x[0] <= g && (d == null || x[1] > d[1])) d = x;
  }
  return d!;
}

/// 在间距附近细调，并按 [maxDetail] 试 1/2、1/3 的更细网格，误差明显更小才换。
List<double> _refine(
  _Engine e,
  Float64List rgb,
  Float64List colProfile,
  Float64List rowProfile,
  int width,
  int height,
  double pitch,
  double phaseX,
  double phaseY,
  double? maxDetail,
) {
  final m = [pitch];
  final w = <List<double>>[
    [phaseX, phaseY],
  ];
  if (maxDetail != null) {
    for (final k in const [2, 3]) {
      final t = pitch / k;
      if (t < 1.5) break;
      m.add(t);
    }
  }
  if (m.length > 1) {
    final (t, r) = _bestPhases(e, Float64List.fromList(m.sublist(1)), width, height, 14, 1);
    for (var k = 1; k < m.length; k++) {
      w.add([t[k - 1], r[k - 1]]);
    }
  }
  final c = m.length;
  final h = _phases(16);
  final g = Float64List(33 * c), d = Float64List(33 * c);
  final mx = Float64List(33 * c), wy = Float64List(33 * c);
  for (var k = 0; k < c; k++) {
    g.setAll(33 * k, _linspace(0.96 * m[k], 1.04 * m[k], 33));
    for (var t = 0; t < 33; t++) {
      final r = 33 * k + t;
      d[r] = m[k];
      mx[r] = w[k][0];
      wy[r] = w[k][1];
    }
  }
  final y = List.filled(33 * c, h as List<double>);
  final a = e.rows(_inner(0, width.toDouble(), g, y, 1), _outer(0, height.toDouble(), d, wy, 1));
  final x = e.cols(_inner(0, height.toDouble(), g, y, 1), _outer(0, width.toDouble(), d, mx, 1));
  (double, double) pick(Float32List s, int t, double phase) {
    final n = 33 * t * 16;
    var idx = 0;
    var best = s[n];
    for (var q = 1; q < 528; q++) {
      final v = s[n + q];
      if (v < best) {
        best = v;
        idx = q;
      }
    }
    return best >= 1e18 ? (m[t], phase) : (g[33 * t + idx ~/ 16], h[idx % 16]);
  }

  List<double>? grid;
  double? mae;
  for (var k = 0; k < c; k++) {
    final (px, fx) = pick(a, k, w[k][0]);
    final (py, fy) = pick(x, k, w[k][1]);
    final (xb, yb) = _cuts(
      colProfile,
      rowProfile,
      width,
      height,
      px,
      py,
      _mod(fx * px, px),
      _mod(fy * py, py),
    );
    final cells = _sample(rgb, xb, yb, width, 0.27, null).cells;
    final err = _mae(rgb, cells, xb, yb, width, height);
    // 第一个是检测到的间距；更细的要比它误差小 maxDetail 这么多才换。
    if (grid == null || err < mae! * (1 - maxDetail!)) {
      grid = [px, py, fx, fy];
      mae = err;
    }
  }
  return grid!;
}

double _mae(Float64List e, Float64List t, List<int> r, List<int> n, int a, int l) {
  final o = r.length - 1;
  var i = 0.0;
  for (var row = 0; row < n.length - 1; row++) {
    for (var u = n[row]; u < n[row + 1]; u++) {
      for (var col = 0; col < o; col++) {
        final s = (row * o + col) * 3;
        for (var x = r[col]; x < r[col + 1]; x++) {
          final p = (u * a + x) * 3;
          i += (t[s] - e[p]).abs() + (t[s + 1] - e[p + 1]).abs() + (t[s + 2] - e[p + 2]).abs();
        }
      }
    }
  }
  return i / (a * l * 3);
}

/// 格线位置：按相邻像素差的峰值用动态规划放线（官网默认不用死板的等距网格）。
(List<int>, List<int>) _cuts(
  Float64List colProfile,
  Float64List rowProfile,
  int width,
  int height,
  double pitchX,
  double pitchY,
  double phaseX,
  double phaseY,
) => (_dpCuts(colProfile, pitchX, 1.2, phaseX), _dpCuts(rowProfile, pitchY, 1.2, phaseY));

List<int> _dpCuts(Float64List e, double t, double lam, double? phase) {
  const a = 0.35, l = 0.6, o = 0.7, i = 1.35;
  // 高斯平滑（sigma 0.8）。
  const sigma = 0.8;
  final radius = math.max(1, (3 * sigma).truncate());
  final kernel = Float64List(2 * radius + 1);
  var ks = 0.0;
  for (var k = -radius, j = 0; k <= radius; k++, j++) {
    kernel[j] = math.exp(-0.5 * math.pow(k / sigma, 2));
    ks += kernel[j];
  }
  for (var j = 0; j < kernel.length; j++) {
    kernel[j] /= ks;
  }
  final len = e.length, kl = kernel.length, full = len + kl - 1;
  final conv = Float64List(full);
  for (var q = 0; q < full; q++) {
    var s = 0.0;
    final lo = math.max(0, q - (len - 1)), hi = math.min(kl - 1, q);
    for (var r = lo; r <= hi; r++) {
      s += kernel[r] * e[q - r];
    }
    conv[q] = s;
  }
  final off = (kl - 1) >> 1;
  var u = Float64List.sublistView(conv, off, off + len);
  final s = _percentile(u, 98) + 1e-9;
  final f = Float64List(len);
  for (var k = 0; k < len; k++) {
    f[k] = math.min(math.max(u[k] / s, 0), 1.5);
  }
  u = f;
  final c = len + 1;
  final h = Float64List(c + 1);
  for (var k = 1; k < c; k++) {
    h[k] = u[k - 1];
  }
  h[0] = l;
  h[c] = l;
  if (phase != null) {
    for (var k = 0; k <= c; k++) {
      final r = (_mod(k - phase + t / 2, t) - t / 2) / (t / 2);
      h[k] -= a * (r * r);
    }
  }
  final g = math.max(2, _roundEven(o * t));
  final d = math.max(g + 1, _roundEven(i * t));
  final m = Float64List(c + 1)..fillRange(0, c + 1, -1e18);
  final b = Int32List(c + 1)..fillRange(0, c + 1, -1);
  final start = math.min(c, d);
  for (var k = 0; k <= start; k++) {
    m[k] = h[k];
  }
  for (var k = g; k <= c; k++) {
    final from = math.max(0, k - d), to = k - g;
    var arg = -1;
    var best = -1e18;
    for (var q = from; q <= to; q++) {
      final gap = (k - q - t) / t;
      final v = m[q] - lam * (gap * gap) + h[k];
      if (v > best) {
        best = v;
        arg = q;
      }
    }
    if (best > m[k]) {
      m[k] = best;
      b[k] = arg;
    }
  }
  final x = math.max(0, c - d);
  var end = x;
  var top = m[x];
  for (var k = x + 1; k <= c; k++) {
    if (m[k] > top) {
      top = m[k];
      end = k;
    }
  }
  final v = <int>[];
  for (var k = end; k >= 0; k = b[k]) {
    v.add(k);
  }
  final cuts = v.reversed.toList();
  if (cuts.first != 0) cuts.insert(0, 0);
  if (cuts.last != c) cuts.add(c);
  return _trimEnds(cuts);
}

List<int> _trimEnds(List<int> v) {
  while (v.length > 2 && v[1] - v[0] < 2) {
    v.removeAt(1);
  }
  while (v.length > 2 && v[v.length - 1] - v[v.length - 2] < 2) {
    v.removeAt(v.length - 2);
  }
  return v;
}

// ------------------------------------------------------------ 每格取色

class _Cells {
  _Cells(this.cells, this.hc, this.wc, this.alpha);

  final Float64List cells;
  final int hc;
  final int wc;
  final Float64List? alpha;
}

double _median(Float64List e, int t) {
  final r = Float64List.sublistView(e, 0, t).toList()..sort();
  final n = t >> 1;
  return t.isOdd ? r[n] : (r[n - 1] + r[n]) / 2;
}

/// 每格去掉边上 [margin] 后取 RGB 的中值（透明像素不算）。
_Cells _sample(Float64List e, List<int> t, List<int> r, int n, double margin, Uint8List? alpha) {
  final o = r.length - 1, i = t.length - 1;
  final cells = Float64List(o * i * 3);
  final f = alpha != null ? Float64List(o * i) : null;
  var cap = 0;
  var hR = Float64List(0), hG = Float64List(0), hB = Float64List(0), hA = Float64List(0);
  for (var b = 0; b < o; b++) {
    final y0 = r[b], y1 = r[b + 1];
    final ay = _roundEven((y1 - y0) * margin);
    var x = y0 + ay, mm = y1 - ay;
    if (mm - x < 1) {
      x = y0;
      mm = y1;
    }
    for (var col = 0; col < i; col++) {
      final x0 = t[col], x1 = t[col + 1];
      final ax = _roundEven((x1 - x0) * margin);
      var ee = x0 + ax, ff = x1 - ax;
      if (ff - ee < 1) {
        ee = x0;
        ff = x1;
      }
      final v = (mm - x) * (ff - ee);
      if (v > cap) {
        cap = v;
        hR = Float64List(cap);
        hG = Float64List(cap);
        hB = Float64List(cap);
        hA = Float64List(cap);
      }
      var count = 0, all = 0;
      for (var yy = x; yy < mm; yy++) {
        var p = (yy * n + ee) * 3, a = yy * n + ee;
        for (var xx = ee; xx < ff; xx++) {
          final av = alpha != null ? alpha[a] : 255;
          if (alpha != null) hA[all] = av.toDouble();
          if (av > 0) {
            hR[count] = e[p];
            hG[count] = e[p + 1];
            hB[count] = e[p + 2];
            count++;
          }
          all++;
          p += 3;
          a++;
        }
      }
      final pIdx = (b * i + col) * 3;
      if (count > 0) {
        cells[pIdx] = _median(hR, count);
        cells[pIdx + 1] = _median(hG, count);
        cells[pIdx + 2] = _median(hB, count);
      }
      if (f != null) f[b * i + col] = _median(hA, v);
    }
  }
  return _Cells(cells, o, i, f);
}

// ------------------------------------------------------------ 找间距候选

List<double> _pitchCandidates(
  List<Float64List> profiles, {
  double minPitch = 3,
  double maxPitch = 24,
}) {
  final n = <double>[];
  for (final a in profiles) {
    final clipped = _clipProfile(a);
    final count = math.max(0, ((maxPitch - minPitch) / 0.02).ceil());
    final pitches = Float64List(count);
    if (count > 0) pitches[0] = minPitch;
    if (count > 1) pitches[1] = minPitch + 0.02;
    final step = minPitch + 0.02 - minPitch;
    for (var k = 2; k < count; k++) {
      pitches[k] = minPitch + k * step;
    }
    final scores = Float64List(count);
    for (var k = 0; k < count; k++) {
      scores[k] = _periodicity(clipped, pitches[k]);
    }
    final peaks = <(double, double)>[];
    for (var k = 0; k < count; k++) {
      var top = double.negativeInfinity;
      for (var q = math.max(0, k - 15); q < math.min(count, k + 16); q++) {
        if (scores[q] > top) top = scores[q];
      }
      if (scores[k] >= top && scores[k] > 1.12) peaks.add((scores[k], pitches[k]));
    }
    peaks.sort((x, y) => x.$1 != y.$1 ? y.$1.compareTo(x.$1) : y.$2.compareTo(x.$2));
    for (final p in peaks.take(8)) {
      n.add(p.$2);
    }
  }
  n.sort();
  final out = <double>[];
  for (final e in n) {
    var r = 1;
    while (e / r >= minPitch - 1e-9) {
      final t = e / r;
      if (out.every((x) => (t - x).abs() > 0.12)) out.add(t);
      r++;
    }
  }
  return out..sort();
}

Float64List _clipProfile(Float64List e) {
  var top = double.negativeInfinity;
  for (final v in e) {
    if (v > top) top = v;
  }
  final r = 0.02 * top + 1e-12;
  final above = [
    for (final v in e)
      if (v > r) v,
  ];
  final a = above.isNotEmpty ? _percentile(above, 60) : top;
  final out = Float64List(e.length);
  for (var k = 0; k < e.length; k++) {
    out[k] = math.min(e[k], a);
  }
  return out;
}

/// 按间距 [t] 把差值叠到一个周期里，看能量是不是集中在一个窄峰上。
double _periodicity(Float64List e, double t, {double r = 0.7, double n = 14}) {
  final a = e.length;
  final l = math.max(80, n * t).truncate();
  final o = math.max(8, _roundEven(t / 0.25));
  final i = t / o;
  final u = math.max(1, _roundEven(r / i));
  final s = (a - 1) ~/ l + 1;
  final f = Float64List(s * o);
  for (var k = 0; k < a; k++) {
    final win = k ~/ l;
    var bin = (_mod((k + 1).toDouble(), t) / i).floor();
    if (bin > o - 1) bin = o - 1;
    f[win * o + bin] += e[k];
  }
  final c = o + u;
  final h = Float64List(c + 1);
  final g = u * i / t;
  final d = Float64List(s), m = Float64List(s);
  var b = 0;
  for (var k = 0; k < s; k++) {
    final base = k * o;
    final total = _sum(f, base, o);
    if (total <= 1e-9) continue;
    h[0] = 0;
    for (var q = 0; q < c; q++) {
      h[q + 1] = h[q] + f[base + (q < o ? q : q - o)];
    }
    var peak = double.negativeInfinity;
    for (var q = 0; q < o; q++) {
      final v = h[q + u] - h[q];
      if (v > peak) peak = v;
    }
    d[b] = peak / total / g;
    m[b] = total;
    b++;
  }
  if (b == 0) return 0;
  final y = Float64List(b);
  for (var k = 0; k < b; k++) {
    y[k] = d[k] * m[k];
  }
  return _sum(y, 0, b) / _sum(m, 0, b);
}

// -------------------------------------------------------------- 主流程

PixelSnapResult _snap(
  Float64List rgb,
  int height,
  int width, {
  required int colors,
  required double autoTol,
  required double? maxDetail,
  Uint8List? alpha,
}) {
  if (width < 2 || height < 2) throw PixelSnapException.tooSmall;
  final colProfile = Float64List(width - 1), rowProfile = Float64List(height - 1);
  for (var y = 0; y < height; y++) {
    final base = y * width * 3;
    for (var x = 0; x < width - 1; x++) {
      final p = base + 3 * x, q = p + 3;
      colProfile[x] +=
          (rgb[q] - rgb[p]).abs() +
          (rgb[q + 1] - rgb[p + 1]).abs() +
          (rgb[q + 2] - rgb[p + 2]).abs();
    }
  }
  for (var y = 0; y < height - 1; y++) {
    final base = y * width * 3, next = base + 3 * width;
    var o = 0.0;
    for (var x = 0; x < width; x++) {
      final p = base + 3 * x, q = next + 3 * x;
      o +=
          (rgb[q] - rgb[p]).abs() +
          (rgb[q + 1] - rgb[p + 1]).abs() +
          (rgb[q + 2] - rgb[p + 2]).abs();
    }
    rowProfile[y] = o;
  }
  // 积分图：每格 RGB 的和与平方和（32 位回绕，和官网一样）。
  final w1 = width + 1;
  final sat = Uint32List((height + 1) * w1 * 6);
  for (var y = 1; y <= height; y++) {
    final t = (y - 1) * w1, o = y * w1;
    for (var x = 1; x <= width; x++) {
      final i = ((y - 1) * width + (x - 1)) * 3;
      final c = (o + x) * 6, h = (t + x) * 6, g = (o + x - 1) * 6, d = (t + x - 1) * 6;
      for (var ch = 0; ch < 3; ch++) {
        final v = rgb[i + ch].toInt();
        sat[c + ch] = (v + sat[h + ch] + sat[g + ch] - sat[d + ch]) & 0xFFFFFFFF;
        sat[c + ch + 3] =
            (v * v + sat[h + ch + 3] + sat[g + ch + 3] - sat[d + ch + 3]) & 0xFFFFFFFF;
      }
    }
  }
  final engine = _Engine(sat, w1);
  final candidates = _pitchCandidates([colProfile, rowProfile]);
  if (candidates.isEmpty) {
    throw PixelSnapException.noGrid;
  }
  final best = _selectPitch(engine, width, height, candidates);
  final grid = _refine(
    engine,
    rgb,
    colProfile,
    rowProfile,
    width,
    height,
    best[1],
    best[2],
    best[3],
    maxDetail,
  );
  final pitchX = grid[0], pitchY = grid[1];
  final (xb, yb) = _cuts(
    colProfile,
    rowProfile,
    width,
    height,
    pitchX,
    pitchY,
    _mod(grid[2] * pitchX, pitchX),
    _mod(grid[3] * pitchY, pitchY),
  );
  final sampled = _sample(rgb, xb, yb, width, 0.27, alpha);
  var cells = sampled.cells;
  int? paletteSize;
  final n = sampled.hc * sampled.wc;
  if (n > 0 && colors == -1) {
    (cells, paletteSize) = _treePalette(cells, n, 256, (d, _) => d > autoTol);
  } else if (n > 0 && colors > 0) {
    (cells, paletteSize) = _treePalette(
      cells,
      n,
      math.max(256, colors),
      (_, size) => size <= colors,
    );
  } else if (colors != 0) {
    paletteSize = 0;
  }
  return PixelSnapResult(
    rgb: _toBytes(cells),
    alpha: sampled.alpha == null ? null : _toBytes(sampled.alpha!),
    width: sampled.wc,
    height: sampled.hc,
    pitchX: pitchX,
    pitchY: pitchY,
    paletteSize: paletteSize,
  );
}

Uint8List _toBytes(Float64List e) {
  final out = Uint8List(e.length);
  for (var k = 0; k < e.length; k++) {
    out[k] = _roundEven(e[k]).clamp(0, 255);
  }
  return out;
}

// ---------------------------------------------------------------- 减色

List<double> _lab(double r, double g, double b) {
  double lin(double e) {
    e /= 255;
    return e <= 0.04045 ? e / 12.92 : math.pow((e + 0.055) / 1.055, 2.4).toDouble();
  }

  final a = lin(r), l = lin(g), o = lin(b);
  double f(double e) => e > 0.008856 ? math.pow(e, 1 / 3).toDouble() : 7.787 * e + 16 / 116;
  final u = f((0.4124 * a + 0.3576 * l + 0.1805 * o) / 0.95047);
  final s = f(0.2126 * a + 0.7152 * l + 0.0722 * o);
  final z = f((0.0193 * a + 0.1192 * l + 0.9505 * o) / 1.08883);
  return [116 * s - 16, 500 * (u - s), 200 * (s - z)];
}

class _Node {
  _Node(this.leaf);

  bool leaf;
  int count = 0;
  double r = 0, g = 0, b = 0;
  List<_Node?>? kids;
}

class _Color {
  _Color(this.r, this.g, this.b, this.count) : lab = _lab(r, g, b);

  double r, g, b;
  int count;
  List<double> lab;
}

List<_Color> _octree(Float64List e, int t, int maxLeaves) {
  final levels = List.generate(8, (_) => <_Node>[]);
  var leaves = 0;
  final root = _Node(false);
  void reduce() {
    var lv = 7;
    while (lv >= 0 && levels[lv].isEmpty) {
      lv--;
    }
    if (lv < 0) return;
    final list = levels[lv];
    var r = 0;
    for (var k = 1; k < list.length; k++) {
      if (list[k].count < list[r].count) r = k;
    }
    final node = list.removeAt(r);
    var merged = 0;
    for (final kid in node.kids!) {
      if (kid == null) continue;
      node.r += kid.r;
      node.g += kid.g;
      node.b += kid.b;
      node.count += kid.count;
      merged++;
    }
    node.kids = null;
    node.leaf = true;
    leaves += 1 - merged;
  }

  for (var u = 0; u < t; u++) {
    final r = _roundEven(e[3 * u]).clamp(0, 255);
    final g = _roundEven(e[3 * u + 1]).clamp(0, 255);
    final b = _roundEven(e[3 * u + 2]).clamp(0, 255);
    var c = root;
    var h = 0;
    while (!c.leaf && h < 8) {
      final bit = 7 - h;
      final idx = (r >> bit & 1) << 2 | (g >> bit & 1) << 1 | (b >> bit & 1);
      if (c.kids == null) {
        c.kids = List.filled(8, null);
        levels[h].add(c);
      }
      if (c.kids![idx] == null) {
        final isLeaf = h == 7;
        c.kids![idx] = _Node(isLeaf);
        if (isLeaf) leaves++;
      }
      c = c.kids![idx]!;
      h++;
    }
    c.count++;
    c.r += r;
    c.g += g;
    c.b += b;
    while (leaves > maxLeaves) {
      reduce();
    }
  }
  final out = <_Color>[];
  void walk(_Node n) {
    if (n.kids != null) {
      for (final k in n.kids!) {
        if (k != null) walk(k);
      }
    } else if (n.count > 0) {
      out.add(_Color(n.r / n.count, n.g / n.count, n.b / n.count, n.count));
    }
  }

  walk(root);
  return out;
}

/// 官网默认的「tree」减色：八叉树先压到 [maxLeaves] 色，再在 Lab 里反复合并最近的两色，
/// 直到 [stop]（最近距离、当前色数）说停。返回每格的新颜色和实际用到的色数。
(Float64List, int) _treePalette(
  Float64List e,
  int t,
  int maxLeaves,
  bool Function(double distance, int size) stop,
) {
  final a = _octree(e, t, maxLeaves);
  double weight(int c) => 1 + math.max(math.max(0, 1 - c / t / 0.02), 3 * math.max(0, 1 - c / 16));
  while (a.length > 1) {
    var bi = -1, bj = -1;
    var best = double.infinity;
    for (var i = 0; i < a.length; i++) {
      for (var j = i + 1; j < a.length; j++) {
        final x = a[i], y = a[j];
        final dl = x.lab[0] - y.lab[0], da = x.lab[1] - y.lab[1], db = x.lab[2] - y.lab[2];
        final d = math.sqrt(dl * dl + da * da + db * db) / weight(math.min(x.count, y.count));
        if (d < best) {
          best = d;
          bi = i;
          bj = j;
        }
      }
    }
    if (stop(best, a.length)) break;
    final o = a[bi], i = a[bj];
    final u = o.count + i.count;
    o.r = (o.r * o.count + i.r * i.count) / u;
    o.g = (o.g * o.count + i.g * i.count) / u;
    o.b = (o.b * o.count + i.b * i.count) / u;
    o.count = u;
    o.lab = _lab(o.r, o.g, o.b);
    a.removeAt(bj);
  }
  final out = Float64List(3 * t);
  final used = <int>{};
  for (var r = 0; r < t; r++) {
    final c = _lab(e[3 * r], e[3 * r + 1], e[3 * r + 2]);
    var n = 0;
    var best = double.infinity;
    for (var k = 0; k < a.length; k++) {
      final p = a[k].lab;
      final dl = c[0] - p[0], da = c[1] - p[1], db = c[2] - p[2];
      final d = dl * dl + da * da + db * db;
      if (d < best) {
        best = d;
        n = k;
      }
    }
    used.add(n);
    out[3 * r] = a[n].r;
    out[3 * r + 1] = a[n].g;
    out[3 * r + 2] = a[n].b;
  }
  return (out, used.length);
}

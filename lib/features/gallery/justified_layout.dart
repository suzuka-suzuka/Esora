/// 等高行排法（相册软件常用的那种）：同一行的图一样高、按原比例排，正好排满一行宽；
/// 最后一行排不满就按目标高度靠左放，不拉伸。
library;

/// 一行：从第 [start] 张开始，每张的宽度，这一行的高度。
class JustifiedRow {
  const JustifiedRow(this.start, this.widths, this.height);

  final int start;
  final List<double> widths;
  final double height;

  int get count => widths.length;
  int get end => start + widths.length;
}

/// 太宽或太窄的图按这个范围排，画的时候裁掉多的。
const double minThumbAspect = 0.4;
const double maxThumbAspect = 3.0;

double clampThumbAspect(double aspect) =>
    aspect.isFinite && aspect > 0 ? aspect.clamp(minThumbAspect, maxThumbAspect) : 1;

/// 按宽高比 [aspects] 排成行。[width] 是一行的宽度，[height] 是想要的行高，[gap] 是图之间的空隙。
///
/// 一行快满时，多放一张（行变矮）还是少放一张（行变高），看哪样离 [height] 近。
List<JustifiedRow> justifyRows(
  List<double> aspects, {
  required double width,
  required double height,
  required double gap,
}) {
  final rows = <JustifiedRow>[];
  if (aspects.isEmpty || width <= 0 || height <= 0) return rows;
  var start = 0;
  var sum = 0.0;

  void close(int end, double h, {bool fill = true}) {
    final widths = [for (var i = start; i < end; i++) clampThumbAspect(aspects[i]) * h];
    final n = widths.length;
    if (fill && n > 0) {
      // 浮点误差算到最后一张上，右边正好齐。
      var used = gap * (n - 1);
      for (var i = 0; i < n - 1; i++) {
        used += widths[i];
      }
      widths[n - 1] = width - used;
    }
    rows.add(JustifiedRow(start, widths, h));
    start = end;
    sum = 0;
  }

  for (var i = 0; i < aspects.length; i++) {
    final a = clampThumbAspect(aspects[i]);
    final n = i - start;
    if (n > 0) {
      final withThis = (width - gap * n) / (sum + a);
      if (withThis <= height) {
        final withoutThis = (width - gap * (n - 1)) / sum;
        if (withoutThis / height < height / withThis) {
          close(i, withoutThis);
        } else {
          close(i + 1, withThis);
          continue;
        }
      }
    }
    sum += a;
    // 一张就比一行宽：自己占一行，缩矮。
    if (i == start && a * height >= width) close(i + 1, width / a);
  }
  if (start < aspects.length) close(aspects.length, height, fill: false);
  return rows;
}

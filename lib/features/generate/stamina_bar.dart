import 'dart:math' show max, min;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../l10n/language.dart';

/// 生成页与手机参数页共用的 Opus 体力条。
class StaminaBar extends StatelessWidget {
  const StaminaBar({super.key, required this.percent, this.purchasedPercent = 0});

  final double percent;
  final double purchasedPercent;

  // 保留接口的精度，避免自动显示时把 4.9% 显示成 5%。
  static num _label(double value) => value == value.truncateToDouble() ? value.toInt() : value;

  @override
  Widget build(BuildContext context) {
    final regular = max(0.0, percent);
    final extra = max(0.0, purchasedPercent);
    final total = regular + extra;
    final scale = max(100.0, total);
    final geometry = (
      fill: total / scale,
      share: total > 0 ? regular / total : 0.0,
      step: 100 / scale,
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 5, 8, 7),
      decoration: BoxDecoration(
        color: Palette.inset,
        border: Border.all(color: Palette.border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DefaultTextStyle.merge(
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Palette.accent,
            ),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              runSpacing: 2,
              children: [
                Text(context.l10n.opusRemaining(_label(regular))),
                if (extra > 0) Text(context.l10n.extraUsage(_label(extra))),
              ],
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 6,
            child: TweenAnimationBuilder<_BarGeometry>(
              tween: _BarTween(end: geometry),
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 500),
              curve: Curves.easeInOut,
              builder: (context, value, _) =>
                  CustomPaint(painter: _StaminaPainter(value, max(1, (total / 100).ceil()))),
            ),
          ),
        ],
      ),
    );
  }
}

// 官网分别对总宽度、常规体力所占比例和每 100% 的间距做缓动。
typedef _BarGeometry = ({double fill, double share, double step});

class _BarTween extends Tween<_BarGeometry> {
  _BarTween({required super.end});

  @override
  _BarGeometry lerp(double t) => (
    fill: ui.lerpDouble(begin!.fill, end!.fill, t)!,
    share: ui.lerpDouble(begin!.share, end!.share, t)!,
    step: ui.lerpDouble(begin!.step, end!.step, t)!,
  );
}

class _StaminaPainter extends CustomPainter {
  const _StaminaPainter(this.geometry, this.segments);

  final _BarGeometry geometry;
  final int segments;

  @override
  void paint(Canvas canvas, Size size) {
    const radius = Radius.circular(3);
    final paint = Paint()..color = Palette.background;
    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & size, radius), paint);
    final width = size.width * geometry.fill;
    if (width <= 0) return;

    // 整条共用同一个分色点，只有每满 100% 的位置才有圆弧缺口。
    paint.shader = ui.Gradient.linear(
      Offset.zero,
      Offset(width, 0),
      const [Palette.accent, Palette.extraUsage],
      [geometry.share, geometry.share],
    );
    // 兼容异常大的服务端数值，避免绘制大量不足一个像素的分段。
    final step = max(1.0, size.width * geometry.step);
    for (var i = 0; i < segments; i++) {
      final left = i * step;
      if (left >= width) break;
      final right = i == segments - 1 ? width : min(width, left + step);
      final rect = Rect.fromLTRB(left, 0, right, size.height);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, radius), paint);
    }
  }

  @override
  bool shouldRepaint(_StaminaPainter old) => geometry != old.geometry || segments != old.segments;
}

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'palette.dart';

/// 程序图标（`assets/icon/esora_icon.svg`）的单色版：只留弯月、笔尖和两颗星，不要底块和渐变。
/// 笔尖的缝、气孔和笔尖跟弯月之间的一道缝是镂空的，放在深色底上能看出层次。
class EsoraLogo extends StatelessWidget {
  const EsoraLogo({super.key, this.size = 28, this.color});

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(painter: _EsoraLogoPainter(color ?? Palette.text)),
    );
  }
}

class _EsoraLogoPainter extends CustomPainter {
  const _EsoraLogoPainter(this.color);

  final Color color;

  /// 坐标照 SVG 的 512 × 512 画布，画的时候按外框缩放居中。
  static final Path _emblem = _buildEmblem();
  static final Rect _bounds = _emblem.getBounds();

  static Path _buildEmblem() {
    // 弯月：外圆半径 150、内圆半径 114，末端是一条斜线。
    final crescent = Path()
      ..moveTo(236.77, 110.09)
      ..arcToPoint(
        const Offset(348.07, 366.07),
        radius: const Radius.circular(150),
        largeArc: true,
        clockwise: false,
      )
      ..lineTo(308.47, 326.47)
      ..arcToPoint(const Offset(236.77, 110.09), radius: const Radius.circular(114), largeArc: true)
      ..close();

    // 笔尖：SVG 里在 translate(328.27, 346.27) rotate(-45) 的局部坐标下画，原点是弯月末端那条线的中点。
    final nib = Path()
      ..addRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(-2, -33, 22, 66), const Radius.circular(6.5)),
      )
      ..addPolygon(const [
        Offset(16, -27),
        Offset(48, -35),
        Offset(110, -1.8),
        Offset(16, -1.8),
      ], true)
      ..addPolygon(const [Offset(16, 27), Offset(48, 35), Offset(110, 1.8), Offset(16, 1.8)], true);
    // 镂空：笔尖中间的缝、气孔，弯月和笔箍之间一道缝（原图那里是一条暗色阴影）。
    final cuts = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTRB(54, -2.4, 114, 2.4),
          const Radius.circular(2.4),
        ),
      )
      ..addOval(Rect.fromCircle(center: const Offset(53, 0), radius: 9))
      ..addRect(const Rect.fromLTRB(-9, -40, -2, 40));
    final toCanvas = Matrix4.identity()
      ..translateByDouble(328.27, 346.27, 0, 1)
      ..rotateZ(-math.pi / 4);
    final m = toCanvas.storage;
    final body = Path.combine(
      PathOperation.difference,
      Path.combine(PathOperation.union, crescent, nib.transform(m)),
      cuts.transform(m),
    );

    // 弯月里的四角星，右上角一颗小的。
    Path star(double cx, double cy, double rx, double ry, double waistX, double waistY) => Path()
      ..moveTo(cx, cy - ry)
      ..quadraticBezierTo(cx + waistX, cy - waistY, cx + rx, cy)
      ..quadraticBezierTo(cx + waistX, cy + waistY, cx, cy + ry)
      ..quadraticBezierTo(cx - waistX, cy + waistY, cx - rx, cy)
      ..quadraticBezierTo(cx - waistX, cy - waistY, cx, cy - ry)
      ..close();

    return Path()
      ..addPath(body, Offset.zero)
      ..addPath(star(292, 204, 44, 50, 4.36, 4.95), Offset.zero)
      ..addPath(star(358, 148, 11, 13, 1.09, 1.29), Offset.zero);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final b = _bounds;
    final scale = math.min(size.width / b.width, size.height / b.height);
    canvas
      ..save()
      ..translate(size.width / 2, size.height / 2)
      ..scale(scale)
      ..translate(-b.center.dx, -b.center.dy)
      ..drawPath(_emblem, Paint()..color = color)
      ..restore();
  }

  @override
  bool shouldRepaint(_EsoraLogoPainter oldDelegate) => oldDelegate.color != color;
}

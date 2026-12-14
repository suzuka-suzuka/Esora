// 3D 图层的移动 / 旋转 / 缩放手柄（官网用 three.js 的 TransformControls，这里自己画在画面上）。
// 只做计算和绘制：给出把世界坐标换成屏幕坐标的函数，算手柄在哪、点到了哪个、拖动多少。
import 'dart:math' as math;
import 'dart:ui';

import 'package:vector_math/vector_math.dart';

import '../../../l10n/language.dart';

/// 官网的三种手柄：Move / Rotate / Scale。
enum TransformMode {
  translate,
  rotate,
  scale;

  String get label => switch (this) {
    TransformMode.translate => tr.move,
    TransformMode.rotate => tr.rotate,
    TransformMode.scale => tr.scale,
  };
}

/// 手柄的哪一部分：三根轴，或者中间（自由移动 / 等比缩放）。
enum GizmoAxis { x, y, z, center }

/// 拖手柄得到的变化（从按下时算起的总量）。
sealed class GizmoDelta {
  const GizmoDelta();
}

/// 世界坐标里移动多少。
class GizmoMove extends GizmoDelta {
  const GizmoMove(this.offset);

  final Vector3 offset;
}

/// 绕世界坐标的轴转多少（弧度）。
class GizmoTurn extends GizmoDelta {
  const GizmoTurn(this.axis, this.angle);

  final Vector3 axis;
  final double angle;
}

/// 沿物体自己的三根轴各缩放多少倍。
class GizmoResize extends GizmoDelta {
  const GizmoResize(this.factors);

  final Vector3 factors;
}

const gizmoColors = {
  GizmoAxis.x: Color(0xFFE5484D),
  GizmoAxis.y: Color(0xFF46A758),
  GizmoAxis.z: Color(0xFF3E63DD),
  GizmoAxis.center: Color(0xFFE8E8E8),
};
const gizmoActive = Color(0xFFFFD000);

/// 某一帧的手柄：在哪里、各轴朝屏幕哪个方向。
class Gizmo {
  Gizmo({
    required this.mode,
    required this.pivot,
    required this.project,
    required this.cameraRight,
    required this.cameraUp,
    Matrix3? localAxes,
    this.handleLength = 80,
  }) : localAxes = localAxes ?? Matrix3.identity() {
    _center = project(pivot);
    final c = _center;
    if (c == null) return;
    // 世界里一个单位在屏幕上多长（取相机右方向，避开透视里朝镜头的轴）。
    final probe = project(pivot + cameraRight * 0.01);
    _pixelsPerUnit = probe == null ? 0 : (probe - c).distance / 0.01;
    for (final axis in [GizmoAxis.x, GizmoAxis.y, GizmoAxis.z]) {
      final dir = axisVector(axis);
      final p = project(pivot + dir * 0.01);
      if (p == null) continue;
      final d = (p - c) / 0.01;
      // 每个世界单位在屏幕上沿这根轴走多少像素（朝着镜头的轴会很短）。
      _axisScreen[axis] = d;
    }
  }

  final TransformMode mode;
  final Vector3 pivot;
  final Offset? Function(Vector3 world) project;
  final Vector3 cameraRight;
  final Vector3 cameraUp;

  /// 缩放沿物体自己的轴（列向量），移动和旋转沿世界轴。
  final Matrix3 localAxes;
  final double handleLength;

  Offset? _center;
  double _pixelsPerUnit = 0;
  final _axisScreen = <GizmoAxis, Offset>{};

  Offset? get center => _center;
  bool get visible => _center != null && _pixelsPerUnit > 1e-6;

  Vector3 axisVector(GizmoAxis axis) {
    if (mode == TransformMode.scale) {
      return switch (axis) {
        GizmoAxis.x => localAxes.getColumn(0).normalized(),
        GizmoAxis.y => localAxes.getColumn(1).normalized(),
        GizmoAxis.z => localAxes.getColumn(2).normalized(),
        GizmoAxis.center => Vector3.zero(),
      };
    }
    return switch (axis) {
      GizmoAxis.x => Vector3(1, 0, 0),
      GizmoAxis.y => Vector3(0, 1, 0),
      GizmoAxis.z => Vector3(0, 0, 1),
      GizmoAxis.center => Vector3.zero(),
    };
  }

  /// 轴在屏幕上的单位方向；几乎正对镜头时返回 null。
  Offset? _screenDir(GizmoAxis axis) {
    final d = _axisScreen[axis];
    if (d == null || d.distance < _pixelsPerUnit * 0.15) return null;
    return d / d.distance;
  }

  /// 轴的末端（屏幕坐标）。
  Offset? axisEnd(GizmoAxis axis) {
    final c = _center, dir = _screenDir(axis);
    if (c == null || dir == null) return null;
    final shrink = (_axisScreen[axis]!.distance / _pixelsPerUnit).clamp(0.0, 1.0);
    return c + dir * handleLength * shrink;
  }

  /// 旋转环：世界半径取屏幕上约 [handleLength] 像素那么大。
  List<Offset> ring(GizmoAxis axis, {int segments = 64}) {
    if (!visible) return const [];
    final a = axisVector(axis);
    final u = (a.cross(a.x.abs() < 0.9 ? Vector3(1, 0, 0) : Vector3(0, 1, 0)))..normalize();
    final v = a.cross(u)..normalize();
    final r = handleLength / _pixelsPerUnit;
    final pts = <Offset>[];
    for (var i = 0; i <= segments; i++) {
      final t = i / segments * 2 * math.pi;
      final p = project(pivot + (u * math.cos(t) + v * math.sin(t)) * r);
      if (p != null) pts.add(p);
    }
    return pts;
  }

  /// 鼠标在 [p] 时点到了哪一部分。
  GizmoAxis? hit(Offset p, {double tolerance = 9}) {
    final c = _center;
    if (!visible || c == null) return null;
    if (mode != TransformMode.rotate && (p - c).distance <= tolerance + 3) return GizmoAxis.center;
    GizmoAxis? best;
    var bestDist = tolerance;
    for (final axis in [GizmoAxis.x, GizmoAxis.y, GizmoAxis.z]) {
      double d;
      if (mode == TransformMode.rotate) {
        d = _polylineDistance(p, ring(axis));
      } else {
        final end = axisEnd(axis);
        if (end == null) continue;
        d = _segmentDistance(p, c, end);
      }
      if (d <= bestDist) {
        bestDist = d;
        best = axis;
      }
    }
    return best;
  }

  /// 从 [start] 拖到 [now] 得到的变化。
  GizmoDelta drag(GizmoAxis axis, Offset start, Offset now) {
    final c = _center ?? start;
    final ppu = _pixelsPerUnit <= 1e-6 ? 1.0 : _pixelsPerUnit;
    switch (mode) {
      case TransformMode.translate:
        final d = now - start;
        if (axis == GizmoAxis.center) {
          return GizmoMove(cameraRight * (d.dx / ppu) + cameraUp * (-d.dy / ppu));
        }
        final s = _axisScreen[axis];
        if (s == null || s.distance < 1e-6) return GizmoMove(Vector3.zero());
        // 鼠标沿轴在屏幕上的投影，换成沿轴的世界距离。
        final along = (d.dx * s.dx + d.dy * s.dy) / (s.distance * s.distance);
        return GizmoMove(axisVector(axis) * along);
      case TransformMode.rotate:
        final a0 = math.atan2(start.dy - c.dy, start.dx - c.dx);
        final a1 = math.atan2(now.dy - c.dy, now.dx - c.dx);
        var screenAngle = a1 - a0;
        while (screenAngle > math.pi) {
          screenAngle -= 2 * math.pi;
        }
        while (screenAngle < -math.pi) {
          screenAngle += 2 * math.pi;
        }
        final axisVec = axisVector(axis);
        return GizmoTurn(axisVec, screenAngle * _turnSign(axisVec));
      case TransformMode.scale:
        final d = now - start;
        if (axis == GizmoAxis.center) {
          final f = math.max(0.01, 1 + (d.dx - d.dy) / (2 * handleLength));
          return GizmoResize(Vector3.all(f));
        }
        final s = _screenDir(axis);
        final along = s == null ? 0.0 : d.dx * s.dx + d.dy * s.dy;
        final f = math.max(0.01, 1 + along / handleLength);
        return GizmoResize(
          Vector3(
            axis == GizmoAxis.x ? f : 1,
            axis == GizmoAxis.y ? f : 1,
            axis == GizmoAxis.z ? f : 1,
          ),
        );
    }
  }

  /// 绕 [axis] 正着转时，屏幕上看是顺时针（+1）还是逆时针（-1）：直接投影试一下，不管左右手系。
  /// 注意 vector_math 的 `Quaternion.rotated` 和矩阵转的方向相反，这里用矩阵（和 Matrix4.compose 一致）。
  double _turnSign(Vector3 axis) {
    final c = _center;
    if (c == null || _pixelsPerUnit <= 1e-6) return 1;
    final u = (axis.cross(axis.x.abs() < 0.9 ? Vector3(1, 0, 0) : Vector3(0, 1, 0)))..normalize();
    final r = handleLength / _pixelsPerUnit;
    final q0 = pivot + u * r;
    final q1 =
        pivot + (Quaternion.axisAngle(axis, 0.05).asRotationMatrix().transform(u.clone())) * r;
    final p0 = project(q0), p1 = project(q1);
    if (p0 == null || p1 == null) return 1;
    final cross = (p0.dx - c.dx) * (p1.dy - c.dy) - (p0.dy - c.dy) * (p1.dx - c.dx);
    return cross >= 0 ? 1 : -1;
  }

  /// 画手柄；[active] 是正在拖或鼠标停着的那部分。
  void paint(Canvas canvas, {GizmoAxis? active}) {
    final c = _center;
    if (!visible || c == null) return;
    Paint stroke(GizmoAxis axis, double width) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..color = axis == active ? gizmoActive : gizmoColors[axis]!;
    final shadow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..color = const Color(0x66000000);
    switch (mode) {
      case TransformMode.rotate:
        for (final axis in [GizmoAxis.x, GizmoAxis.y, GizmoAxis.z]) {
          final pts = ring(axis);
          if (pts.length < 2) continue;
          final path = Path()..addPolygon(pts, false);
          canvas.drawPath(path, shadow);
          canvas.drawPath(path, stroke(axis, 2.5));
        }
      case TransformMode.translate || TransformMode.scale:
        for (final axis in [GizmoAxis.x, GizmoAxis.y, GizmoAxis.z]) {
          final end = axisEnd(axis);
          if (end == null) continue;
          canvas.drawLine(c, end, shadow);
          canvas.drawLine(c, end, stroke(axis, 2.5));
          final fill = Paint()..color = axis == active ? gizmoActive : gizmoColors[axis]!;
          if (mode == TransformMode.translate) {
            final dir = (end - c) / math.max((end - c).distance, 1e-6);
            final side = Offset(-dir.dy, dir.dx);
            canvas.drawPath(
              Path()
                ..moveTo(end.dx + dir.dx * 12, end.dy + dir.dy * 12)
                ..lineTo(end.dx + side.dx * 5, end.dy + side.dy * 5)
                ..lineTo(end.dx - side.dx * 5, end.dy - side.dy * 5)
                ..close(),
              fill,
            );
          } else {
            canvas.drawRect(Rect.fromCenter(center: end, width: 10, height: 10), fill);
          }
        }
        canvas.drawCircle(c, 6, Paint()..color = const Color(0x66000000));
        canvas.drawCircle(
          c,
          5,
          Paint()
            ..color = active == GizmoAxis.center ? gizmoActive : gizmoColors[GizmoAxis.center]!,
        );
    }
  }
}

double _segmentDistance(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 < 1e-9) return (p - a).distance;
  final t = (((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2).clamp(0.0, 1.0);
  return (p - (a + ab * t)).distance;
}

double _polylineDistance(Offset p, List<Offset> pts) {
  var best = double.infinity;
  for (var i = 0; i + 1 < pts.length; i++) {
    best = math.min(best, _segmentDistance(p, pts[i], pts[i + 1]));
  }
  return best;
}

import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../api/models.dart' show generationSizeFor, maxPixels;
import '../../app/palette.dart';
import '../../core/mask_grid.dart';
import '../../core/settings.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import 'canvas_editor.dart';
import 'generate_controller.dart';
import 'widgets.dart';

/// 打开局部重绘（画布的蒙版模式），点「保存并关闭」后把蒙版、聚焦区域和可能改过的图层交给 [controller]。
/// 蒙版按当前画布尺寸分格：画布 W × H 时是 (W/8) × (H/8) 格，和官网一样。
Future<bool> openInpaintEditor(BuildContext context, GenerateController controller) async {
  final base = controller.baseImage;
  if (base == null) return false;
  final p = controller.params;
  final result = await openCanvasMaskEditor(
    context,
    image: base.bytes,
    baseImageProvider: base.image,
    width: base.width,
    height: base.height,
    maskCanvasWidth: p.width,
    maskCanvasHeight: p.height,
    initialMask: base.mask,
    initialFocusArea: base.focusArea,
    canvasPrefs: controller.settings.canvasPrefs,
    maskPrefs: controller.settings.maskPrefs,
    onPrefsChanged: controller.settingsChanged,
  );
  // 编辑期间基础图被换掉的话，这次编辑就不用了。
  if (result != null && identical(controller.baseImage, base)) {
    if (result.imageBytes != null) {
      if (!await controller.setBaseImage(result.imageBytes!, keepCanvasSize: true)) return false;
    }
    // 拖画布边改过大小（扩图）：生成尺寸跟着改（官网也是），超过像素上限时等比缩到上限内。
    final w = result.mask.width * 8, h = result.mask.height * 8;
    if (w != p.width || h != p.height) {
      final (nw, nh) = w * h <= maxPixels ? (w, h) : generationSizeFor(w, h);
      controller.update((params) {
        params.width = nw;
        params.height = nh;
      });
    }
    controller.setMask(result.mask, focusArea: result.focusArea);
    return true;
  }
  return false;
}

/// 官网蒙版可选的 10 种颜色，默认第一种。
const maskColors = [
  Color.fromARGB(255, 100, 100, 200),
  Color.fromARGB(255, 230, 180, 60),
  Color.fromARGB(255, 200, 80, 180),
  Color.fromARGB(255, 60, 190, 190),
  Color.fromARGB(255, 220, 75, 75),
  Color.fromARGB(255, 75, 190, 90),
  Color.fromARGB(255, 180, 110, 220),
  Color.fromARGB(255, 220, 140, 60),
  Color.fromARGB(255, 70, 140, 210),
  Color.fromARGB(255, 180, 180, 70),
];

/// 把蒙版格子画在 [size] 大小的图片上：按设置的颜色、不透明度、花纹，可选描边；
/// 有聚焦区域时区域外调暗，框出区域和里面能涂的范围。
/// 只画看得见（在裁剪范围里）的格子，放大后图比屏幕大很多时也不会变慢。
class MaskPainter extends CustomPainter {
  MaskPainter(
    this.mask,
    this.prefs, {
    this.focusArea,
    this.inner,
    this.version = 0,
    this.devicePixelRatio = 1,
  });

  final MaskGrid mask;
  final MaskPrefs prefs;
  final CellRect? focusArea;
  final CellRect? inner;

  /// 蒙版内容变了就加一（格子是原地改的）。
  final int version;

  /// 花纹贴图按屏幕的实际像素画，高分屏上不糊。
  final double devicePixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    final cw = size.width / mask.width, ch = size.height / mask.height;
    Rect cellRect(CellRect r) => Rect.fromLTWH(r.x * cw, r.y * ch, r.width * cw, r.height * ch);
    final visible = canvas.getLocalClipBounds().intersect(Offset.zero & size);
    if (visible.isEmpty) return;
    // 看得见的格子范围（多算一格，描边在格子边上）。
    final x0 = max(0, (visible.left / cw).floor() - 1);
    final x1 = min(mask.width, (visible.right / cw).ceil() + 1);
    final y0 = max(0, (visible.top / ch).floor() - 1);
    final y1 = min(mask.height, (visible.bottom / ch).ceil() + 1);

    final area = focusArea;
    if (area != null) {
      final rect = cellRect(area);
      final outside = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(rect);
      canvas.drawPath(outside, Paint()..color = const Color(0x88000000));
    }

    // 选中的格子按行合并成矩形。
    final path = Path();
    for (var y = y0; y < y1; y++) {
      var x = x0;
      while (x < x1) {
        if (!mask.at(x, y)) {
          x++;
          continue;
        }
        final start = x;
        while (x < x1 && mask.at(x, y)) {
          x++;
        }
        path.addRect(Rect.fromLTWH(start * cw, y * ch, (x - start) * cw, ch));
      }
    }
    final color = maskColors[prefs.color.clamp(0, maskColors.length - 1)].withValues(
      alpha: prefs.opacity / 100,
    );
    canvas.save();
    canvas.clipPath(path);
    _paintPattern(canvas, visible, color, prefs.pattern, devicePixelRatio);
    canvas.restore();

    if (prefs.border) {
      final edges = Path();
      for (var y = y0; y <= y1; y++) {
        for (var x = x0; x <= x1; x++) {
          final here = mask.at(x, y);
          if (x < x1 && here != mask.at(x, y - 1)) {
            edges
              ..moveTo(x * cw, y * ch)
              ..lineTo((x + 1) * cw, y * ch);
          }
          if (y < y1 && here != mask.at(x - 1, y)) {
            edges
              ..moveTo(x * cw, y * ch)
              ..lineTo(x * cw, (y + 1) * ch);
          }
        }
      }
      canvas.drawPath(
        edges,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = maskColors[prefs.color.clamp(0, maskColors.length - 1)]
          ..strokeWidth = 1.5,
      );
    }

    if (area != null) {
      canvas.drawRect(
        cellRect(area),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = const Color(0xfff5f3c2),
      );
      final i = inner;
      if (i != null) {
        canvas.drawRect(
          cellRect(i),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = const Color(0xfff5f3c2).withValues(alpha: 0.5),
        );
      }
    }
  }

  /// 在 [area] 里铺花纹。纯色直接填；其他花纹先画一小块贴图再平铺，一次画完，不管图放多大。
  static void _paintPattern(
    Canvas canvas,
    Rect area,
    Color color,
    MaskPattern pattern,
    double dpr,
  ) {
    if (pattern == MaskPattern.solid) {
      canvas.drawRect(area, Paint()..color = color);
      return;
    }
    final (tile, size) = _patternTile(pattern, color, dpr);
    // 贴图边长取整过，按实际像素换回逻辑大小，花纹间距不变。
    final k = size / tile.width;
    canvas.drawRect(
      area,
      Paint()
        ..filterQuality = FilterQuality.low
        ..shader = ui.ImageShader(
          tile,
          ui.TileMode.repeated,
          ui.TileMode.repeated,
          Float64List.fromList([k, 0, 0, 0, 0, k, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]),
        ),
    );
  }

  static final _tiles = <String, (ui.Image, double)>{};

  /// 一块能无缝平铺的花纹贴图（逻辑像素边长，按 [dpr] 倍分辨率画）。
  static (ui.Image, double) _patternTile(MaskPattern pattern, Color color, double dpr) {
    final key = '${pattern.name}-${color.toARGB32()}-$dpr';
    final cached = _tiles[key];
    if (cached != null) return cached;
    if (_tiles.length > 24) _tiles.clear();
    const step = 10.0;
    final size = switch (pattern) {
      MaskPattern.stripes || MaskPattern.crosshatch => 2 * step,
      MaskPattern.checker => 2 * step,
      MaskPattern.hearts => 16.0,
      _ => step,
    };
    final recorder = ui.PictureRecorder();
    final c = Canvas(recorder)
      ..scale(dpr)
      ..clipRect(Rect.fromLTWH(0, 0, size, size));
    final paint = Paint()..color = color;
    switch (pattern) {
      case MaskPattern.solid:
        c.drawRect(Rect.fromLTWH(0, 0, size, size), paint);
      case MaskPattern.stripes || MaskPattern.crosshatch:
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3;
        // 45° 的线每 10 像素一条；多画几条盖住贴图边上，平铺起来是连着的。
        for (var d = -3 * step; d <= 3 * step; d += step) {
          c.drawLine(Offset(d - step, -step), Offset(d + 3 * step, 3 * step), paint);
          if (pattern == MaskPattern.crosshatch) {
            c.drawLine(Offset(d + 3 * step, -step), Offset(d - step, 3 * step), paint);
          }
        }
      case MaskPattern.dots:
        c.drawCircle(const Offset(step / 2, step / 2), 2.5, paint);
      case MaskPattern.grid:
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2;
        for (final v in [0.0, step]) {
          c
            ..drawLine(Offset(v, -1), Offset(v, step + 1), paint)
            ..drawLine(Offset(-1, v), Offset(step + 1, v), paint);
        }
      case MaskPattern.checker:
        c
          ..drawRect(const Rect.fromLTWH(0, 0, step, step), paint)
          ..drawRect(const Rect.fromLTWH(step, step, step, step), paint);
      case MaskPattern.hearts:
        c.drawPath(_heart(Offset(size / 2, size / 2), 5), paint);
    }
    final px = (size * dpr).round();
    final image = recorder.endRecording().toImageSync(px, px);
    return _tiles[key] = (image, size);
  }

  static Path _heart(Offset c, double r) => Path()
    ..moveTo(c.dx, c.dy + r)
    ..cubicTo(c.dx - r * 1.6, c.dy - r * 0.2, c.dx - r * 0.7, c.dy - r * 1.4, c.dx, c.dy - r * 0.5)
    ..cubicTo(c.dx + r * 0.7, c.dy - r * 1.4, c.dx + r * 1.6, c.dy - r * 0.2, c.dx, c.dy + r)
    ..close();

  @override
  bool shouldRepaint(MaskPainter old) => true;
}

/// 带蒙版的缩略图（左栏卡片和画布蒙版层缩略图共用）。
class MaskedThumbnail extends StatelessWidget {
  const MaskedThumbnail({super.key, required this.image, required this.prefs});

  final BaseImage image;
  final MaskPrefs prefs;

  @override
  Widget build(BuildContext context) {
    final mask = image.mask;
    return FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(
        width: image.width.toDouble(),
        height: image.height.toDouble(),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image(image: image.image, fit: BoxFit.fill),
            if (mask != null && mask.isNotEmpty)
              CustomPaint(
                painter: MaskPainter(
                  mask,
                  MaskPrefs(color: prefs.color, opacity: max(prefs.opacity, 60), border: false),
                  focusArea: image.focusArea,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 官网的「蒙版显示设置」：颜色、不透明度、描边、花纹。
class MaskDisplayButton extends StatelessWidget {
  const MaskDisplayButton({super.key, required this.prefs, required this.onChanged});

  final MaskPrefs prefs;
  final void Function(void Function(MaskPrefs p) change) onChanged;

  @override
  Widget build(BuildContext context) {
    final options = StatefulBuilder(
      builder: (context, setLocal) {
        void change(void Function(MaskPrefs p) f) {
          onChanged(f);
          setLocal(() {});
        }

        return Padding(
          padding: const EdgeInsets.all(12),
          child: SizedBox(
            width: 270,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(context.l10n.maskColor, style: TextStyle(fontSize: 13, color: Palette.muted)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final (i, color) in maskColors.indexed)
                      InkWell(
                        onTap: () => change((p) => p.color = i),
                        child: Container(
                          width: touchOnly ? 36 : 20,
                          height: touchOnly ? 36 : 20,
                          decoration: BoxDecoration(
                            color: color,
                            borderRadius: BorderRadius.circular(3),
                            border: Border.all(
                              color: prefs.color == i ? Palette.text : Colors.transparent,
                              width: 2,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                NumberSlider(
                  label: context.l10n.maskOpacity,
                  value: prefs.opacity.toDouble(),
                  min: 10,
                  max: 100,
                  step: 5,
                  onChanged: (v) => change((p) => p.opacity = v.round()),
                ),
                const SizedBox(height: 8),
                CheckRow(
                  label: context.l10n.outline,
                  value: prefs.border,
                  onChanged: (v) => change((p) => p.border = v),
                ),
                const SizedBox(height: 8),
                Text(
                  context.l10n.maskPattern,
                  style: TextStyle(fontSize: 13, color: Palette.muted),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final pattern in MaskPattern.values)
                      ChoiceChip(
                        label: Text(pattern.label, style: const TextStyle(fontSize: 12)),
                        selected: prefs.pattern == pattern,
                        onSelected: (_) => change((p) => p.pattern = pattern),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (touchOnly) {
      return FlatIconButton(
        icon: Icons.palette_outlined,
        tooltip: context.l10n.maskDisplaySettings,
        size: 44,
        onPressed: () => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          backgroundColor: Palette.panel,
          showDragHandle: true,
          builder: (context) => SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
              child: SingleChildScrollView(child: options),
            ),
          ),
        ),
      );
    }
    return MenuAnchor(
      consumeOutsideTap: true,
      menuChildren: [options],
      builder: (context, menu, _) => FlatIconButton(
        icon: Icons.palette_outlined,
        tooltip: context.l10n.maskDisplaySettings,
        size: 36,
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
      ),
    );
  }
}

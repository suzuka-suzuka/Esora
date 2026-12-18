import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pasteboard/pasteboard.dart';

import '../../app/palette.dart';
import '../../app/phone_layout.dart';
import '../../core/canvas_pixels.dart';
import '../../core/local_image.dart';
import '../../core/mask_grid.dart';
import '../../core/save_location.dart';
import '../../core/settings.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import 'canvas_document.dart';
import 'generate_controller.dart';
import 'import_flow.dart' show showMessage;
import 'inpaint_editor.dart';
import 'model3d/model3d_editor.dart';
import 'model3d/model3d_engine.dart' show Model3DEngine;
import 'model3d/model3d_panel.dart';
import 'model3d/model3d_state.dart';
import 'widgets.dart';

/// 拖进来的文件是不是 3D 模型（放进 3D 图层）。
bool _isModelFile(String name) =>
    RegExp(r'\.(vrm|glb|gltf|zip|pmx|pmd)$', caseSensitive: false).hasMatch(name);

/// 官网载入图片时最长边超过 2560 就缩小。
const _maxCanvasSide = 2560;

/// 「编辑图片」「从零开始画」：打开画布，保存后把结果设成基础图（官网也是这样，切到图生图）。
/// [image] 为空时是空白画布，大小用当前的生成尺寸。
Future<bool> editInCanvas(
  BuildContext context,
  GenerateController controller, {
  Uint8List? image,
}) async {
  final png = await openCanvasEditor(
    context,
    image: image,
    width: controller.params.width,
    height: controller.params.height,
    prefs: controller.settings.canvasPrefs,
    onPrefsChanged: controller.settingsChanged,
  );
  return png != null && await controller.setBaseImage(png);
}

/// 画布蒙版模式保存的结果：蒙版、聚焦区域，以及改过普通图层时重新合成的 PNG。
typedef CanvasMaskResult = ({MaskGrid mask, CellRect? focusArea, Uint8List? imageBytes});

/// 打开画布编辑器的蒙版模式（局部重绘）：支持在蒙版层涂蒙版/框聚焦区域，
/// 也能切到普通图层或新增图层画草图提示，点「保存并关闭」一并交回。
Future<CanvasMaskResult?> openCanvasMaskEditor(
  BuildContext context, {
  required Uint8List image,
  required ImageProvider baseImageProvider,
  required int width,
  required int height,
  required int maskCanvasWidth,
  required int maskCanvasHeight,
  MaskGrid? initialMask,
  CellRect? initialFocusArea,
  required CanvasPrefs canvasPrefs,
  required MaskPrefs maskPrefs,
  VoidCallback? onPrefsChanged,
}) {
  return Navigator.of(context).push<CanvasMaskResult>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => CanvasEditor(
        image: image,
        baseImageProvider: baseImageProvider,
        width: width,
        height: height,
        prefs: canvasPrefs,
        maskMode: true,
        maskCanvasWidth: maskCanvasWidth,
        maskCanvasHeight: maskCanvasHeight,
        initialMask: initialMask,
        initialFocusArea: initialFocusArea,
        maskPrefs: maskPrefs,
        onPrefsChanged: onPrefsChanged,
      ),
    ),
  );
}

/// 打开画布编辑器，点「保存并关闭」返回合成后的 PNG，关掉返回 null。
Future<Uint8List?> openCanvasEditor(
  BuildContext context, {
  Uint8List? image,
  required int width,
  required int height,
  required CanvasPrefs prefs,
  VoidCallback? onPrefsChanged,
}) {
  return Navigator.of(context).push<Uint8List>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => CanvasEditor(
        image: image,
        width: width,
        height: height,
        prefs: prefs,
        onPrefsChanged: onPrefsChanged,
      ),
    ),
  );
}

/// 解码图片，最长边超过 [limit] 时按比例缩小。
Future<ui.Image> _decode(Uint8List bytes, {int limit = _maxCanvasSide}) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final image = (await codec.getNextFrame()).image;
  final w = image.width, h = image.height;
  if (w <= limit && h <= limit) return image;
  final ratio = w / h;
  final (nw, nh) = ratio > 1 ? (limit, (limit / ratio).floor()) : ((limit * ratio).floor(), limit);
  return CanvasDocument.render(
    nw,
    nh,
    (c) => c.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Rect.fromLTWH(0, 0, nw.toDouble(), nh.toDouble()),
      Paint()..filterQuality = FilterQuality.high,
    ),
  );
}

/// 读出图的像素（RGBA，不预乘透明度，和网页 getImageData 一样）。
Future<Uint8List> readPixels(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
  return Uint8List.fromList(data!.buffer.asUint8List());
}

/// 把不预乘的 RGBA 像素变回图（引擎这里要的是预乘过的，先乘上透明度）。
Future<ui.Image> imageFromPixels(Uint8List rgba, int width, int height) {
  final premul = Uint8List.fromList(rgba);
  for (var i = 0; i < premul.length; i += 4) {
    final a = premul[i + 3];
    if (a == 255) continue;
    premul[i] = (premul[i] * a + 127) ~/ 255;
    premul[i + 1] = (premul[i + 1] * a + 127) ~/ 255;
    premul[i + 2] = (premul[i + 2] * a + 127) ~/ 255;
  }
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(premul, width, height, ui.PixelFormat.rgba8888, done.complete);
  return done.future;
}

Uint8List _hsvJob((Uint8List, double, double, double) a) => adjustHsv(a.$1, a.$2, a.$3, a.$4);

enum CanvasTool {
  draw('B', Icons.brush_outlined),
  erase('E', Icons.auto_fix_normal),
  fill('G', Icons.format_color_fill),
  select('S', Icons.highlight_alt),
  lasso('L', Icons.gesture),
  colorPicker('C', Icons.colorize_outlined),
  blur('R', Icons.blur_on),
  clone('J', Icons.control_point_duplicate);

  const CanvasTool(this.key, this.icon);

  String get label => switch (this) {
    CanvasTool.draw => tr.brush,
    CanvasTool.erase => tr.eraser,
    CanvasTool.fill => tr.fill,
    CanvasTool.select => tr.selection,
    CanvasTool.lasso => tr.lasso,
    CanvasTool.colorPicker => tr.eyedropper,
    CanvasTool.blur => tr.blur,
    CanvasTool.clone => tr.clone,
  };
  final String key;
  final IconData icon;

  /// 画笔、模糊、仿制共用一个大小，橡皮单独一个（官网的 sizeCategory）。
  bool get hasSize => this == draw || this == erase || this == blur || this == clone;

  /// 鼠标显示成笔刷大小的圆。
  bool get circleCursor => hasSize;
}

enum _MaskTool {
  draw('B', Icons.brush_outlined),
  erase('E', Icons.auto_fix_normal),
  fill('G', Icons.format_color_fill),
  focus('S', Icons.crop_free);

  const _MaskTool(this.key, this.icon);

  String get label => switch (this) {
    _MaskTool.draw => tr.brush,
    _MaskTool.erase => tr.eraser,
    _MaskTool.fill => tr.fill,
    _MaskTool.focus => tr.focusArea,
  };
  final String key;
  final IconData icon;
}

/// 蒙版模式统一撤销栈里的一步：涂蒙版、改图层，或拖边改画布大小（图层和蒙版一起变）。
enum _HistoryKind { mask, doc, resize }

/// 拖画布的哪条边或哪个角改大小（官网四边四角都能拖）。
enum _Edge {
  top(false, true, false, false, SystemMouseCursors.resizeUpDown),
  bottom(false, false, false, true, SystemMouseCursors.resizeUpDown),
  left(true, false, false, false, SystemMouseCursors.resizeLeftRight),
  right(false, false, true, false, SystemMouseCursors.resizeLeftRight),
  topLeft(true, true, false, false, SystemMouseCursors.resizeUpLeftDownRight),
  topRight(false, true, true, false, SystemMouseCursors.resizeUpRightDownLeft),
  bottomLeft(true, false, false, true, SystemMouseCursors.resizeUpRightDownLeft),
  bottomRight(false, false, true, true, SystemMouseCursors.resizeUpLeftDownRight);

  const _Edge(this.hasLeft, this.hasTop, this.hasRight, this.hasBottom, this.cursor);

  final bool hasLeft;
  final bool hasTop;
  final bool hasRight;
  final bool hasBottom;
  final MouseCursor cursor;

  bool get horizontal => hasLeft || hasRight;
  bool get vertical => hasTop || hasBottom;
}

/// 正在拖的边：从哪里按下，宽、高各变了多少（已经吸附过；蒙版模式按格，普通画布按像素）。
class _EdgeDrag {
  _EdgeDrag(this.edge, this.start);

  final _Edge edge;
  final Offset start;
  int dx = 0;
  int dy = 0;

  bool get changed => dx != 0 || dy != 0;

  /// 四边各变多少（正数是加宽）。
  EdgeShift get shift => (
    top: edge.hasTop ? dy : 0,
    left: edge.hasLeft ? dx : 0,
    right: edge.hasRight ? dx : 0,
    bottom: edge.hasBottom ? dy : 0,
  );
}

/// 笔画上的一个点：位置和这一点的粗细（压感会改）。
class _Pt {
  const _Pt(this.pos, this.size);

  final Offset pos;
  final double size;
}

/// 照官网画一笔：圆头连成线，柔边再加 0.15 倍大小的模糊，方头沿线盖方块。
/// [feather] 不为空时整笔都按这个模糊（模糊工具的羽化）。
void _paintBrush(Canvas c, List<_Pt> pts, BrushTip tip, Paint paint, {double? feather}) {
  if (pts.isEmpty) return;
  final soft = tip == BrushTip.softRound;
  MaskFilter? blurFor(double size) {
    final sigma = feather ?? (soft ? 0.15 * size : 0);
    return sigma > 0 ? MaskFilter.blur(BlurStyle.normal, sigma) : null;
  }

  paint
    ..isAntiAlias = true
    ..maskFilter = null;
  if (pts.length == 1) {
    final p = pts.first;
    paint.maskFilter = blurFor(p.size);
    paint.style = PaintingStyle.fill;
    if (tip == BrushTip.square) {
      c.drawRect(Rect.fromCenter(center: p.pos, width: p.size, height: p.size), paint);
    } else {
      c.drawCircle(p.pos, p.size / 2, paint);
    }
    return;
  }
  if (tip == BrushTip.square) {
    paint.style = PaintingStyle.fill;
    for (var i = 1; i < pts.length; i++) {
      final a = pts[i - 1], b = pts[i];
      final d = b.pos - a.pos;
      final steps = max(1, (d.distance / max(1, (a.size + b.size) / 2 * 0.25)).ceil());
      for (var s = 0; s <= steps; s++) {
        final t = s / steps;
        final size = a.size + (b.size - a.size) * t;
        c.drawRect(Rect.fromCenter(center: a.pos + d * t, width: size, height: size), paint);
      }
    }
    return;
  }
  paint
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final uniform = pts.every((p) => p.size == pts.first.size);
  if (uniform) {
    final size = pts.first.size;
    paint
      ..maskFilter = blurFor(size)
      ..strokeWidth = size;
    final path = Path()..moveTo(pts.first.pos.dx, pts.first.pos.dy);
    for (final p in pts.skip(1)) {
      path.lineTo(p.pos.dx, p.pos.dy);
    }
    c.drawPath(path, paint);
    return;
  }
  // 压感：每一段用两端的平均粗细。
  for (var i = 1; i < pts.length; i++) {
    final a = pts[i - 1], b = pts[i];
    final size = (a.size + b.size) / 2;
    paint
      ..strokeWidth = size
      ..maskFilter = blurFor(size);
    c.drawLine(a.pos, b.pos, paint);
  }
}

/// 正在画的一笔（画笔、橡皮）。
class _Stroke {
  _Stroke({required this.erase, required this.tip, required this.color});

  final bool erase;
  final BrushTip tip;
  final Color color;
  final points = <_Pt>[];

  /// 把这一笔画在 [layer] 上（[layer] 已经画在 [c] 上）。
  void paintOn(Canvas c, Rect bounds) {
    if (erase) {
      _paintBrush(c, points, tip, Paint()..blendMode = BlendMode.dstOut);
      return;
    }
    // 官网整笔按颜色的不透明度叠上去，笔画自己重叠的地方不会更深。
    c.saveLayer(bounds, Paint()..color = Color.fromRGBO(0, 0, 0, color.a));
    _paintBrush(c, points, tip, Paint()..color = color.withValues(alpha: 1));
    c.restore();
  }
}

/// 正在用模糊工具涂的一笔：笔画范围（边缘羽化）里换成模糊过的图。
class _BlurStroke {
  _BlurStroke(this.blurred, this.feather);

  final ui.Image blurred;
  final double feather;
  final points = <_Pt>[];

  void paintOn(Canvas c, Rect bounds) {
    c.saveLayer(bounds, Paint());
    // 官网羽化按按下时的大小算，整笔一样。
    _paintBrush(
      c,
      points,
      BrushTip.round,
      Paint()..color = const Color(0xFFFFFFFF),
      feather: feather,
    );
    c.drawImage(blurred, Offset.zero, Paint()..blendMode = BlendMode.srcIn);
    c.restore();
  }
}

/// 正在用仿制工具涂的一笔：把来源点附近的内容盖到笔画经过的圆里。
class _CloneStroke {
  _CloneStroke(this.snapshot, this.offset);

  final ui.Image snapshot;
  final Offset offset;
  final stamps = Path();
  Offset? last;
  double lastSize = 0;

  void stamp(Offset at, double size) {
    stamps.addOval(Rect.fromCircle(center: at, radius: size / 2));
  }

  /// 官网沿线每隔 1/4 个笔刷盖一次。
  void segment(Offset a, Offset b, double sa, double sb) {
    final d = b - a;
    final steps = max(1, (d.distance / max(1, (sa + sb) / 2 * 0.25)).ceil());
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      stamp(a + d * t, sa + (sb - sa) * t);
    }
  }

  void paintOn(Canvas c) {
    c.save();
    c.clipPath(stamps);
    c.drawImage(snapshot, offset, Paint());
    c.restore();
  }
}

/// 选区（矩形或套索）。拿起来以后内容变成 [floating]，可以挪、缩放、旋转。
class _Selection {
  _Selection(this.bounds, {this.path}) : pos = bounds.topLeft;

  /// 选中的范围（整数像素）。
  final Rect bounds;

  /// 套索的轮廓；矩形选区为空。
  final List<Offset>? path;

  /// 拿起来的内容（原位置已经清空）；还没动过时为空。
  ui.Image? floating;

  /// 内容左上角的位置，再绕它旋转 [rotation]（弧度）、缩放 [sx] × [sy]。
  Offset pos;
  double rotation = 0;
  double sx = 1;
  double sy = 1;

  double get w => bounds.width;
  double get h => bounds.height;

  Path? get clipPath {
    final p = path;
    if (p == null) return null;
    return Path()..addPolygon(p, true);
  }

  /// 内容坐标 → 画布坐标。
  Offset toCanvas(Offset local) {
    final x = local.dx * sx, y = local.dy * sy;
    final c = cos(rotation), s = sin(rotation);
    return pos + Offset(x * c - y * s, x * s + y * c);
  }

  /// 画布坐标 → 旋转后的框里的坐标（还没除以缩放）。
  Offset toFrame(Offset p) {
    final d = p - pos;
    final c = cos(rotation), s = sin(rotation);
    return Offset(d.dx * c + d.dy * s, -d.dx * s + d.dy * c);
  }

  bool contains(Offset p) {
    final f = toFrame(p);
    final fw = w * sx, fh = h * sy;
    return f.dx >= min(0, fw) && f.dx <= max(0, fw) && f.dy >= min(0, fh) && f.dy <= max(0, fh);
  }

  List<Offset> get corners => [
    toCanvas(Offset.zero),
    toCanvas(Offset(w, 0)),
    toCanvas(Offset(w, h)),
    toCanvas(Offset(0, h)),
  ];

  void paintContent(Canvas c, {double opacity = 1}) {
    final f = floating;
    if (f == null) return;
    c.save();
    c.translate(pos.dx, pos.dy);
    c.rotate(rotation);
    c.scale(sx, sy);
    // 官网落下时关掉平滑。
    c.drawImage(
      f,
      Offset.zero,
      Paint()
        ..filterQuality = FilterQuality.none
        ..color = Color.fromRGBO(0, 0, 0, opacity),
    );
    c.restore();
  }
}

/// 拖选区的哪个把手：缩放（hx、hy 是 -1 / 0 / 1）或旋转。
class _Handle {
  const _Handle(this.hx, this.hy, {this.rotate = false});

  final int hx;
  final int hy;
  final bool rotate;
}

/// 官网的画布：普通模式与蒙版模式（局部重绘）合一。
/// 普通模式：多图层，画笔、橡皮、填充、选区、套索、取色、模糊、仿制、HSV、改大小。
/// 蒙版模式：在普通图层之上增加蒙版层（8 像素一格涂蒙版、聚焦区域、蒙版显示设置），同时仍可编辑和新增普通图层。
class CanvasEditor extends StatefulWidget {
  const CanvasEditor({
    super.key,
    this.image,
    this.baseImageProvider,
    required this.width,
    required this.height,
    required this.prefs,
    this.maskMode = false,
    this.maskCanvasWidth,
    this.maskCanvasHeight,
    this.initialMask,
    this.initialFocusArea,
    this.maskPrefs,
    this.onPrefsChanged,
    this.model3dEngine,
  });

  /// 要编辑的图；为空时是 [width] × [height] 的空白画布。
  final Uint8List? image;

  /// 蒙版模式在解码普通图层前用来立刻显示底图，避免打开闪烁。
  final ImageProvider? baseImageProvider;
  final int width;
  final int height;
  final CanvasPrefs prefs;
  final bool maskMode;
  final int? maskCanvasWidth;
  final int? maskCanvasHeight;
  final MaskGrid? initialMask;
  final CellRect? initialFocusArea;
  final MaskPrefs? maskPrefs;
  final VoidCallback? onPrefsChanged;

  /// 3D 图层的渲染（测试里换成不碰显卡的）；不给就用 flutter_scene。
  final Model3DEngine Function()? model3dEngine;

  @override
  State<CanvasEditor> createState() => _CanvasEditorState();
}

class _CanvasEditorState extends State<CanvasEditor> {
  CanvasDocument? _doc;
  String? _loadError;
  final _focus = FocusNode(debugLabel: 'canvas');

  CanvasTool _tool = CanvasTool.draw;
  CanvasTool? _lastTool;
  Color _color = const Color(0xFF000000);

  // 蒙版模式状态。蒙版按生成尺寸 8 像素一格；拖画布边改大小时格子数跟着变。
  late MaskGrid _mask = _initMask();
  int get _maskCols => _mask.width;
  int get _maskRows => _mask.height;
  late CellRect? _focusArea = _initFocusArea();
  late final MaskPrefs _maskPrefs = widget.maskPrefs ?? MaskPrefs();
  late bool _editingMask = widget.maskMode;
  _MaskTool _maskTool = _MaskTool.draw;
  int _maskVersion = 0;
  bool _layersModified = false;
  final _historyUndo = <_HistoryKind>[];
  final _historyRedo = <_HistoryKind>[];
  final _maskUndo = <(MaskGrid, CellRect?)>[];
  final _maskRedo = <(MaskGrid, CellRect?)>[];
  // 单指落笔可以转为双指缩放。结束这一笔时才清除重做栈。
  (MaskGrid, CellRect?)? _maskBeforeGesture;
  Offset? _maskLast;
  bool _maskStroking = false;
  bool _maskSelecting = false;
  bool _maskMoving = false;
  Offset _maskMoveFrom = Offset.zero;
  Offset? _maskSelFrom;

  // 视图。
  double _zoom = 1;
  Offset _pan = Offset.zero;
  Size _viewport = Size.zero;
  Offset? _hover;
  bool _panning = false;

  // 拖画布边改大小（扩图）。
  _Edge? _edgeHover;
  _EdgeDrag? _edgeDrag;
  bool _resizingDoc = false;

  // 进行中的操作。
  Offset? _pendingFill;
  _Stroke? _stroke;
  _BlurStroke? _blur;
  _CloneStroke? _clone;
  Offset? _cloneSource;

  /// 仿制：下一次点画布设来源（「设来源」按钮；手机上没有 Alt，选了仿制工具就先进这一步）。
  bool _pickingCloneSource = false;
  _Selection? _selection;
  Offset? _selectFrom;
  Offset? _selectTo;
  List<Offset>? _lasso;
  bool _movingSelection = false;
  Offset _moveFrom = Offset.zero;
  _Handle? _dragHandle;
  bool _busy = false;
  double _pressure = 1;

  /// 画过或改过大小（官网：没碰过的空白画布拖进图片时按图片改画布大小）。
  bool _touched = false;

  // HSV 调整。
  bool _hsvOpen = false;
  double _hue = 0, _sat = 0, _bright = 0;
  Uint8List? _hsvSource;
  ui.Image? _hsvPreview;
  bool _hsvRunning = false;

  // 取色用的合成像素（按文档版本缓存）。
  (int, Uint8List)? _pixels;

  bool _dragging = false;

  // 3D 模型图层。
  late final Model3DEditor _m3d = Model3DEditor(
    engineFactory: widget.model3dEngine,
    onMessage: (text) {
      // 手机参数区已经显示了错误，避免提示条再盖住画笔和图层按钮。
      if (mounted && !(_narrow && _showTools && text == _m3d.error)) {
        showMessage(context, text);
      }
    },
  )..addListener(_m3dChanged);
  double _dpr = 1;

  CanvasPrefs get _prefs => widget.prefs;
  CanvasDocument get _d => _doc!;

  /// 正在编辑 3D 图层：画布上的鼠标和按键都交给它。
  bool get _is3D => !_editingMask && _m3d.active;

  View3D get _view3d => (origin: _origin, scale: _scale, canvas: Size(_w, _h));

  void _m3dChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _focus.dispose();
    _m3d.dispose();
    _doc?.dispose();
    super.dispose();
  }

  MaskGrid _initMask() {
    final cols = max(1, (widget.maskCanvasWidth ?? widget.width) ~/ 8);
    final rows = max(1, (widget.maskCanvasHeight ?? widget.height) ~/ 8);
    final old = widget.initialMask;
    if (old == null) return MaskGrid(cols, rows);
    return old.resized(cols, rows);
  }

  CellRect? _initFocusArea() {
    final old = widget.initialFocusArea;
    final grid = widget.initialMask;
    if (old == null || grid == null) return null;
    final sx = _maskCols / grid.width, sy = _maskRows / grid.height;
    return (
      x: (old.x * sx).round(),
      y: (old.y * sy).round(),
      width: max(1, (old.width * sx).round()),
      height: max(1, (old.height * sy).round()),
    );
  }

  void _onDocCommitted() {
    if (!widget.maskMode || _resizingDoc) return;
    _layersModified = true;
    _historyUndo.add(_HistoryKind.doc);
    _historyRedo.clear();
    _maskRedo.clear();
  }

  Future<void> _load() async {
    final bytes = widget.image;
    try {
      CanvasDocument doc;
      final cached = bytes == null ? null : CanvasCache.get(bytes);
      if (cached != null) {
        doc = CanvasDocument.fromSnapshot(cached);
      } else if (bytes != null) {
        final image = widget.maskMode && Platform.isWindows
            ? await LocalImageProvider(
                bytes: bytes,
                width: _maxCanvasSide,
                height: _maxCanvasSide,
              ).decodeImage()
            : await _decode(bytes);
        doc = CanvasDocument(image.width, image.height)..addLayer(image: image, save: false);
        doc.clearHistory();
      } else {
        doc = CanvasDocument(max(1, widget.width), max(1, widget.height))..addLayer(save: false);
        doc.clearHistory();
      }
      if (!mounted) return;
      doc.onCommitted = _onDocCommitted;
      _m3d.doc = doc;
      setState(() => _doc = doc..addListener(_docChanged));
      _m3d.documentChanged();
    } catch (e) {
      if (mounted) setState(() => _loadError = tr.imageLoadError(e));
    }
  }

  void _docChanged() {
    _m3d.documentChanged();
    if (mounted) setState(() {});
  }

  /// 官网图层面板的「Add 3D Model Layer」。
  void _add3DLayer() {
    if (_doc == null) return;
    _commitSelection();
    if (_editingMask) setState(() => _editingMask = false);
    _touched = true;
    _d.addLayer(model3d: Model3DLayer());
  }

  void _prefsChanged(void Function(CanvasPrefs p) change) {
    setState(() => change(_prefs));
    widget.onPrefsChanged?.call();
  }

  void _maskPrefsChanged(void Function(MaskPrefs p) change) {
    setState(() => change(_maskPrefs));
    widget.onPrefsChanged?.call();
  }

  void _setMaskBrush(double size) => _maskPrefsChanged((p) => p.brushSize = size.clamp(1, 200));

  void _setEditingMask(bool on) {
    if (!widget.maskMode || on == _editingMask) return;
    if (!on && _doc == null) return;
    _commitSelection();
    setState(() => _editingMask = on);
  }

  // ------------------------------------------------------------------ 视图

  bool get _ready => _doc != null || widget.maskMode;
  double get _w => (_doc?.width ?? widget.width).toDouble();
  double get _h => (_doc?.height ?? widget.height).toDouble();
  double get _fit =>
      _viewport.isEmpty ? 1 : min(_viewport.width / _w, _viewport.height / _h) * 0.86;
  double get _scale => _fit * _zoom;
  Offset _center(double scale) =>
      Offset((_viewport.width - _w * scale) / 2, (_viewport.height - _h * scale) / 2);
  Offset get _origin => _center(_scale) + _pan;

  Offset _toCanvas(Offset local) => (local - _origin) / _scale;
  Offset _toScreen(Offset p) => _origin + p * _scale;
  Offset _toMaskCell(Offset local) {
    final img = _toCanvas(local);
    return Offset(img.dx / _w * _maskCols, img.dy / _h * _maskRows);
  }

  CellRect? get _maskInner {
    final f = _focusArea;
    return f == null ? null : focusInner(f, _maskPrefs.contextArea);
  }

  void _resetView() => setState(() {
    _zoom = 1;
    _pan = Offset.zero;
  });

  // 触屏：两根手指按下时不画了，改成平移和缩放。
  final _touches = <int, Offset>{};
  double? _pinchDistance;
  Offset? _pinchFocal;
  double? _trackpadScale;

  void _startPinch() {
    final pts = _touches.values.take(2).toList();
    // 3D 图层上两指操作镜头（单指转镜头）。
    if (_is3D) _m3d.touchStart();
    // 第一根手指已经开始画的那笔不要了。
    _edgeDrag = null;
    _stroke = null;
    _blur = null;
    _clone = null;
    _pendingFill = null;
    _maskUp(cancel: true);
    _selectFrom = _selectTo = null;
    _lasso = null;
    _dragHandle = null;
    _movingSelection = false;
    _pinchFocal = (pts[0] + pts[1]) / 2;
    _pinchDistance = max((pts[0] - pts[1]).distance, 1);
    setState(() {});
  }

  void _updatePinch() {
    final pts = _touches.values.take(2).toList();
    final focal = (pts[0] + pts[1]) / 2;
    final dist = max((pts[0] - pts[1]).distance, 1.0);
    if (_is3D) {
      _m3d.touchMove(focal - _pinchFocal!, dist / _pinchDistance!, _view3d);
    } else {
      _scaleAround(_pinchFocal!, focal, dist / _pinchDistance!);
    }
    _pinchDistance = dist;
    _pinchFocal = focal;
  }

  /// 把 [from] 下面的那一点移到 [to]，同时缩放 [factor] 倍（范围同滚轮）。
  void _scaleAround(Offset from, Offset to, double factor) {
    final point = _toCanvas(from);
    final next = (_scale * factor).clamp(_fit * 0.25, 10.0);
    setState(() {
      _zoom = next / _fit;
      _pan = to - point * next - _center(next);
    });
  }

  /// 官网滚轮每格放大 1.1 倍或缩小到 0.9，范围是适应窗口的 1/4 到 10 倍实际大小。
  void _zoomAt(Offset focus, double dy) {
    final point = _toCanvas(focus);
    final next = (dy > 0 ? _scale * 0.9 : _scale * 1.1).clamp(_fit * 0.25, 10.0);
    setState(() {
      _zoom = next / _fit;
      _pan = focus - point * next - _center(next);
    });
  }

  // ------------------------------------------------------------------ 拖边改大小

  // 官网：画布四边、四角都能拖着改大小。普通画布按 8 像素吸附；局部重绘按 64 像素（8 格）吸附，
  // 新加出来的地方连同往里一格自动涂上蒙版，生成时就往外扩图。最小 64 像素，往里拖是裁掉。
  // 蒙版模式下下面的「单位」是蒙版格（生成尺寸的 8 像素），普通画布是像素。

  static const _edgeSnap = 8;
  int get _edgeMin => widget.maskMode ? 8 : 64;
  int get _unitsW => widget.maskMode ? _maskCols : _d.width;
  int get _unitsH => widget.maskMode ? _maskRows : _d.height;

  /// 一个单位在图层上是多少像素（蒙版模式下图层可能是原图大小，和生成尺寸不一样）。
  double get _unitX => widget.maskMode ? _w / _maskCols : 1;
  double get _unitY => widget.maskMode ? _h / _maskRows : 1;

  /// 生成尺寸下一个单位是多少像素。
  int get _unitPx => widget.maskMode ? 8 : 1;

  Rect get _canvasRect => Rect.fromLTWH(_origin.dx, _origin.dy, _w * _scale, _h * _scale);

  /// 官网边的把手 8 像素宽、角的把手 12 像素见方（屏幕像素，不跟着缩放）。
  static const _edgeBand = 8.0, _edgeCorner = 12.0;

  Rect _edgeHandleRect(_Edge e) {
    final r = _canvasRect;
    const b = _edgeBand / 2, c = _edgeCorner / 2;
    return switch (e) {
      _Edge.top => Rect.fromLTRB(r.left + c, r.top - b, r.right - c, r.top + b),
      _Edge.bottom => Rect.fromLTRB(r.left + c, r.bottom - b, r.right - c, r.bottom + b),
      _Edge.left => Rect.fromLTRB(r.left - b, r.top + c, r.left + b, r.bottom - c),
      _Edge.right => Rect.fromLTRB(r.right - b, r.top + c, r.right + b, r.bottom - c),
      _Edge.topLeft => Rect.fromCircle(center: r.topLeft, radius: c),
      _Edge.topRight => Rect.fromCircle(center: r.topRight, radius: c),
      _Edge.bottomLeft => Rect.fromCircle(center: r.bottomLeft, radius: c),
      _Edge.bottomRight => Rect.fromCircle(center: r.bottomRight, radius: c),
    };
  }

  /// [at] 在哪个把手上（角优先）。图层还没读好、忙着或开着 HSV 时没有。
  _Edge? _edgeAt(Offset at) {
    if (_doc == null || _busy || _hsvOpen) return null;
    // 选区的把手和画布的角叠在一起时让给选区。
    final s = _selection;
    if (s != null &&
        !_editingMask &&
        _handles(s).any((h) => (h.$2 - at).distance <= _handleRadius + 3)) {
      return null;
    }
    const order = [
      _Edge.topLeft,
      _Edge.topRight,
      _Edge.bottomLeft,
      _Edge.bottomRight,
      _Edge.top,
      _Edge.bottom,
      _Edge.left,
      _Edge.right,
    ];
    for (final e in order) {
      if (_edgeHandleRect(e).contains(at)) return e;
    }
    return null;
  }

  void _startEdgeDrag(_Edge edge, Offset at) {
    _commitSelection();
    setState(() {
      _edgeDrag = _EdgeDrag(edge, at);
      _edgeHover = edge;
    });
  }

  void _moveEdgeDrag(Offset at) {
    final d = _edgeDrag!;
    int snapped(double v) => (v / _edgeSnap).round() * _edgeSnap;
    setState(() {
      if (d.edge.horizontal) {
        var v = (at.dx - d.start.dx) / _scale / _unitX;
        if (d.edge.hasLeft) v = -v;
        d.dx = max(min(0, _edgeMin - _unitsW), snapped(v));
      }
      if (d.edge.vertical) {
        var v = (at.dy - d.start.dy) / _scale / _unitY;
        if (d.edge.hasTop) v = -v;
        d.dy = max(min(0, _edgeMin - _unitsH), snapped(v));
      }
    });
  }

  /// 松手时按拖出来的大小改画布；能撤销（有 3D 图层时和官网一样清空撤销）。
  void _endEdgeDrag(Offset at) {
    final d = _edgeDrag;
    if (d == null) return;
    setState(() => _edgeDrag = null);
    if (!d.changed || _doc == null) {
      setState(() => _edgeHover = _edgeAt(at));
      return;
    }
    final s = d.shift;
    final oldScale = _scale, oldOrigin = _origin;
    final unitX = _unitX, unitY = _unitY;
    final docShift = (
      top: (s.top * unitY).round(),
      left: (s.left * unitX).round(),
      right: (s.right * unitX).round(),
      bottom: (s.bottom * unitY).round(),
    );
    final has3D = _d.layers.any((l) => l.is3D);
    setState(() {
      _touched = true;
      if (widget.maskMode) {
        _maskUndo.add((_mask.copy(), _focusArea));
        _resizingDoc = true;
        try {
          _d.shiftEdges(docShift, undoable: true);
        } finally {
          _resizingDoc = false;
        }
        _mask = _mask.shifted(s.top, s.left, s.right, s.bottom, fillNew: true);
        final f = _focusArea;
        if (f != null) {
          final m = (_maskPrefs.contextArea / 8).ceil();
          final moved = (x: f.x + s.left, y: f.y + s.top, width: f.width, height: f.height);
          final fits =
              moved.x >= -m &&
              moved.y >= -m &&
              moved.x + moved.width <= _maskCols + m &&
              moved.y + moved.height <= _maskRows + m;
          _focusArea = fits ? moved : null;
        }
        _maskVersion++;
        _layersModified = true;
        _historyUndo.add(_HistoryKind.resize);
        _historyRedo.clear();
        _maskRedo.clear();
      } else {
        _d.shiftEdges(docShift, undoable: true);
      }
      // 原来的内容在屏幕上不动（官网也是）。
      _zoom = oldScale / _fit;
      _pan =
          oldOrigin - Offset(docShift.left * oldScale, docShift.top * oldScale) - _center(oldScale);
      _edgeHover = _edgeAt(at);
    });
    if (has3D) {
      _m3d.canvasResized();
      _d.clearHistory();
      if (widget.maskMode) {
        _historyUndo.clear();
        _historyRedo.clear();
        _maskUndo.clear();
        _maskRedo.clear();
      }
    }
  }

  /// 拖动中画布的新范围（屏幕坐标）；没拖动时为空。
  Rect? get _edgePreviewRect {
    final d = _edgeDrag;
    if (d == null || !d.changed) return null;
    final s = d.shift;
    final r = _canvasRect;
    final kx = _unitX * _scale, ky = _unitY * _scale;
    return Rect.fromLTRB(
      r.left - s.left * kx,
      r.top - s.top * ky,
      r.right + s.right * kx,
      r.bottom + s.bottom * ky,
    );
  }

  // ------------------------------------------------------------------ 工具

  double get _size => _tool == CanvasTool.erase ? _prefs.eraseSize : _prefs.drawSize;

  /// 笔刷在屏幕上的大小不跟着缩放变：设的大小是「适应窗口」时的大小，
  /// 放大看图时实际涂到的范围按比例变小，缩小时变大。
  double get _brushPx => max(1.0, _size / _zoom);

  /// 蒙版笔刷实际盖住的格数（同上，按缩放换算）。蒙版 8 像素一格，圆形笔刷小于 3 格
  /// 就只剩 3×3 的方块，所以放大后最多缩到 3 格（5×5 去掉四角，还是圆的），再放大就跟着变大；
  /// 自己设得比 3 小时按设的来。方形笔刷没有这个问题，照常缩到 1 格。
  double get _maskBrushCells {
    final size = _maskPrefs.brushSize;
    final floor = _maskPrefs.squareBrush ? 1.0 : min(size, 3.0);
    return max(floor, size / _zoom);
  }

  void _setSize(double v) {
    final size = v.clamp(1.0, 500.0);
    _prefsChanged((p) {
      if (_tool == CanvasTool.erase) {
        p.eraseSize = size;
      } else {
        p.drawSize = size;
      }
    });
  }

  void _switchTool(CanvasTool t) {
    if (t == _tool) return;
    _commitSelection();
    setState(() {
      if (_tool == CanvasTool.clone) {
        _cloneSource = null;
        _pickingCloneSource = false;
      }
      if (t == CanvasTool.clone && touchOnly) _pickingCloneSource = true;
      _lastTool = _tool;
      _tool = t;
    });
  }

  void _setColor(Color c) => setState(() => _color = c);

  /// 官网「C」：已经是取色时回到上一个工具。
  void _toggleColorPicker() {
    if (_tool == CanvasTool.colorPicker && _lastTool != null) {
      _switchTool(_lastTool!);
    } else {
      _switchTool(CanvasTool.colorPicker);
    }
  }

  double _pointerPressure(PointerEvent e) {
    final pen = e.kind == PointerDeviceKind.stylus || e.kind == PointerDeviceKind.invertedStylus;
    if (!_prefs.pressure || !pen) return 1;
    final p = e.pressureMax > 0 ? e.pressure / e.pressureMax : e.pressure;
    if (p > 0) _pressure = p;
    return _pressure;
  }

  Rect get _bounds => Rect.fromLTWH(0, 0, _w, _h);

  void _recordMask((MaskGrid, CellRect?) previous) {
    _maskUndo.add(previous);
    _historyUndo.add(_HistoryKind.mask);
    _maskRedo.clear();
    _historyRedo.clear();
  }

  void _clearMask() {
    if (_mask.isEmpty && _focusArea == null) return;
    setState(() {
      _recordMask((_mask.copy(), _focusArea));
      _mask.clear();
      _focusArea = null;
      _maskVersion++;
    });
  }

  CellRect _normalizedCells(Offset a, Offset b) {
    final x0 = min(a.dx, b.dx).round(), x1 = max(a.dx, b.dx).round();
    final y0 = min(a.dy, b.dy).round(), y1 = max(a.dy, b.dy).round();
    return (x: x0, y: y0, width: x1 - x0, height: y1 - y0);
  }

  void _maskDown(PointerDownEvent e) {
    final cell = _toMaskCell(e.localPosition);
    setState(() {
      _hover = e.localPosition;
      if (_maskTool == _MaskTool.fill && _mask.at(cell.dx.floor(), cell.dy.floor())) return;
      _maskBeforeGesture = (_mask.copy(), _focusArea);
      switch (_maskTool) {
        case _MaskTool.draw || _MaskTool.erase:
          _maskStroking = true;
          _maskLast = cell;
          _mask.stamp(
            cell.dx,
            cell.dy,
            _maskBrushCells,
            square: _maskPrefs.squareBrush,
            erase: _maskTool == _MaskTool.erase,
          );
          _maskVersion++;
        case _MaskTool.fill:
          _mask.fill(cell.dx.floor(), cell.dy.floor());
          _maskVersion++;
        case _MaskTool.focus:
          final f = _focusArea;
          if (f != null &&
              cell.dx >= f.x &&
              cell.dx <= f.x + f.width &&
              cell.dy >= f.y &&
              cell.dy <= f.y + f.height) {
            _maskMoving = true;
            _maskMoveFrom = cell;
          } else {
            _maskSelecting = true;
            _maskSelFrom = Offset(cell.dx.roundToDouble(), cell.dy.roundToDouble());
            _focusArea = null;
          }
      }
    });
  }

  void _maskMove(PointerMoveEvent e) {
    final cell = _toMaskCell(e.localPosition);
    if (_maskStroking) {
      final last = _maskLast!;
      setState(() {
        _mask.line(
          last.dx,
          last.dy,
          cell.dx,
          cell.dy,
          _maskBrushCells,
          square: _maskPrefs.squareBrush,
          erase: _maskTool == _MaskTool.erase,
        );
        _maskLast = cell;
        _maskVersion++;
      });
    } else if (_maskSelecting && _maskSelFrom != null) {
      final from = _maskSelFrom!;
      var to = Offset(
        cell.dx.clamp(0, _maskCols.toDouble()).roundToDouble(),
        cell.dy.clamp(0, _maskRows.toDouble()).roundToDouble(),
      );
      final area = (to.dx - from.dx).abs() * (to.dy - from.dy).abs();
      if (area > maxFocusCells) {
        final k = sqrt(maxFocusCells / area);
        to = from + (to - from) * k;
      }
      setState(() => _focusArea = _normalizedCells(from, to));
    } else if (_maskMoving && _focusArea != null) {
      final f = _focusArea!;
      final margin = _maskPrefs.contextArea / 8;
      final d = cell - _maskMoveFrom;
      final dx = d.dx.truncate(), dy = d.dy.truncate();
      if (dx == 0 && dy == 0) return;
      final nx = (f.x + dx).clamp((-margin).floor(), (_maskCols + margin - f.width).ceil());
      final ny = (f.y + dy).clamp((-margin).floor(), (_maskRows + margin - f.height).ceil());
      setState(() {
        _focusArea = (x: nx, y: ny, width: f.width, height: f.height);
        _maskMoveFrom = Offset(_maskMoveFrom.dx + dx, _maskMoveFrom.dy + dy);
      });
    } else {
      setState(() {});
    }
  }

  void _maskUp({bool cancel = false}) {
    final previous = _maskBeforeGesture;
    if (previous == null) return;
    _maskBeforeGesture = null;
    setState(() {
      if (cancel) {
        _mask = previous.$1;
        _focusArea = previous.$2;
        _maskVersion++;
      } else {
        if (_maskSelecting) {
          final f = _focusArea;
          if (f != null && (f.width < 4 || f.height < 4)) _focusArea = null;
        }
        _recordMask(previous);
      }
    });
    _maskStroking = false;
    _maskSelecting = false;
    _maskMoving = false;
    _maskLast = null;
    _maskSelFrom = null;
  }

  void _onDown(PointerDownEvent e) {
    if (!_ready || _busy || _hsvOpen) return;
    if (e.kind == PointerDeviceKind.touch) {
      _touches[e.pointer] = e.localPosition;
      if (_touches.length == 2) return _startPinch();
      if (_touches.length > 2) return;
    }
    _focus.requestFocus();
    if (e.buttons & kPrimaryButton != 0) {
      final edge = _edgeAt(e.localPosition);
      if (edge != null) {
        _startEdgeDrag(edge, e.localPosition);
        return;
      }
    }
    if (_is3D) {
      _m3d.pointerDown(e.localPosition, e.buttons, _view3d);
      return;
    }
    final panButton = widget.maskMode
        ? (kMiddleMouseButton | kSecondaryMouseButton)
        : kMiddleMouseButton;
    if (e.buttons & panButton != 0) {
      setState(() => _panning = true);
      return;
    }
    if (e.buttons & kPrimaryButton == 0) return;
    if (_editingMask) {
      _maskDown(e);
      return;
    }
    if (_doc == null) return;
    final p = _toCanvas(e.localPosition);
    final keys = HardwareKeyboard.instance;
    // 按住 Ctrl 点画布是取色，取完回到画笔（官网这样）。
    if (keys.isControlPressed && _tool != CanvasTool.colorPicker) {
      _switchTool(CanvasTool.colorPicker);
    }
    final size = _brushPx * _pointerPressure(e);
    switch (_tool) {
      case CanvasTool.draw || CanvasTool.erase:
        setState(() {
          _stroke = _Stroke(erase: _tool == CanvasTool.erase, tip: _prefs.brushTip, color: _color)
            ..points.add(_Pt(p, size));
        });
      case CanvasTool.fill:
        if (e.kind == PointerDeviceKind.touch) {
          _pendingFill = p;
        } else {
          _fill(p);
        }
      case CanvasTool.select || CanvasTool.lasso:
        _selectDown(e.localPosition, p);
      case CanvasTool.colorPicker:
        break;
      case CanvasTool.blur:
        final sigma = max(1.0, 0.3 * _prefs.blurIntensity);
        final layer = _d.current.image;
        final blurred = CanvasDocument.render(_d.width, _d.height, (c) {
          c.saveLayer(
            _bounds,
            Paint()
              ..imageFilter = ui.ImageFilter.blur(
                sigmaX: sigma,
                sigmaY: sigma,
                tileMode: TileMode.clamp,
              ),
          );
          c.drawImage(layer, Offset.zero, Paint());
          c.restore();
        });
        setState(() => _blur = _BlurStroke(blurred, 0.15 * _brushPx)..points.add(_Pt(p, size)));
      case CanvasTool.clone:
        if (keys.isAltPressed || _pickingCloneSource) {
          setState(() {
            _cloneSource = p;
            _pickingCloneSource = false;
          });
          return;
        }
        final source = _cloneSource;
        if (source == null) return;
        setState(() {
          _clone = _CloneStroke(_d.current.image, p - source)
            ..stamp(p, size)
            ..last = p
            ..lastSize = size;
        });
    }
  }

  void _onMove(PointerMoveEvent e) {
    if (_touches.containsKey(e.pointer)) {
      _touches[e.pointer] = e.localPosition;
      if (_pinchDistance != null) {
        if (_touches.length >= 2) _updatePinch();
        return;
      }
    }
    if (_edgeDrag != null) {
      _hover = e.localPosition;
      _moveEdgeDrag(e.localPosition);
      return;
    }
    if (_panning) {
      setState(() => _pan += e.delta);
      return;
    }
    _hover = e.localPosition;
    if (_is3D) {
      _m3d.pointerMove(e.localPosition, _view3d);
      return;
    }
    if (_editingMask) {
      _maskMove(e);
      return;
    }
    if (_doc == null) return;
    final p = _toCanvas(e.localPosition);
    final size = _brushPx * _pointerPressure(e);
    if (_stroke != null) {
      setState(() => _stroke!.points.add(_Pt(p, size)));
    } else if (_blur != null) {
      setState(() => _blur!.points.add(_Pt(p, size)));
    } else if (_clone != null) {
      final c = _clone!;
      setState(() {
        c.segment(c.last!, p, c.lastSize, size);
        c
          ..last = p
          ..lastSize = size;
      });
    } else if (_tool == CanvasTool.select || _tool == CanvasTool.lasso) {
      _selectMove(e.localPosition, p);
    } else {
      setState(() {});
    }
  }

  void _onUp(PointerEvent e) {
    if (_touches.remove(e.pointer) != null && _pinchDistance != null) {
      if (_touches.isEmpty) {
        _pinchDistance = _pinchFocal = null;
        if (_is3D) _m3d.touchEnd();
      }
      return;
    }
    if (_edgeDrag != null) {
      if (e is PointerCancelEvent) {
        setState(() => _edgeDrag = null);
      } else {
        _endEdgeDrag(e.localPosition);
      }
      return;
    }
    if (_panning) {
      setState(() => _panning = false);
      return;
    }
    if (_is3D) {
      _m3d.pointerUp(e.localPosition, _view3d);
      return;
    }
    if (_editingMask) {
      _maskUp(cancel: e is PointerCancelEvent);
      return;
    }
    if (_doc == null) return;
    final fill = _pendingFill;
    if (fill != null) {
      _pendingFill = null;
      if (e is PointerUpEvent) _fill(fill);
      return;
    }
    final p = _toCanvas(e.localPosition);
    final idx = _d.selected;
    final layer = _d.current;
    if (_stroke != null || _blur != null || _clone != null) _touched = true;
    final stroke = _stroke;
    if (stroke != null) {
      _stroke = null;
      final base = layer.image;
      _d.setLayerImage(
        idx,
        CanvasDocument.render(_d.width, _d.height, (c) {
          c.saveLayer(_bounds, Paint());
          c.drawImage(base, Offset.zero, Paint());
          stroke.paintOn(c, _bounds);
          c.restore();
        }),
      );
      return;
    }
    final blur = _blur;
    if (blur != null) {
      _blur = null;
      final base = layer.image;
      _d.setLayerImage(
        idx,
        CanvasDocument.render(_d.width, _d.height, (c) {
          c.drawImage(base, Offset.zero, Paint());
          blur.paintOn(c, _bounds);
        }),
      );
      return;
    }
    final clone = _clone;
    if (clone != null) {
      _clone = null;
      final base = layer.image;
      _d.setLayerImage(
        idx,
        CanvasDocument.render(_d.width, _d.height, (c) {
          c.drawImage(base, Offset.zero, Paint());
          clone.paintOn(c);
        }),
      );
      return;
    }
    switch (_tool) {
      case CanvasTool.select || CanvasTool.lasso:
        _selectUp();
      case CanvasTool.colorPicker:
        if (e is PointerUpEvent) _pick(p);
      default:
        break;
    }
  }

  // ------------------------------------------------------------------ 填充、取色

  Future<void> _fill(Offset p) async {
    final idx = _d.selected;
    final image = _d.current.image;
    final x = p.dx.floor(), y = p.dy.floor();
    if (x < 0 || y < 0 || x >= image.width || y >= image.height) return;
    setState(() => _busy = true);
    try {
      final px = await readPixels(image);
      final c = _color;
      final changed = floodFill(px, image.width, image.height, x, y, (
        (c.r * 255).round(),
        (c.g * 255).round(),
        (c.b * 255).round(),
        (c.a * 255).round(),
      ), _prefs.fillTolerance);
      if (changed && mounted && identical(_d.layers[idx].image, image)) {
        _touched = true;
        _d.setLayerImage(idx, await imageFromPixels(px, image.width, image.height));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 官网取色：所有图层叠起来那一点的颜色（不透明），取完换回画笔。
  Future<void> _pick(Offset p) async {
    final x = p.dx.floor(), y = p.dy.floor();
    if (x < 0 || y < 0 || x >= _d.width || y >= _d.height) return;
    var cached = _pixels;
    if (cached == null || cached.$1 != _d.version) {
      cached = (_d.version, await readPixels(_d.composite()));
      _pixels = cached;
    }
    if (!mounted) return;
    final i = (y * _d.width + x) * 4;
    final px = cached.$2;
    setState(() => _color = Color.fromARGB(255, px[i], px[i + 1], px[i + 2]));
    // 官网取色后切到第一个工具（画笔）。
    _switchTool(CanvasTool.draw);
  }

  // ------------------------------------------------------------------ 选区

  static const _handleRadius = 6.0;

  /// 屏幕上的把手位置：四角、四边中点，上边再往外一点是旋转把手。
  List<(_Handle, Offset)> _handles(_Selection s) {
    final list = <(_Handle, Offset)>[];
    for (final hy in [-1, 0, 1]) {
      for (final hx in [-1, 0, 1]) {
        if (hx == 0 && hy == 0) continue;
        final local = Offset((hx + 1) / 2 * s.w, (hy + 1) / 2 * s.h);
        list.add((_Handle(hx, hy), _toScreen(s.toCanvas(local))));
      }
    }
    final top = _toScreen(s.toCanvas(Offset(s.w / 2, 0)));
    final mid = _toScreen(s.toCanvas(Offset(s.w / 2, s.h / 2)));
    final away = top - mid;
    final dir = away.distance == 0 ? const Offset(0, -1) : away / away.distance;
    // y 方向缩放成负数（翻过来）时，把手跟着翻到另一边。
    list.add((const _Handle(0, -1, rotate: true), top + dir * 22));
    return list;
  }

  void _selectDown(Offset screen, Offset p) {
    final s = _selection;
    if (s != null) {
      for (final (handle, at) in _handles(s)) {
        if ((at - screen).distance <= _handleRadius + 3) {
          _capture(s);
          setState(() => _dragHandle = handle);
          return;
        }
      }
      if (s.contains(p)) {
        _capture(s);
        setState(() {
          _movingSelection = true;
          _moveFrom = p;
        });
        return;
      }
      _commitSelection();
    }
    setState(() {
      if (_tool == CanvasTool.lasso) {
        _lasso = [_clampToCanvas(p)];
      } else {
        _selectFrom = p;
        _selectTo = p;
      }
    });
  }

  Offset _clampToCanvas(Offset p) => Offset(p.dx.clamp(0, _w), p.dy.clamp(0, _h));

  void _selectMove(Offset screen, Offset p) {
    final s = _selection;
    if (_movingSelection && s != null) {
      setState(() {
        s.pos += p - _moveFrom;
        _moveFrom = p;
      });
    } else if (_dragHandle != null && s != null) {
      setState(() => _dragTo(s, _dragHandle!, p));
    } else if (_lasso != null) {
      setState(() => _lasso!.add(_clampToCanvas(p)));
    } else if (_selectFrom != null) {
      setState(() => _selectTo = p);
    } else {
      setState(() {});
    }
  }

  /// 拖把手：缩放时对边不动；Shift 按住时四角等比缩放；旋转绕中心，Shift 按 15° 吸附。
  void _dragTo(_Selection s, _Handle h, Offset p) {
    final fw = s.w * s.sx, fh = s.h * s.sy;
    if (h.rotate) {
      final center = s.toCanvas(Offset(s.w / 2, s.h / 2));
      var angle = atan2(p.dy - center.dy, p.dx - center.dx) + pi / 2;
      if (HardwareKeyboard.instance.isShiftPressed) {
        const step = pi / 12;
        angle = (angle / step).round() * step;
      }
      s.rotation = angle;
      final c = cos(angle), sn = sin(angle);
      final half = Offset(fw / 2, fh / 2);
      s.pos = center - Offset(half.dx * c - half.dy * sn, half.dx * sn + half.dy * c);
      return;
    }
    final q = s.toFrame(p);
    var left = 0.0, top = 0.0, right = fw, bottom = fh;
    const minSize = 1.0;
    if (h.hx < 0) left = min(q.dx, right - minSize);
    if (h.hx > 0) right = max(q.dx, left + minSize);
    if (h.hy < 0) top = min(q.dy, bottom - minSize);
    if (h.hy > 0) bottom = max(q.dy, top + minSize);
    if (h.hx != 0 && h.hy != 0 && HardwareKeyboard.instance.isShiftPressed) {
      // 等比：按变化大的那一边算。
      final k = max((right - left) / fw, (bottom - top) / fh);
      if (h.hx < 0) left = right - fw * k;
      if (h.hx > 0) right = left + fw * k;
      if (h.hy < 0) top = bottom - fh * k;
      if (h.hy > 0) bottom = top + fh * k;
    }
    final c = cos(s.rotation), sn = sin(s.rotation);
    s.pos += Offset(left * c - top * sn, left * sn + top * c);
    s.sx = (right - left) / s.w;
    s.sy = (bottom - top) / s.h;
  }

  void _selectUp() {
    if (_movingSelection || _dragHandle != null) {
      setState(() {
        _movingSelection = false;
        _dragHandle = null;
      });
      return;
    }
    final lasso = _lasso;
    if (lasso != null) {
      _lasso = null;
      if (lasso.length < 3) return setState(() {});
      final xs = lasso.map((e) => e.dx), ys = lasso.map((e) => e.dy);
      final rect = Rect.fromLTRB(
        xs.reduce(min).floorToDouble(),
        ys.reduce(min).floorToDouble(),
        xs.reduce(max).ceilToDouble(),
        ys.reduce(max).ceilToDouble(),
      );
      // 官网：套出来不到 2 像素宽或高当作取消。
      if (rect.width < 2 || rect.height < 2) return setState(() {});
      setState(() => _selection = _Selection(rect, path: lasso));
      return;
    }
    final from = _selectFrom, to = _selectTo;
    _selectFrom = _selectTo = null;
    if (from == null || to == null) return setState(() {});
    final a = _clampToCanvas(from), b = _clampToCanvas(to);
    final rect = Rect.fromLTRB(
      min(a.dx, b.dx).floorToDouble(),
      min(a.dy, b.dy).floorToDouble(),
      max(a.dx, b.dx).ceilToDouble(),
      max(a.dy, b.dy).ceilToDouble(),
    );
    if (rect.width < 1 || rect.height < 1 || from.dx == to.dx || from.dy == to.dy) {
      return setState(() {});
    }
    setState(() => _selection = _Selection(rect));
  }

  /// 第一次挪动时把选中的内容拿起来，原位置清空（这时还不记撤销）。
  void _capture(_Selection s) {
    if (s.floating != null) return;
    final image = _d.current.image;
    final b = s.bounds;
    final clip = s.clipPath;
    s.floating = CanvasDocument.render(b.width.toInt(), b.height.toInt(), (c) {
      c.translate(-b.left, -b.top);
      if (clip != null) c.clipPath(clip);
      c.drawImage(image, Offset.zero, Paint());
    });
    _d.setLayerImage(
      _d.selected,
      CanvasDocument.render(_d.width, _d.height, (c) {
        c.drawImage(image, Offset.zero, Paint());
        if (clip != null) c.clipPath(clip);
        c.drawRect(b, Paint()..blendMode = BlendMode.clear);
      }),
      save: false,
    );
  }

  /// 把选区落下：拿起来的内容按现在的位置画回图层，记一步撤销。
  void _commitSelection() {
    final s = _selection;
    if (s == null) return;
    _selection = null;
    _movingSelection = false;
    _dragHandle = null;
    if (s.floating == null) {
      setState(() {});
      return;
    }
    final base = _d.current.image;
    _d.setLayerImage(
      _d.selected,
      CanvasDocument.render(_d.width, _d.height, (c) {
        c.drawImage(base, Offset.zero, Paint());
        s.paintContent(c);
      }),
    );
  }

  String get _cloneHint {
    if (touchOnly) {
      return _pickingCloneSource
          ? tr.tapSource
          : _cloneSource == null
          ? tr.setSourceFirst
          : tr.paintToClone;
    }
    if (_pickingCloneSource) return tr.tapSourceHint;
    return _cloneSource == null ? tr.altPickSource : tr.altChangeSource;
  }

  bool get _canSelectionToLayer => _selection != null && !_d.current.is3D;

  /// 工具卡片上的「复制 / 剪切到新图层」按钮（手机上没有 Alt+L）。
  void _selectionToLayerPressed({required bool cut}) {
    _selectionToLayer(cut: cut);
    setState(() {});
  }

  /// 官网 Alt+L：选中的内容复制到新图层；Alt+Shift+L：剪切到新图层。
  void _selectionToLayer({required bool cut}) {
    final s = _selection;
    if (s == null || _d.current.is3D) return;
    _selection = null;
    final base = _d.current.image;
    final clip = s.clipPath;
    final ui.Image content;
    if (s.floating != null) {
      content = CanvasDocument.render(_d.width, _d.height, s.paintContent);
      if (!cut) {
        // 复制：原来的地方放回去。
        _d.setLayerImage(
          _d.selected,
          CanvasDocument.render(_d.width, _d.height, (c) {
            c.drawImage(base, Offset.zero, Paint());
            c.drawImage(s.floating!, s.bounds.topLeft, Paint());
          }),
          save: false,
        );
      }
    } else {
      content = CanvasDocument.render(_d.width, _d.height, (c) {
        if (clip != null) c.clipPath(clip);
        c.clipRect(s.bounds);
        c.drawImage(base, Offset.zero, Paint());
      });
      if (cut) {
        _d.setLayerImage(
          _d.selected,
          CanvasDocument.render(_d.width, _d.height, (c) {
            c.drawImage(base, Offset.zero, Paint());
            if (clip != null) c.clipPath(clip);
            c.drawRect(s.bounds, Paint()..blendMode = BlendMode.clear);
          }),
          save: false,
        );
      }
    }
    _d.addLayer(image: content);
  }

  // ------------------------------------------------------------------ 撤销、图层

  bool get _canUndo => widget.maskMode
      ? _selection?.floating != null || _historyUndo.isNotEmpty
      : (_doc?.canUndo ?? false) || _selection?.floating != null;

  bool get _canRedo => widget.maskMode ? _historyRedo.isNotEmpty : (_doc?.canRedo ?? false);

  void _undo() {
    if (!_ready) return;
    final s = _selection;
    if (s != null && s.floating != null && _doc != null) {
      // 拿起来还没落下时撤销：放弃这次移动，图层回到拿起来之前。
      _selection = null;
      _d.revert();
      return;
    }
    if (widget.maskMode) {
      if (_historyUndo.isEmpty) return;
      final kind = _historyUndo.removeLast();
      _historyRedo.add(kind);
      if (kind == _HistoryKind.mask || kind == _HistoryKind.resize) {
        setState(() {
          _maskRedo.add((_mask.copy(), _focusArea));
          final prev = _maskUndo.removeLast();
          _mask = prev.$1;
          _focusArea = prev.$2;
          _maskVersion++;
          if (kind == _HistoryKind.resize) _selection = null;
        });
        if (kind == _HistoryKind.resize) _d.undo();
      } else if (_doc != null) {
        setState(() => _selection = null);
        _d.undo();
      }
      return;
    }
    if (_doc == null) return;
    setState(() => _selection = null);
    _d.undo();
  }

  void _redo() {
    if (!_ready) return;
    _commitSelection();
    if (widget.maskMode) {
      if (_historyRedo.isEmpty) return;
      final kind = _historyRedo.removeLast();
      _historyUndo.add(kind);
      if (kind == _HistoryKind.mask || kind == _HistoryKind.resize) {
        setState(() {
          _maskUndo.add((_mask.copy(), _focusArea));
          final next = _maskRedo.removeLast();
          _mask = next.$1;
          _focusArea = next.$2;
          _maskVersion++;
        });
        if (kind == _HistoryKind.resize) _d.redo();
      } else if (_doc != null) {
        _d.redo();
      }
      return;
    }
    _doc?.redo();
  }

  void _selectLayer(int i) {
    if (_doc == null) return;
    _commitSelection();
    if (_editingMask) setState(() => _editingMask = false);
    _d.select(i);
  }

  void _clearLayer() {
    if (_doc == null || _d.current.is3D) return;
    _commitSelection();
    _d.clearCurrentLayer();
  }

  // ------------------------------------------------------------------ 导入、保存

  /// 拖进或粘贴图片：加到新图层。没碰过的空白画布先改成图片的大小（官网这样）；
  /// 否则按画布比例从中间裁一块铺满。
  Future<void> _importImage(Uint8List bytes) async {
    if (_doc == null) return;
    final ui.Image image;
    try {
      image = await _decode(bytes);
    } catch (_) {
      if (mounted) showMessage(context, tr.invalidImageFile);
      return;
    }
    if (!mounted) return;
    _commitSelection();
    if (!_touched && widget.image == null) {
      _d.shiftEdges((
        top: 0,
        left: 0,
        right: image.width - _d.width,
        bottom: image.height - _d.height,
      ));
      _d.addLayer(image: image);
      _resetView();
      return;
    }
    final iw = image.width.toDouble(), ih = image.height.toDouble();
    final ratio = iw / ih, canvasRatio = _w / _h;
    final Rect src;
    if (ratio > canvasRatio) {
      final cw = ih * canvasRatio;
      src = Rect.fromLTWH((iw - cw) / 2, 0, cw, ih);
    } else {
      final ch = iw / canvasRatio;
      src = Rect.fromLTWH(0, (ih - ch) / 2, iw, ch);
    }
    _d.addLayer(
      image: CanvasDocument.render(
        _d.width,
        _d.height,
        (c) => c.drawImageRect(image, src, _bounds, Paint()..filterQuality = FilterQuality.high),
      ),
    );
  }

  Future<void> _paste() async {
    final bytes = await Pasteboard.image;
    if (bytes != null) await _importImage(bytes);
  }

  Future<void> _download() async {
    if (_doc == null) return;
    _commitSelection();
    _m3d.flush();
    final path = await chooseSaveLocation(
      suggestedName: 'canvas.png',
      acceptedTypeGroups: const [
        XTypeGroup(label: 'PNG', extensions: ['png']),
      ],
    );
    if (path == null) return;
    final png = await _d.encodePng();
    await File(path).writeAsBytes(png);
    await savedFile(path);
    if (mounted) showMessage(context, tr.savedTo(path));
  }

  Future<void> _saveAndClose() async {
    if (!_ready || _busy) return;
    _commitSelection();
    _m3d.flush();
    if (widget.maskMode) {
      final mask = _mask.copy();
      final focus = _focusArea;
      if (focus != null) mask.clipTo(_maskInner);
      Uint8List? png;
      if (_doc != null && (_layersModified || _d.layers.length > 1)) {
        setState(() => _busy = true);
        png = await _d.encodePng();
        CanvasCache.put(png, _d.snapshot());
      }
      if (mounted) {
        Navigator.of(context)
            .pop<CanvasMaskResult>((mask: mask, focusArea: focus, imageBytes: png));
      }
      return;
    }
    if (_doc == null) return;
    setState(() => _busy = true);
    final png = await _d.encodePng();
    CanvasCache.put(png, _d.snapshot());
    if (mounted) Navigator.of(context).pop(png);
  }

  // ------------------------------------------------------------------ HSV

  Future<void> _openHsv() async {
    if (_doc == null || _d.current.is3D) return;
    if (_hsvOpen) return _cancelHsv();
    _commitSelection();
    final image = _d.current.image;
    setState(() {
      _hsvOpen = true;
      _hue = _sat = _bright = 0;
      _hsvPreview = null;
      _hsvSource = null;
    });
    final px = await readPixels(image);
    if (mounted && _hsvOpen) _hsvSource = px;
  }

  void _setHsv({double? hue, double? sat, double? bright}) {
    setState(() {
      _hue = hue ?? _hue;
      _sat = sat ?? _sat;
      _bright = bright ?? _bright;
    });
    _runHsv();
  }

  /// 算的时候滑块又动了，算完再按最新的值算一次。
  Future<void> _runHsv() async {
    if (_hsvRunning) return;
    _hsvRunning = true;
    try {
      while (_hsvOpen) {
        final src = _hsvSource;
        if (src == null) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          continue;
        }
        final args = (_hue, _sat, _bright);
        if (args == (0.0, 0.0, 0.0)) {
          setState(() => _hsvPreview = null);
          break;
        }
        final w = _d.current.image.width, h = _d.current.image.height;
        final out = await compute(_hsvJob, (src, args.$1, args.$2, args.$3));
        final image = await imageFromPixels(out, w, h);
        if (!mounted || !_hsvOpen) break;
        setState(() => _hsvPreview = image);
        if ((_hue, _sat, _bright) == args) break;
      }
    } finally {
      _hsvRunning = false;
    }
  }

  void _cancelHsv() => setState(() {
    _hsvOpen = false;
    _hsvPreview = null;
    _hsvSource = null;
  });

  Future<void> _applyHsv() async {
    // 等最后一次算完。
    while (_hsvRunning) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final preview = _hsvPreview;
    if (preview != null) _d.setLayerImage(_d.selected, preview);
    _cancelHsv();
  }

  // ------------------------------------------------------------------ 改大小

  Future<void> _resize() async {
    if (_doc == null) return;
    _commitSelection();
    final shift = await showDialog<EdgeShift>(
      context: context,
      builder: (_) => _ResizeCanvasDialog(width: _d.width, height: _d.height),
    );
    if (shift == null || !mounted) return;
    _touched = true;
    _d.shiftEdges(shift);
    // 3D 图层按新大小重新渲染，再从这里重新记撤销。
    if (_d.layers.any((l) => l.is3D)) {
      _m3d.canvasResized();
      _d.clearHistory();
    }
    _resetView();
  }

  // ------------------------------------------------------------------ 按键

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    // 官网：只要不是在输入框里打字，快捷键都有效（拖过滑块也一样）。
    final typing =
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<EditableText>() !=
        null;
    if (!_ready || typing || _hsvOpen) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final ctrl = keys.isControlPressed || keys.isMetaPressed;
    final k = e.logicalKey;
    if (ctrl) {
      if (k == LogicalKeyboardKey.keyZ) {
        keys.isShiftPressed ? _redo() : _undo();
      } else if (k == LogicalKeyboardKey.keyY) {
        _redo();
      } else if (k == LogicalKeyboardKey.digit0 || k == LogicalKeyboardKey.numpad0) {
        _resetView();
      } else if (k == LogicalKeyboardKey.keyV) {
        _paste();
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (_editingMask) {
      final mt = {
        LogicalKeyboardKey.keyB: _MaskTool.draw,
        LogicalKeyboardKey.keyE: _MaskTool.erase,
        LogicalKeyboardKey.keyG: _MaskTool.fill,
        LogicalKeyboardKey.keyS: _MaskTool.focus,
      }[k];
      if (mt != null) {
        setState(() => _maskTool = mt);
      } else if (k == LogicalKeyboardKey.bracketLeft) {
        _setMaskBrush(_maskPrefs.brushSize - 2);
      } else if (k == LogicalKeyboardKey.bracketRight) {
        _setMaskBrush(_maskPrefs.brushSize + 2);
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if (_doc == null) return KeyEventResult.ignored;
    if (_is3D) return _m3d.key(k) ? KeyEventResult.handled : KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.keyL && keys.isAltPressed) {
      _selectionToLayer(cut: keys.isShiftPressed);
      return KeyEventResult.handled;
    }
    final tool = {
      LogicalKeyboardKey.keyB: CanvasTool.draw,
      LogicalKeyboardKey.keyE: CanvasTool.erase,
      LogicalKeyboardKey.keyG: CanvasTool.fill,
      LogicalKeyboardKey.keyS: CanvasTool.select,
      LogicalKeyboardKey.keyL: CanvasTool.lasso,
      LogicalKeyboardKey.keyR: CanvasTool.blur,
      LogicalKeyboardKey.keyJ: CanvasTool.clone,
    }[k];
    if (tool != null) {
      _switchTool(tool);
    } else if (k == LogicalKeyboardKey.keyC) {
      _toggleColorPicker();
    } else if (k == LogicalKeyboardKey.bracketLeft) {
      if (_tool.hasSize) _setSize(brushSizeStep(_size, up: false));
    } else if (k == LogicalKeyboardKey.bracketRight) {
      if (_tool.hasSize) _setSize(brushSizeStep(_size, up: true));
    } else if (k == LogicalKeyboardKey.escape) {
      if (_selection != null) {
        _commitSelection();
      } else {
        return KeyEventResult.ignored;
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // ------------------------------------------------------------------ 界面

  @override
  Widget build(BuildContext context) {
    final error = _loadError;
    final window = MediaQuery.sizeOf(context);
    _narrow = usePhoneWorkspace(window, window.width) || (touchOnly && window.height < 500);
    final narrow = _narrow;
    final surface = _ready
        ? _canvas()
        : Center(
            child: error == null
                ? const CircularProgressIndicator()
                : Text(error, style: const TextStyle(color: Palette.danger)),
          );
    return PopScope<Object?>(
      canPop: !narrow || !(_hsvOpen || _canUndo || _busy),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && narrow) _leaveEditor();
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Scaffold(
          backgroundColor: Palette.background,
          body: DropTarget(
            onDragEntered: (_) => setState(() => _dragging = true),
            onDragExited: (_) => setState(() => _dragging = false),
            onDragDone: (d) async {
              setState(() => _dragging = false);
              final models = <Model3DFile>[];
              for (final f in d.files) {
                if (_isModelFile(f.name)) {
                  models.add(Model3DFile(f.name, await f.readAsBytes(), path: f.path));
                } else {
                  await _importImage(await f.readAsBytes());
                }
              }
              if (models.isNotEmpty && _doc != null) {
                // 拖进 3D 模型：当前不是 3D 图层就先加一个。
                if (!_is3D) _add3DLayer();
                await _m3d.importFiles(models);
              }
            },
            child: Stack(
              children: [
                Positioned.fill(child: narrow ? _phoneEditor(surface) : surface),
                if (_ready && !narrow) ...[
                  Positioned(left: 16, top: 16, child: _toolCard()),
                  Positioned(left: 0, right: 0, bottom: 20, child: Center(child: _toolbar())),
                  Positioned(right: 16, bottom: 20, child: _layersArea()),
                ],
                if (!narrow) Positioned(right: 16, top: 16, child: _topRight()),
                if (_hsvOpen) ...[
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (_) => _cancelHsv(),
                    ),
                  ),
                  if (narrow)
                    Positioned.fill(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(8),
                          child: _hsvPanel(),
                        ),
                      ),
                    )
                  else
                    Positioned(left: 0, right: 0, bottom: 76, child: Center(child: _hsvPanel())),
                ],
                if (_dragging)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: Container(
                        margin: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          border: Border.all(color: Palette.accent, width: 2),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        alignment: Alignment.center,
                        child: Text(context.l10n.dropAsLayer, style: TextStyle(fontSize: 16)),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // 手机的工具条和参数不压在画布上。缩放、边缘命中和适应窗口都使用实际可画区域。
  bool _narrow = false;
  bool _showTools = true;
  bool _confirming = false;

  Future<void> _leaveEditor() async {
    if (_busy || _confirming) return;
    if (_hsvOpen) return _cancelHsv();
    if (_canUndo) {
      _confirming = true;
      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(tr.discardUnsaved),
          content: Text(widget.maskMode ? tr.discardMaskWarning : tr.discardCanvasWarning),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr.keepEditing)),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr.discardChanges, style: TextStyle(color: Palette.danger)),
            ),
          ],
        ),
      );
      _confirming = false;
      if (!mounted || discard != true) return;
    }
    if (mounted) Navigator.pop(context);
  }

  Widget _phoneEditor(Widget surface) {
    return LayoutBuilder(
      builder: (context, box) {
        final landscape = box.maxWidth >= 600 && box.maxHeight < 520;
        final typing = MediaQuery.viewInsetsOf(this.context).bottom > 0;
        final minimal = box.maxHeight < 160;
        final options =
            _ready && _showTools && (_is3D || !_editingMask || _maskTool != _MaskTool.fill);
        final tools = SingleChildScrollView(
          key: ValueKey(
            _editingMask
                ? _maskTool
                : _is3D
                ? _m3d.tool
                : _tool,
          ),
          primary: false,
          child: options ? _toolCard() : const SizedBox.shrink(),
        );
        final heading = Row(
          children: [
            if (widget.maskMode) ...[
              SizedBox(
                width: 126,
                child: Segmented<bool>(
                  values: const [true, false],
                  selected: _editingMask,
                  label: (m) => m ? tr.mask : tr.draw,
                  enabled: (m) => m || _doc != null,
                  onChanged: _setEditingMask,
                  height: 44,
                ),
              ),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Text(
                _editingMask
                    ? _maskTool.label
                    : _is3D
                    ? _m3d.tool.label
                    : _tool.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            if (!_editingMask || _maskTool != _MaskTool.fill)
              SquareButton(
                icon: Icons.tune,
                tooltip: _showTools ? tr.hideToolSettings : tr.showToolSettings,
                height: 44,
                selected: _showTools,
                onPressed: () {
                  _focus.requestFocus();
                  setState(() => _showTools = !_showTools);
                },
              ),
            const SizedBox(width: 6),
            _layersArea(),
          ],
        );
        final strip = SingleChildScrollView(
          key: ValueKey(
            _editingMask
                ? 'mask-tools'
                : _is3D
                ? 'model-tools'
                : 'draw-tools',
          ),
          scrollDirection: Axis.horizontal,
          child: _ready ? _toolbar() : const SizedBox.shrink(),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!minimal)
              Container(
                color: touchOnly ? Palette.panel : null,
                padding: const EdgeInsets.all(6),
                child: _topBar(),
              ),
            Expanded(
              key: const ValueKey('canvas-workspace'),
              child: Flex(
                direction: landscape ? Axis.horizontal : Axis.vertical,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: surface),
                  if (options)
                    if (landscape)
                      SizedBox(width: 300, child: tools)
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: box.maxHeight * (typing ? 0.58 : 0.28),
                        ),
                        child: tools,
                      ),
                ],
              ),
            ),
            if (_ready && !minimal && !typing)
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
                child: landscape
                    ? Row(
                        children: [
                          Expanded(
                            child: Align(alignment: Alignment.centerLeft, child: strip),
                          ),
                          const SizedBox(width: 6),
                          SizedBox(width: widget.maskMode ? 300 : 208, child: heading),
                        ],
                      )
                    : Column(children: [heading, const SizedBox(height: 4), strip]),
              ),
          ],
        );
      },
    );
  }

  Widget _topBar() {
    return Row(
      children: [
        SquareButton(
          icon: Icons.close,
          tooltip: tr.closeWithoutSaving,
          height: 44,
          onPressed: _busy ? null : _leaveEditor,
        ),
        const SizedBox(width: 6),
        SquareButton(
          icon: Icons.undo,
          tooltip: tr.undo,
          height: 44,
          onPressed: _canUndo ? _undo : null,
        ),
        const SizedBox(width: 4),
        SquareButton(
          icon: Icons.redo,
          tooltip: tr.redo,
          height: 44,
          onPressed: _canRedo ? _redo : null,
        ),
        const Spacer(flex: 4),
        SquareButton(
          icon: Icons.fit_screen_outlined,
          tooltip: tr.fitWindow,
          height: 44,
          onPressed: _ready ? _resetView : null,
        ),
        const SizedBox(width: 4),
        SquareButton(
          icon: Icons.download_outlined,
          tooltip: tr.downloadCanvas,
          height: 44,
          onPressed: _doc == null ? null : _download,
        ),
        const SizedBox(width: 6),
        SizedBox(
          width: (MediaQuery.sizeOf(context).width - 252).clamp(48.0, 106.0),
          child: SizedBox(
            height: 44,
            child: FilledButton(
              style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10)),
              onPressed: !_ready || _busy ? null : _saveAndClose,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(MediaQuery.sizeOf(context).width < 360 ? tr.save : tr.saveAndClose),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _topRight() {
    return Row(
      children: [
        SquareButton(
          icon: Icons.download_outlined,
          tooltip: tr.downloadCanvas,
          onPressed: _doc == null ? null : _download,
        ),
        const SizedBox(width: 6),
        SizedBox(
          height: 40,
          child: FilledButton(
            onPressed: !_ready || _busy ? null : _saveAndClose,
            child: Text(tr.saveAndClose),
          ),
        ),
        const SizedBox(width: 6),
        SquareButton(
          icon: Icons.close,
          tooltip: tr.closeWithoutSaving,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }

  /// 左上角：当前工具和它的设置（官网的工具栏）。
  Widget _toolCard() {
    if (_editingMask) return _maskToolCard();
    if (_is3D) return Model3DToolCard(editor: _m3d);
    final tool = _tool;
    final brush = tool == CanvasTool.draw || tool == CanvasTool.erase;
    final buttonSize = _narrow ? 42.0 : 34.0;
    Widget pressure() => SquareButton(
      icon: Icons.draw_outlined,
      tooltip: tr.pressure,
      width: buttonSize,
      height: buttonSize,
      selected: _prefs.pressure,
      onPressed: () => _prefsChanged((p) => p.pressure = !p.pressure),
    );
    final items = <Widget>[
      if (!_narrow)
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, maxWidth: 96),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(tool.icon, size: 18),
              const SizedBox(height: 2),
              // 工具栏悬在画布上方，名称换行会盖到画布左上角。
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(tool.label, style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
      // 把仿制的来源按钮和提示放在笔刷大小前面。
      if (tool == CanvasTool.clone) ...[
        SquareButton(
          icon: Icons.my_location,
          tooltip: touchOnly ? tr.pickCloneSourceTouch : tr.pickCloneSource,
          width: buttonSize,
          height: buttonSize,
          selected: _pickingCloneSource,
          onPressed: () => setState(() => _pickingCloneSource = !_pickingCloneSource),
        ),
        Text(_cloneHint, style: const TextStyle(fontSize: 12, color: Palette.muted)),
      ],
      if (tool == CanvasTool.draw || tool == CanvasTool.fill)
        _ColorSwatchButton(
          color: _color,
          onChanged: _setColor,
          onEyedropper: () => _switchTool(CanvasTool.colorPicker),
        ),
      if (tool.hasSize)
        _CompactSlider(
          label: tr.brushSize,
          value: _size,
          min: 5,
          max: 100,
          step: 5,
          onChanged: _setSize,
        ),
      if (tool == CanvasTool.fill)
        _CompactSlider(
          label: tr.tolerance,
          value: _prefs.fillTolerance.toDouble(),
          min: 0,
          max: 100,
          step: 1,
          onChanged: (v) => _prefsChanged((p) => p.fillTolerance = v.round()),
        ),
      if (tool == CanvasTool.blur)
        _CompactSlider(
          label: tr.strength,
          value: _prefs.blurIntensity.toDouble(),
          min: 1,
          max: 100,
          step: 1,
          onChanged: (v) => _prefsChanged((p) => p.blurIntensity = v.round()),
        ),
      if (brush)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_narrow)
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Text(tr.brushTip, style: const TextStyle(fontSize: 12)),
                ),
              ),
            for (final (tip, icon) in [
              (BrushTip.round, Icons.circle),
              (BrushTip.softRound, Icons.blur_circular),
              (BrushTip.square, Icons.square),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: SquareButton(
                  icon: icon,
                  iconSize: tip == BrushTip.softRound ? 16 : 12,
                  tooltip: tip.label,
                  width: buttonSize,
                  height: buttonSize,
                  selected: _prefs.brushTip == tip,
                  onPressed: () => _prefsChanged((p) => p.brushTip = tip),
                ),
              ),
            if (_narrow) ...[const SizedBox(width: 4), pressure()],
          ],
        ),
      if (tool.hasSize && !(_narrow && brush)) pressure(),
      if (tool == CanvasTool.select || tool == CanvasTool.lasso) ...[
        SquareButton(
          icon: Icons.library_add_outlined,
          tooltip: withShortcut(tr.copyToLayer, 'Alt+L'),
          width: 34,
          height: 34,
          onPressed: _canSelectionToLayer ? () => _selectionToLayerPressed(cut: false) : null,
        ),
        SquareButton(
          icon: Icons.content_cut,
          tooltip: withShortcut(tr.cutToLayer, 'Alt+Shift+L'),
          width: 34,
          height: 34,
          onPressed: _canSelectionToLayer ? () => _selectionToLayerPressed(cut: true) : null,
        ),
        Text(
          touchOnly ? tr.transformHint : tr.transformShortcuts,
          style: const TextStyle(fontSize: 12, color: Palette.muted),
        ),
      ],
    ];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Palette.panel,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Palette.border, width: 0.8),
      ),
      child: _narrow
          ? Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: items,
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, w) in items.indexed) ...[if (i > 0) const SizedBox(width: 12), w],
              ],
            ),
    );
  }

  Widget _maskToolCard() {
    final settings = <Widget>[
      if (_maskTool == _MaskTool.draw || _maskTool == _MaskTool.erase) ...[
        NumberSlider(
          label: tr.brushSize,
          value: _maskPrefs.brushSize,
          min: 4,
          max: 50,
          step: 1,
          uncapped: true,
          trailing: _narrow
              ? CheckRow(
                  label: tr.squareBrush,
                  value: _maskPrefs.squareBrush,
                  onChanged: (v) => _maskPrefsChanged((p) => p.squareBrush = v),
                )
              : null,
          onChanged: (v) => _setMaskBrush(v < 1 ? 1 : v),
        ),
        if (!_narrow) const SizedBox(height: 6),
        if (!_narrow)
          CheckRow(
            label: tr.squareBrush,
            value: _maskPrefs.squareBrush,
            onChanged: (v) => _maskPrefsChanged((p) => p.squareBrush = v),
          ),
      ],
      if (_maskTool == _MaskTool.focus) ...[
        NumberSlider(
          label: tr.minContext,
          value: _maskPrefs.contextArea.toDouble(),
          min: 32,
          max: 96,
          step: 8,
          uncapped: true,
          onChanged: (v) => _maskPrefsChanged((p) => p.contextArea = max(0, v.round())),
        ),
        const SizedBox(height: 4),
        Text(tr.focusAreaHint, style: TextStyle(fontSize: 12, color: Palette.muted)),
      ],
    ];
    if (_narrow) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: settings,
        ),
      );
    }
    return SizedBox(
      width: 280,
      child: NaiCard(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(_maskTool.icon, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(_maskTool.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 6),
                Text(tr.maskLayer, style: const TextStyle(fontSize: 12, color: Palette.accent)),
              ],
            ),
            if (settings.isNotEmpty) ...[const SizedBox(height: 10), ...settings],
          ],
        ),
      ),
    );
  }

  Widget _toolbar() {
    Widget divider() => Container(
      width: 0.8,
      height: 22,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: Palette.border,
    );
    Widget modeSwitch() => Padding(
      padding: const EdgeInsets.only(right: 4),
      child: MiniSegmented<bool>(
        values: const [true, false],
        selected: _editingMask,
        label: (m) => m ? tr.mask : tr.draw,
        enabled: (m) => m || _doc != null,
        onChanged: _setEditingMask,
      ),
    );
    if (_editingMask) {
      Widget mTool(_MaskTool t) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: SquareButton(
          icon: t.icon,
          tooltip: withShortcut(t.label, t.key),
          width: _narrow ? 44 : 40,
          height: _narrow ? 44 : 36,
          color: Colors.transparent,
          selected: _maskTool == t,
          onPressed: () => setState(() => _maskTool = t),
        ),
      );
      return Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: Palette.panel,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Palette.border, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!_narrow) ...[modeSwitch(), divider()],
            for (final t in _MaskTool.values) mTool(t),
            divider(),
            if (!_narrow) ...[
              FlatIconButton(
                icon: Icons.undo,
                tooltip: withShortcut(tr.undo, 'Ctrl+Z'),
                size: 36,
                onPressed: _canUndo ? _undo : null,
              ),
              FlatIconButton(
                icon: Icons.redo,
                tooltip: withShortcut(tr.redo, 'Ctrl+Y'),
                size: 36,
                onPressed: _canRedo ? _redo : null,
              ),
            ],
            FlatIconButton(
              icon: Icons.delete_outline,
              tooltip: tr.eraseMask,
              size: 36,
              onPressed: _mask.isEmpty && _focusArea == null ? null : _clearMask,
            ),
            if (!_narrow)
              FlatIconButton(
                icon: Icons.fit_screen_outlined,
                tooltip: tr.fitWindow,
                size: 36,
                onPressed: _resetView,
              ),
            MaskDisplayButton(prefs: _maskPrefs, onChanged: _maskPrefsChanged),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Text(
                '${_maskCols * 8} × ${_maskRows * 8}',
                style: const TextStyle(fontSize: 13, color: Palette.muted),
              ),
            ),
          ],
        ),
      );
    }
    if (_is3D) {
      Widget tool3d(Model3DTool t) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: SquareButton(
          icon: t.icon,
          tooltip: withShortcut(t.label, t.key),
          width: _narrow ? 44 : 40,
          height: _narrow ? 44 : 36,
          color: Colors.transparent,
          selected: _m3d.tool == t,
          onPressed: () => _m3d.setTool(t),
        ),
      );
      return Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: Palette.panel,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Palette.border, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.maskMode && !_narrow) ...[modeSwitch(), divider()],
            for (final t in Model3DTool.values) tool3d(t),
            const SizedBox(width: 24),
            if (!widget.maskMode)
              FlatIconButton(
                icon: Icons.aspect_ratio,
                tooltip: tr.resizeCanvas,
                size: 36,
                onPressed: _resize,
              ),
            if (!_narrow)
              FlatIconButton(
                icon: Icons.fit_screen_outlined,
                tooltip: withShortcut(tr.fitWindow, 'Ctrl+0'),
                size: 36,
                onPressed: _resetView,
              ),
            const SizedBox(width: 8),
            if (!_narrow) ...[
              FlatIconButton(
                icon: Icons.undo,
                tooltip: withShortcut(tr.undo, 'Ctrl+Z'),
                size: 36,
                onPressed: _canUndo ? _undo : null,
              ),
              FlatIconButton(
                icon: Icons.redo,
                tooltip: withShortcut(tr.redo, 'Ctrl+Y'),
                size: 36,
                onPressed: _canRedo ? _redo : null,
              ),
            ],
          ],
        ),
      );
    }
    Widget tool(CanvasTool t) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SquareButton(
        icon: t.icon,
        tooltip: withShortcut(t.label, t.key),
        width: _narrow ? 44 : 40,
        height: _narrow ? 44 : 36,
        color: Colors.transparent,
        selected: _tool == t,
        onPressed: () => _switchTool(t),
      ),
    );
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Palette.panel,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Palette.border, width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.maskMode && !_narrow) ...[modeSwitch(), divider()],
          for (final t in CanvasTool.values) tool(t),
          const SizedBox(width: 24),
          SquareButton(
            icon: Icons.tune,
            tooltip: tr.adjustHsv,
            width: _narrow ? 44 : 40,
            height: _narrow ? 44 : 36,
            color: Colors.transparent,
            selected: _hsvOpen,
            onPressed: _openHsv,
          ),
          FlatIconButton(
            icon: Icons.delete_outline,
            tooltip: tr.clearLayer,
            size: 36,
            onPressed: _clearLayer,
          ),
          if (!widget.maskMode)
            FlatIconButton(
              icon: Icons.aspect_ratio,
              tooltip: tr.resizeCanvas,
              size: 36,
              onPressed: _resize,
            ),
          if (widget.maskMode) MaskDisplayButton(prefs: _maskPrefs, onChanged: _maskPrefsChanged),
          const SizedBox(width: 8),
          if (!_narrow) ...[
            FlatIconButton(
              icon: Icons.undo,
              tooltip: withShortcut(tr.undo, 'Ctrl+Z'),
              size: 36,
              onPressed: _canUndo ? _undo : null,
            ),
            FlatIconButton(
              icon: Icons.redo,
              tooltip: withShortcut(tr.redo, 'Ctrl+Y'),
              size: 36,
              onPressed: _canRedo ? _redo : null,
            ),
          ],
        ],
      ),
    );
  }

  // 手机上的图层列表单独滚动。关闭后画布仍在原来的位置，点列表外不会误画。
  Future<void> _showLayers() async {
    final doc = _doc;
    if (doc == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Palette.panel,
      showDragHandle: true,
      builder: (ctx) {
        void pick(VoidCallback action) {
          Navigator.pop(ctx);
          action();
          if (_is3D) setState(() => _showTools = true);
        }

        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.70),
            child: ListenableBuilder(
              listenable: doc,
              builder: (context, _) => ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                children: [
                  Row(
                    children: [
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(tr.layers, style: TextStyle(fontWeight: FontWeight.w600)),
                      ),
                      IconButton(
                        icon: const Icon(Icons.add),
                        tooltip: tr.addLayer,
                        onPressed: () => pick(_addDrawingLayer),
                      ),
                      IconButton(
                        icon: const Icon(Icons.view_in_ar_outlined),
                        tooltip: tr.addModelLayer,
                        onPressed: () => pick(_add3DLayer),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        tooltip: tr.closeLayers,
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  if (widget.maskMode)
                    ListTile(
                      leading: const Icon(Icons.layers_outlined),
                      selected: _editingMask,
                      title: Text(tr.maskLayer),
                      trailing: Text(
                        '${_maskCols * 8} × ${_maskRows * 8}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      onTap: () => pick(() => _setEditingMask(true)),
                    ),
                  for (var i = doc.layers.length - 1; i >= 0; i--)
                    Material(
                      color: !_editingMask && i == doc.selected
                          ? Palette.raised
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(6),
                      child: Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              onTap: () => pick(() => _selectLayer(i)),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 6),
                                child: Row(
                                  children: [
                                    const SizedBox(width: 8),
                                    SizedBox.square(
                                      dimension: 44,
                                      child: CustomPaint(
                                        painter: _CheckerPainter(cell: 4),
                                        child: RawImage(
                                          image: doc.layers[i].image,
                                          fit: BoxFit.contain,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Flexible(
                                      child: Text(
                                        doc.layers[i].is3D
                                            ? tr.modelLayerNumber(i + 1)
                                            : tr.layerNumber(i + 1),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          for (final delta in [1, -1])
                            IconButton(
                              icon: Icon(
                                delta > 0 ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                              ),
                              tooltip: delta > 0 ? tr.moveUp : tr.moveDown,
                              onPressed: i + delta < 0 || i + delta >= doc.layers.length
                                  ? null
                                  : () {
                                      _commitSelection();
                                      doc.moveLayer(i, i + delta);
                                    },
                            ),
                          IconButton(
                            tooltip: tr.deleteLayer,
                            icon: const Icon(Icons.delete_outline),
                            onPressed: doc.layers.length < 2
                                ? null
                                : () {
                                    _commitSelection();
                                    doc.removeLayer(i);
                                  },
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _addDrawingLayer() {
    _commitSelection();
    if (_editingMask) setState(() => _editingMask = false);
    _d.addLayer();
  }

  /// 右下角：图层按钮（显示图层数），点开是图层面板（官网会记住开没开）。
  Widget _layersArea() {
    final open = !_narrow && _prefs.layerPanelOpen;
    final count = (_doc?.layers.length ?? 1) + (widget.maskMode ? 1 : 0);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (open) ...[_layerPanel(), const SizedBox(height: 8)],
        Tooltip(
          message: widget.maskMode ? tr.layersWithMask : tr.layers,
          child: Material(
            color: open ? Palette.raised : Palette.panel,
            borderRadius: BorderRadius.circular(6),
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: _narrow
                  ? (_doc == null ? null : _showLayers)
                  : () => _prefsChanged((p) => p.layerPanelOpen = !p.layerPanelOpen),
              child: SizedBox(
                width: 52,
                height: _narrow ? 44 : 40,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.layers_outlined, size: 18),
                    const SizedBox(width: 4),
                    Text('$count', style: const TextStyle(fontSize: 13)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _layerPanel() {
    final layers = _doc?.layers ?? const <CanvasLayer>[];
    final aspect = _w / _h;
    const thumbW = 64.0;
    final thumbH = (thumbW / aspect).clamp(24.0, 120.0);
    return Container(
      width: 96,
      constraints: BoxConstraints(maxHeight: max(160, _viewport.height - 200)),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Palette.panel,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Palette.border, width: 0.8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.maskMode) ...[
            GestureDetector(
              onTap: () => _setEditingMask(true),
              child: Container(
                width: thumbW + 4,
                height: thumbH + 4,
                decoration: BoxDecoration(
                  border: Border.all(
                    color: _editingMask ? Palette.accent : Palette.border,
                    width: 2,
                  ),
                  borderRadius: BorderRadius.circular(3),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    CustomPaint(painter: _CheckerPainter(cell: 4)),
                    CustomPaint(
                      painter: MaskPainter(
                        _mask,
                        _maskPrefs,
                        focusArea: _focusArea,
                        version: _maskVersion,
                      ),
                    ),
                    Positioned(
                      left: 2,
                      bottom: 2,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                        decoration: BoxDecoration(
                          color: Palette.background.withValues(alpha: 0.8),
                          borderRadius: BorderRadius.circular(2),
                        ),
                        child: Text(tr.mask, style: TextStyle(fontSize: 10)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const Divider(height: 12, color: Palette.border),
          ],
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              FlatIconButton(
                icon: Icons.add,
                tooltip: tr.addLayer,
                size: 28,
                onPressed: _doc == null ? null : _addDrawingLayer,
              ),
              FlatIconButton(
                icon: Icons.view_in_ar_outlined,
                tooltip: tr.addModelLayer,
                size: 28,
                onPressed: _doc == null ? null : _add3DLayer,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  // 上面的图层排在上面。
                  for (var i = layers.length - 1; i >= 0; i--)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          GestureDetector(
                            onTap: () => _selectLayer(i),
                            child: Container(
                              width: thumbW + 4,
                              height: thumbH + 4,
                              decoration: BoxDecoration(
                                border: Border.all(
                                  color: !_editingMask && i == _d.selected
                                      ? Palette.accent
                                      : Palette.border,
                                  width: 2,
                                ),
                                borderRadius: BorderRadius.circular(3),
                              ),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  CustomPaint(painter: _CheckerPainter(cell: 4)),
                                  RawImage(image: layers[i].image, fit: BoxFit.fill),
                                  if (layers[i].model3d case final m3d?)
                                    Positioned(
                                      left: 2,
                                      bottom: 2,
                                      child: Tooltip(
                                        message: Model3DEditor.describe(m3d),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 4,
                                            vertical: 1,
                                          ),
                                          decoration: BoxDecoration(
                                            color: Palette.background.withValues(alpha: 0.8),
                                            borderRadius: BorderRadius.circular(2),
                                          ),
                                          child: const Text('3D', style: TextStyle(fontSize: 10)),
                                        ),
                                      ),
                                    ),
                                  Positioned(
                                    right: 0,
                                    top: 0,
                                    child: _MiniButton(
                                      icon: Icons.delete_outline,
                                      tooltip: tr.deleteLayer,
                                      onPressed: layers.length > 1
                                          ? () {
                                              _commitSelection();
                                              _d.removeLayer(i);
                                            }
                                          : null,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              _MiniButton(
                                icon: Icons.arrow_drop_up,
                                tooltip: tr.moveUp,
                                onPressed: i < layers.length - 1
                                    ? () {
                                        _commitSelection();
                                        _d.moveLayer(i, i + 1);
                                      }
                                    : null,
                              ),
                              _MiniButton(
                                icon: Icons.arrow_drop_down,
                                tooltip: tr.moveDown,
                                onPressed: i > 0
                                    ? () {
                                        _commitSelection();
                                        _d.moveLayer(i, i - 1);
                                      }
                                    : null,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hsvPanel() {
    Widget slider(
      String label,
      String unit,
      double value,
      double lo,
      double hi,
      void Function(double) set,
    ) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(tr.labelValueUnit(label, value.round(), unit), style: const TextStyle(fontSize: 13)),
          Slider(
            value: value.clamp(lo, hi),
            min: lo,
            max: hi,
            divisions: (hi - lo).round(),
            onChanged: (v) => set(v.roundToDouble()),
          ),
        ],
      );
    }

    return GestureDetector(
      onTapDown: (_) {},
      child: Container(
        width: 280,
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
        decoration: BoxDecoration(
          color: Palette.panel,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: Palette.border, width: 0.8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(tr.adjustHsv, style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            slider(tr.hue, '°', _hue, -180, 180, (v) => _setHsv(hue: v)),
            slider(tr.saturation, '%', _sat, -100, 100, (v) => _setHsv(sat: v)),
            slider(tr.brightness, '%', _bright, -100, 100, (v) => _setHsv(bright: v)),
            Row(
              children: [
                TextButton(
                  onPressed: () => _setHsv(hue: 0, sat: 0, bright: 0),
                  child: Text(tr.reset, style: TextStyle(fontSize: 13, color: Palette.muted)),
                ),
                const Spacer(),
                TextButton(onPressed: _cancelHsv, child: Text(tr.cancel)),
                const SizedBox(width: 4),
                FilledButton(onPressed: _applyHsv, child: Text(tr.apply)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _canvas() {
    return LayoutBuilder(
      builder: (context, constraints) {
        _viewport = constraints.biggest;
        _dpr = MediaQuery.devicePixelRatioOf(context);
        final maskBrush =
            _editingMask && (_maskTool == _MaskTool.draw || _maskTool == _MaskTool.erase);
        final edge = _edgeDrag?.edge ?? (_panning ? null : _edgeHover);
        final cursor = edge != null
            ? edge.cursor
            : _panning
            ? SystemMouseCursors.grabbing
            : _is3D
            ? (_m3d.dragging
                  ? SystemMouseCursors.grabbing
                  : _m3d.overGizmo
                  ? SystemMouseCursors.move
                  : SystemMouseCursors.basic)
            : maskBrush || (!_editingMask && _tool.circleCursor)
            ? SystemMouseCursors.none
            : !_editingMask &&
                  _tool == CanvasTool.select &&
                  _selection != null &&
                  _hover != null &&
                  _selection!.contains(_toCanvas(_hover!))
            ? SystemMouseCursors.move
            : SystemMouseCursors.precise;
        final scale = _scale;
        final origin = _origin;
        return ClipRect(
          child: Listener(
            onPointerDown: _onDown,
            onPointerMove: _onMove,
            onPointerUp: _onUp,
            onPointerCancel: _onUp,
            onPointerSignal: (e) {
              if (e is! PointerScrollEvent || _hsvOpen) return;
              // 3D 图层上滚轮是相机远近（官网这样）。
              if (_is3D) {
                _m3d.scroll(e.scrollDelta.dy);
              } else {
                _zoomAt(e.localPosition, e.scrollDelta.dy);
              }
            },
            // 触控板：两指移动平移，捏合缩放。
            onPointerPanZoomStart: (_) {
              _trackpadScale = null;
              _pinchFocal = null;
            },
            onPointerPanZoomUpdate: (e) {
              if (_hsvOpen) return;
              final last = _pinchFocal ?? e.localPosition;
              final factor = e.scale / (_trackpadScale ?? 1);
              _trackpadScale = e.scale;
              _scaleAround(last, last + e.panDelta, factor);
              _pinchFocal = last + e.panDelta;
            },
            onPointerPanZoomEnd: (_) {
              _trackpadScale = null;
              _pinchFocal = null;
            },
            child: MouseRegion(
              cursor: cursor,
              onHover: (e) {
                final edge = _edgeAt(e.localPosition);
                if (_is3D && edge == null) _m3d.hoverAt(e.localPosition, _view3d);
                setState(() {
                  _hover = e.localPosition;
                  _edgeHover = edge;
                });
              },
              onExit: (_) => setState(() {
                _hover = null;
                if (_edgeDrag == null) _edgeHover = null;
              }),
              child: Stack(
                fit: StackFit.expand,
                clipBehavior: Clip.none,
                children: [
                  if (_doc == null && widget.maskMode && widget.baseImageProvider != null)
                    Positioned(
                      left: origin.dx,
                      top: origin.dy,
                      width: _w * scale,
                      height: _h * scale,
                      child: Image(
                        image: widget.baseImageProvider!,
                        fit: BoxFit.fill,
                        filterQuality: FilterQuality.medium,
                      ),
                    ),
                  CustomPaint(size: Size.infinite, painter: _CanvasPainter(this)),
                  ..._edgeLabels(),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 拖边时在新范围上方写新尺寸和每条边变了多少（官网尺寸写在下面，这里下面会被工具栏挡住）。
  List<Widget> _edgeLabels() {
    final r = _edgePreviewRect;
    final d = _edgeDrag;
    if (r == null || d == null) return const [];
    final s = d.shift;
    final w = (_unitsW + s.left + s.right) * _unitPx, h = (_unitsH + s.top + s.bottom) * _unitPx;
    String signed(int v) => '${v > 0 ? '+' : ''}${v * _unitPx}px';
    final parts = [
      if (d.edge.hasTop) tr.topAmount(signed(s.top)),
      if (d.edge.hasBottom) tr.bottomAmount(signed(s.bottom)),
      if (d.edge.hasLeft) tr.leftAmount(signed(s.left)),
      if (d.edge.hasRight) tr.rightAmount(signed(s.right)),
    ];
    // 横向在新范围中间（不出窗口），纵向贴着新范围上边，顶到窗口上沿时停住。
    final centerX = r.center.dx.clamp(160.0, max(160.0, _viewport.width - 160));
    return [
      Positioned(
        left: centerX - 160,
        width: 320,
        top: max(8, r.top - 26),
        child: IgnorePointer(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '$w × $h',
                  style: const TextStyle(fontSize: 14, color: Palette.accent),
                ),
                TextSpan(
                  text: '    ${parts.join('  ')}',
                  style: TextStyle(fontSize: 12, color: Palette.text.withValues(alpha: 0.7)),
                ),
              ],
            ),
            textAlign: TextAlign.center,
            style: const TextStyle(shadows: [Shadow(color: Color(0xCC000000), blurRadius: 3)]),
          ),
        ),
      ),
    ];
  }
}

/// 把画布、进行中的笔画、蒙版、选区和鼠标处的笔刷画出来。
class _CanvasPainter extends CustomPainter {
  _CanvasPainter(this.s);

  final _CanvasEditorState s;

  @override
  void paint(Canvas canvas, Size size) {
    final d = s._doc;
    final scale = s._scale;
    final origin = s._origin;
    final rect = Rect.fromLTWH(origin.dx, origin.dy, s._w * scale, s._h * scale);

    if (d != null) {
      canvas.save();
      canvas.clipRect(rect);
      _CheckerPainter.paintChecker(canvas, rect, 10, dpr: s._dpr);
      canvas.restore();

      canvas.save();
      canvas.translate(origin.dx, origin.dy);
      canvas.scale(scale);
      canvas.clipRect(s._bounds);
      final quality = scale < 1 ? FilterQuality.medium : FilterQuality.none;
      for (final (i, layer) in d.layers.indexed) {
        final opacity = Paint()..color = Color.fromRGBO(0, 0, 0, layer.opacity);
        if (i == d.selected && !s._editingMask && s._m3d.canPaintLive(layer)) {
          // 正在编辑的 3D 图层直接画场景，改动马上看得到。
          canvas.saveLayer(s._bounds, opacity);
          s._m3d.paintLive(canvas, model3DPixelRatio(scale, s._dpr));
          canvas.restore();
          continue;
        }
        final image = i == d.selected ? (s._hsvPreview ?? layer.image) : layer.image;
        if (i != d.selected || (s._stroke == null && s._blur == null && s._clone == null)) {
          canvas.drawImage(
            image,
            Offset.zero,
            Paint()
              ..filterQuality = quality
              ..color = opacity.color,
          );
        } else {
          canvas.saveLayer(s._bounds, opacity);
          canvas.drawImage(image, Offset.zero, Paint()..filterQuality = quality);
          s._stroke?.paintOn(canvas, s._bounds);
          s._blur?.paintOn(canvas, s._bounds);
          s._clone?.paintOn(canvas);
          canvas.restore();
        }
        if (i == d.selected) s._selection?.paintContent(canvas, opacity: layer.opacity);
      }
      canvas.restore();
    }

    if (s.widget.maskMode) {
      canvas.save();
      canvas.clipRect(rect);
      canvas.translate(origin.dx, origin.dy);
      MaskPainter(
        s._mask,
        s._maskPrefs,
        focusArea: s._focusArea,
        inner: s._maskInner,
        version: s._maskVersion,
        devicePixelRatio: s._dpr,
      ).paint(canvas, Size(s._w * scale, s._h * scale));
      canvas.restore();
    }

    if (s._is3D) {
      s._m3d.paintOverlay(canvas, s._view3d);
      _paintEdges(canvas);
      return;
    }
    if (!s._editingMask) _paintSelection(canvas);
    _paintEdges(canvas);
    if (s._edgeHover == null && s._edgeDrag == null) _paintCursor(canvas);
  }

  /// 鼠标下的把手高亮（拖着时更亮）；拖动中用虚线框出新的范围。
  void _paintEdges(Canvas canvas) {
    final edge = s._edgeDrag?.edge ?? s._edgeHover;
    if (edge != null && s._doc != null) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(s._edgeHandleRect(edge), const Radius.circular(3)),
        Paint()..color = Palette.accent.withValues(alpha: s._edgeDrag != null ? 0.3 : 0.15),
      );
    }
    final r = s._edgePreviewRect;
    if (r == null) return;
    final paint = Paint()
      ..color = Palette.accent
      ..strokeWidth = 2;
    void dashed(Offset a, Offset b) {
      final len = (b - a).distance;
      final dir = (b - a) / len;
      for (var t = 0.0; t < len; t += 10) {
        canvas.drawLine(a + dir * t, a + dir * min(t + 6, len), paint);
      }
    }

    dashed(r.topLeft, r.topRight);
    dashed(r.topRight, r.bottomRight);
    dashed(r.bottomRight, r.bottomLeft);
    dashed(r.bottomLeft, r.topLeft);
  }

  void _paintSelection(Canvas canvas) {
    final ants = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    void dashed(List<Offset> pts, {bool close = true}) {
      final n = close ? pts.length : pts.length - 1;
      for (var i = 0; i < n; i++) {
        final a = pts[i], b = pts[(i + 1) % pts.length];
        final len = (b - a).distance;
        if (len == 0) continue;
        final dir = (b - a) / len;
        for (var t = 0.0; t < len; t += 8) {
          final p0 = a + dir * t, p1 = a + dir * min(t + 4, len);
          canvas.drawLine(p0, p1, ants..color = const Color(0xFF000000));
          final p2 = a + dir * min(t + 4, len), p3 = a + dir * min(t + 8, len);
          canvas.drawLine(p2, p3, ants..color = const Color(0xFFFFFFFF));
        }
      }
    }

    final lasso = s._lasso;
    if (lasso != null && lasso.length > 1) {
      dashed([for (final p in lasso) s._toScreen(p)], close: false);
    }
    final from = s._selectFrom, to = s._selectTo;
    if (from != null && to != null) {
      final r = Rect.fromPoints(s._toScreen(from), s._toScreen(to));
      dashed([r.topLeft, r.topRight, r.bottomRight, r.bottomLeft]);
    }
    final sel = s._selection;
    if (sel == null) return;
    final path = sel.path;
    if (path != null && sel.floating == null) {
      dashed([for (final p in path) s._toScreen(p)]);
    }
    final corners = [for (final c in sel.corners) s._toScreen(c)];
    dashed(corners);
    final handles = s._handles(sel);
    final top = s._toScreen(sel.toCanvas(Offset(sel.w / 2, 0)));
    canvas.drawLine(top, handles.last.$2, Paint()..color = Palette.accent);
    for (final (h, at) in handles) {
      final fill = Paint()..color = const Color(0xFFFFFFFF);
      final edge = Paint()
        ..style = PaintingStyle.stroke
        ..color = const Color(0xFF5560C0)
        ..strokeWidth = 1.2;
      if (h.rotate) {
        canvas.drawCircle(at, 5, fill);
        canvas.drawCircle(at, 5, edge);
      } else {
        final r = Rect.fromCenter(center: at, width: 8, height: 8);
        canvas.drawRect(r, fill);
        canvas.drawRect(r, edge);
      }
    }
  }

  /// 官网的蒙版笔刷光标：描出这一下会涂到的那些格子，中间一个小十字是鼠标的位置。
  void _paintMaskCursor(Canvas canvas, Offset hover) {
    final origin = s._origin;
    final cw = s._w * s._scale / s._maskCols, ch = s._h * s._scale / s._maskRows;
    final at = s._toMaskCell(hover);
    final size = s._maskBrushCells;
    Offset corner(int x, int y) => origin + Offset(x * cw, y * ch);
    final outline = Path();
    if (s._maskPrefs.squareBrush) {
      final r = MaskGrid.squareStamp(at.dx, at.dy, size);
      outline.addRect(Rect.fromPoints(corner(r.x, r.y), corner(r.x + r.width, r.y + r.height)));
    } else {
      final cells = MaskGrid.discOffsets(MaskGrid.discRadius(size));
      final inside = cells.toSet();
      final x0 = at.dx.floor(), y0 = at.dy.floor();
      void edge(int ax, int ay, int bx, int by) {
        final a = corner(x0 + ax, y0 + ay), b = corner(x0 + bx, y0 + by);
        outline
          ..moveTo(a.dx, a.dy)
          ..lineTo(b.dx, b.dy);
      }

      for (final (x, y) in cells) {
        if (!inside.contains((x, y - 1))) edge(x, y, x + 1, y);
        if (!inside.contains((x, y + 1))) edge(x, y + 1, x + 1, y + 1);
        if (!inside.contains((x - 1, y))) edge(x, y, x, y + 1);
        if (!inside.contains((x + 1, y))) edge(x + 1, y, x + 1, y + 1);
      }
    }
    const tick = 5.0;
    outline
      ..moveTo(hover.dx - tick, hover.dy)
      ..lineTo(hover.dx + tick, hover.dy)
      ..moveTo(hover.dx, hover.dy - tick)
      ..lineTo(hover.dx, hover.dy + tick);
    final paint = Paint()..style = PaintingStyle.stroke;
    canvas
      ..drawPath(
        outline,
        paint
          ..color = const Color(0x80FFFFFF)
          ..strokeWidth = 2,
      )
      ..drawPath(
        outline,
        paint
          ..color = const Color(0xCC000000)
          ..strokeWidth = 1,
      );
  }

  void _paintCursor(Canvas canvas) {
    final hover = s._hover;
    final scale = s._scale;
    if (s._editingMask) {
      if (hover == null ||
          s._panning ||
          (s._maskTool != _MaskTool.draw && s._maskTool != _MaskTool.erase)) {
        return;
      }
      _paintMaskCursor(canvas, hover);
      return;
    }
    final source = s._cloneSource;
    if (s._tool == CanvasTool.clone && source != null) {
      // 仿制来源：涂的时候跟着笔移动。
      final c = s._clone;
      final at = c != null && c.last != null ? c.last! - c.offset : source;
      final p = s._toScreen(at);
      final mark = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Palette.accent;
      canvas.drawCircle(p, s._brushPx * scale / 2, mark);
      canvas.drawLine(p - const Offset(6, 0), p + const Offset(6, 0), mark);
      canvas.drawLine(p - const Offset(0, 6), p + const Offset(0, 6), mark);
    }
    if (hover == null || s._panning || !s._tool.circleCursor) return;
    final size = s._brushPx * scale;
    final square =
        s._prefs.brushTip == BrushTip.square &&
        (s._tool == CanvasTool.draw || s._tool == CanvasTool.erase);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    void ring(double inset, Color color) {
      paint.color = color;
      final r = max(size / 2 - inset, 1.0);
      if (square) {
        canvas.drawRect(Rect.fromCenter(center: hover, width: r * 2, height: r * 2), paint);
      } else {
        canvas.drawCircle(hover, r, paint);
      }
    }

    ring(0, const Color(0xCC000000));
    ring(1.5, const Color(0xE6FFFFFF));
  }

  @override
  bool shouldRepaint(_CanvasPainter old) => true;
}

/// 透明的地方垫的棋盘格。
class _CheckerPainter extends CustomPainter {
  _CheckerPainter({this.cell = 8});

  final double cell;

  static final _tiles = <(double, double), ui.Image>{};

  /// 格子从 [rect] 左上角开始排。用一小块贴图平铺、只画看得见的部分，图放得再大也是一次画完。
  static void paintChecker(Canvas canvas, Rect rect, double cell, {double dpr = 1}) {
    final area = canvas.getLocalClipBounds().intersect(rect);
    if (area.isEmpty) return;
    final tile = _tiles[(cell, dpr)] ??= () {
      final px = (2 * cell * dpr).round();
      final c = px / 2;
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..drawRect(
          Rect.fromLTWH(0, 0, px.toDouble(), px.toDouble()),
          Paint()..color = const Color(0xFF3A3D57),
        )
        ..drawRect(Rect.fromLTWH(0, 0, c, c), Paint()..color = const Color(0xFF2B2E46))
        ..drawRect(Rect.fromLTWH(c, c, c, c), Paint()..color = const Color(0xFF2B2E46));
      return recorder.endRecording().toImageSync(px, px);
    }();
    final k = 2 * cell / tile.width;
    canvas.drawRect(
      area,
      Paint()
        ..shader = ui.ImageShader(
          tile,
          TileMode.repeated,
          TileMode.repeated,
          Float64List.fromList([k, 0, 0, 0, 0, k, 0, 0, 0, 0, 1, 0, rect.left, rect.top, 0, 1]),
        ),
    );
  }

  @override
  void paint(Canvas canvas, Size size) => paintChecker(canvas, Offset.zero & size, cell);

  @override
  bool shouldRepaint(_CheckerPainter old) => old.cell != cell;
}

class _MiniButton extends StatelessWidget {
  const _MiniButton({required this.icon, required this.tooltip, required this.onPressed});

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        child: SizedBox(
          width: 20,
          height: 20,
          child: Icon(
            icon,
            size: 16,
            color: Palette.text.withValues(alpha: onPressed == null ? 0.3 : 0.9),
          ),
        ),
      ),
    );
  }
}

/// 「笔刷大小：20」加一条短滑块（官网工具栏上那种）。
class _CompactSlider extends StatelessWidget {
  const _CompactSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final double step;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 150,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(context.l10n.labelValue(label, value.round()), style: const TextStyle(fontSize: 12)),
          SizedBox(
            height: 24,
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: ((max - min) / step).round(),
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}

/// 颜色块（点开是取色器）和旁边的吸管按钮。
class _ColorSwatchButton extends StatelessWidget {
  const _ColorSwatchButton({
    required this.color,
    required this.onChanged,
    required this.onEyedropper,
  });

  final Color color;
  final ValueChanged<Color> onChanged;
  final VoidCallback onEyedropper;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        MenuAnchor(
          consumeOutsideTap: true,
          menuChildren: [
            Padding(
              padding: const EdgeInsets.all(10),
              child: ColorPickerPanel(color: color, onChanged: onChanged),
            ),
          ],
          builder: (context, menu, _) => Tooltip(
            message: context.l10n.color,
            child: InkWell(
              onTap: () {
                if (!touchOnly) {
                  menu.isOpen ? menu.close() : menu.open();
                  return;
                }
                showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Palette.panel,
                  showDragHandle: true,
                  builder: (context) => SafeArea(
                    top: false,
                    child: Padding(
                      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(12),
                        child: ColorPickerPanel(color: color, onChanged: onChanged),
                      ),
                    ),
                  ),
                );
              },
              child: Container(
                width: 48,
                height: touchOnly ? 42 : 34,
                decoration: BoxDecoration(
                  border: Border.all(color: Palette.border),
                  borderRadius: BorderRadius.circular(4),
                ),
                clipBehavior: Clip.antiAlias,
                child: CustomPaint(
                  painter: _CheckerPainter(cell: 5),
                  child: ColoredBox(color: color),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        SquareButton(
          icon: Icons.colorize_outlined,
          tooltip: withShortcut(context.l10n.sampleCanvas, 'C'),
          width: touchOnly ? 42 : 34,
          height: touchOnly ? 42 : 34,
          onPressed: onEyedropper,
        ),
      ],
    );
  }
}

/// 取色器：饱和度 / 明度方块、色相条、不透明度条和十六进制颜色（官网同样的四样）。
class ColorPickerPanel extends StatefulWidget {
  const ColorPickerPanel({super.key, required this.color, required this.onChanged});

  final Color color;
  final ValueChanged<Color> onChanged;

  @override
  State<ColorPickerPanel> createState() => _ColorPickerPanelState();
}

class _ColorPickerPanelState extends State<ColorPickerPanel> {
  late HSVColor _hsv = HSVColor.fromColor(widget.color);
  late final _hex = TextEditingController(text: _hexOf(widget.color));

  static const _width = 200.0;

  static String _hexOf(Color c) =>
      [c.r, c.g, c.b].map((v) => (v * 255).round().toRadixString(16).padLeft(2, '0')).join();

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _set(HSVColor hsv, {bool updateHex = true}) {
    setState(() => _hsv = hsv);
    final color = hsv.toColor();
    if (updateHex) _hex.text = _hexOf(color);
    widget.onChanged(color);
  }

  @override
  Widget build(BuildContext context) {
    final hueColor = HSVColor.fromAHSV(1, _hsv.hue, 1, 1).toColor();
    final opaque = _hsv.withAlpha(1).toColor();
    return SizedBox(
      width: _width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _Drag(
            height: 150,
            onDrag: (p) => _set(_hsv.withSaturation(p.dx).withValue(1 - p.dy)),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: hueColor),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(colors: [Color(0xFFFFFFFF), Color(0x00FFFFFF)]),
                  ),
                ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x00000000), Color(0xFF000000)],
                    ),
                  ),
                ),
                _Thumb(x: _hsv.saturation, y: 1 - _hsv.value, color: opaque),
              ],
            ),
          ),
          const SizedBox(height: 8),
          _Drag(
            height: touchOnly ? 28 : 14,
            onDrag: (p) => _set(_hsv.withHue((p.dx * 360).clamp(0, 359.9))),
            child: Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        for (var h = 0; h <= 360; h += 60)
                          HSVColor.fromAHSV(1, h % 360, 1, 1).toColor(),
                      ],
                    ),
                  ),
                ),
                _Thumb(x: _hsv.hue / 360, y: 0.5, color: hueColor),
              ],
            ),
          ),
          const SizedBox(height: 8),
          _Drag(
            height: touchOnly ? 28 : 14,
            onDrag: (p) => _set(_hsv.withAlpha(p.dx)),
            child: Stack(
              fit: StackFit.expand,
              children: [
                CustomPaint(painter: _CheckerPainter(cell: 7)),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(colors: [opaque.withValues(alpha: 0), opaque]),
                  ),
                ),
                _Thumb(x: _hsv.alpha, y: 0.5, color: _hsv.toColor()),
              ],
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 32,
            child: TextField(
              controller: _hex,
              style: const TextStyle(fontSize: 13),
              textAlign: TextAlign.center,
              maxLength: 6,
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp('[0-9a-fA-F]'))],
              decoration: const InputDecoration(
                counterText: '',
                isDense: true,
                contentPadding: EdgeInsets.symmetric(vertical: 8),
              ),
              onChanged: (t) {
                if (t.length != 6) return;
                final v = int.tryParse(t, radix: 16);
                if (v == null) return;
                final c = Color(0xFF000000 | v);
                _set(HSVColor.fromColor(c).withAlpha(_hsv.alpha), updateHex: false);
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// 可以点、可以拖的一块，回调 0–1 的相对位置。
class _Drag extends StatelessWidget {
  const _Drag({required this.height, required this.onDrag, required this.child});

  /// 宽度固定是取色器的宽（菜单里量不了不定宽的东西）。
  static const width = _ColorPickerPanelState._width;
  final double height;
  final ValueChanged<Offset> onDrag;
  final Widget child;

  void _at(Offset local) =>
      onDrag(Offset((local.dx / width).clamp(0.0, 1.0), (local.dy / height).clamp(0.0, 1.0)));

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (d) => _at(d.localPosition),
      onPanStart: (d) => _at(d.localPosition),
      onPanUpdate: (d) => _at(d.localPosition),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: SizedBox(width: width, height: height, child: child),
      ),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.x, required this.y, required this.color});

  final double x;
  final double y;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment(x * 2 - 1, y * 2 - 1),
      child: Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0xFFFFFFFF), width: 2),
          boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 2)],
        ),
      ),
    );
  }
}

/// 官网「改画布大小」：直接填宽高（从右下改），或四边各挪多少；
/// 「裁到最近的合法生成尺寸」把宽高往下取到 64 的倍数、两边平均裁。
class _ResizeCanvasDialog extends StatefulWidget {
  const _ResizeCanvasDialog({required this.width, required this.height});

  final int width;
  final int height;

  @override
  State<_ResizeCanvasDialog> createState() => _ResizeCanvasDialogState();
}

class _ResizeCanvasDialogState extends State<_ResizeCanvasDialog> {
  late int _w = widget.width, _h = widget.height;
  int _top = 0, _left = 0, _right = 0, _bottom = 0;

  /// 改了宽高：只动右边和下边。
  void _fromSize(int w, int h) => setState(() {
    _w = w;
    _h = h;
    _top = _left = 0;
    _right = w - widget.width;
    _bottom = h - widget.height;
  });

  /// 改了四边：跟着算出宽高。
  void _fromEdges() => setState(() {
    _w = widget.width + _left + _right;
    _h = widget.height + _top + _bottom;
  });

  void _crop() {
    final s = cropToMultiple(widget.width, widget.height, 64);
    setState(() {
      _top = s.top;
      _left = s.left;
      _right = s.right;
      _bottom = s.bottom;
    });
    _fromEdges();
  }

  bool get _valid => _w >= 1 && _h >= 1 && _w <= 8192 && _h <= 8192;

  Widget _box(int value, ValueChanged<int> onCommit) => SizedBox(
    width: 80,
    child: NumberBox(
      value: value,
      width: 80,
      negative: true,
      format: (v) => '${v.round()}',
      parse: (t) => int.tryParse(t.trim()),
      onCommit: (v) => onCommit(v.round()),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 540;
    return AlertDialog(
      scrollable: true,
      insetPadding: EdgeInsets.symmetric(horizontal: compact ? 12 : 40, vertical: 12),
      contentPadding: EdgeInsets.fromLTRB(compact ? 16 : 24, 14, compact ? 16 : 24, 8),
      title: Text(context.l10n.resizeCanvas),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(context.l10n.resizeDimensions),
                TextButton(onPressed: _crop, child: Text(context.l10n.cropToValidSize)),
              ],
            ),
            Row(
              children: [
                Expanded(child: _box(_w, (v) => _fromSize(v, _h))),
                IconButton(
                  tooltip: context.l10n.swapSize,
                  icon: const Icon(Icons.close, size: 16),
                  onPressed: () => _fromSize(_h, _w),
                ),
                Expanded(child: _box(_h, (v) => _fromSize(_w, v))),
              ],
            ),
            const SizedBox(height: 10),
            Text(context.l10n.or, style: TextStyle(color: Palette.faint)),
            const SizedBox(height: 10),
            Text(context.l10n.adjustEdges),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: _box(_left, (v) {
                    _left = v;
                    _fromEdges();
                  }),
                ),
                const SizedBox(width: 8),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _box(_top, (v) {
                      _top = v;
                      _fromEdges();
                    }),
                    const SizedBox(height: 6),
                    SizedBox(
                      width: compact ? 80 : 120,
                      height: compact ? 80 : 120,
                      child: CustomPaint(
                        painter: _ResizePreview(
                          widget.width,
                          widget.height,
                          top: _top,
                          left: _left,
                          right: _right,
                          bottom: _bottom,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    _box(_bottom, (v) {
                      _bottom = v;
                      _fromEdges();
                    }),
                  ],
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: _box(_right, (v) {
                    _right = v;
                    _fromEdges();
                  }),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              context.l10n.adjustEdgesHint,
              style: TextStyle(fontSize: 12, color: Palette.muted),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.l10n.cancel)),
        FilledButton(
          onPressed: _valid
              ? () =>
                    Navigator.of(context)
                        .pop<EdgeShift>((top: _top, left: _left, right: _right, bottom: _bottom))
              : null,
          child: Text(context.l10n.resize),
        ),
      ],
    );
  }
}

/// 改大小的示意图：原画布（实框）和改完的范围（虚框）。
class _ResizePreview extends CustomPainter {
  _ResizePreview(
    this.width,
    this.height, {
    required this.top,
    required this.left,
    required this.right,
    required this.bottom,
  });

  final int width, height, top, left, right, bottom;

  @override
  void paint(Canvas canvas, Size size) {
    final nw = width + left + right, nh = height + top + bottom;
    final minX = min(0, -left), minY = min(0, -top);
    final maxX = max(width, width + right), maxY = max(height, height + bottom);
    final spanW = (maxX - minX).toDouble(), spanH = (maxY - minY).toDouble();
    final k = min(size.width / spanW, size.height / spanH) * 0.9;
    final off = Offset((size.width - spanW * k) / 2, (size.height - spanH * k) / 2);
    Rect r(num x, num y, num w, num h) =>
        Rect.fromLTWH(off.dx + (x - minX) * k, off.dy + (y - minY) * k, w * k, h * k);
    final canvasRect = r(0, 0, width, height);
    canvas.drawRect(canvasRect, Paint()..color = Palette.raised);
    canvas.drawRect(
      canvasRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Palette.muted,
    );
    final changed = top != 0 || left != 0 || right != 0 || bottom != 0;
    if (changed && nw > 0 && nh > 0) {
      canvas.drawRect(
        r(-left, -top, nw, nh),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = Palette.accent,
      );
    }
    final text = TextPainter(
      text: TextSpan(
        text: changed ? '$width×$height\n→ $nw×$nh' : '$width×$height',
        style: const TextStyle(fontSize: 10, color: Palette.muted),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout();
    text.paint(canvas, canvasRect.center - Offset(text.width / 2, text.height / 2));
  }

  @override
  bool shouldRepaint(_ResizePreview old) =>
      old.top != top || old.left != left || old.right != right || old.bottom != bottom;
}

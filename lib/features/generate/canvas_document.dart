import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/canvas_pixels.dart';
import 'model3d/model3d_state.dart';

/// 画布上的一个图层：一张和画布一样大的图。
class CanvasLayer {
  CanvasLayer(this.id, this.image, {this.model3d});

  final String id;
  ui.Image image;
  double opacity = 1;

  /// 官网的 3D 模型图层：模型、姿势和相机；[image] 是按画布大小渲染出来的样子。
  Model3DLayer? model3d;

  bool get is3D => model3d != null;
}

/// 撤销栈里的一步：画布大小、每个图层当时的图（图是不可变的，只记引用）和 3D 图层的内容。
class _CanvasState {
  _CanvasState(this.width, this.height, this.layers, this.selected, this.ownedBytes);

  final int width;
  final int height;
  final List<(String, ui.Image, double, Model3DLayer?)> layers;
  final int selected;

  /// 这一步新出现的图占的内存（官网按这个限制撤销栈总共 200MB）。
  final int ownedBytes;
}

/// 官网画布的图层和撤销记录（普通画布模式）。
class CanvasDocument extends ChangeNotifier {
  CanvasDocument(this.width, this.height);

  /// 官网撤销栈最多占 200MB。
  static const undoMemoryCap = 0xc800000;

  int width;
  int height;
  final layers = <CanvasLayer>[];
  int selected = 0;
  int _nextId = 1;
  final _undo = <_CanvasState>[];
  final _redo = <_CanvasState>[];
  int _undoBytes = 0;

  /// 每次改动加一，界面靠它重画。
  int version = 0;

  /// 记录新一步撤销时回调（画布蒙版模式用来同步统一撤销栈）。
  VoidCallback? onCommitted;

  CanvasLayer get current => layers[selected];
  bool get canUndo => _undo.length > 1;
  bool get canRedo => _redo.isNotEmpty;

  /// 一张全透明的图。
  static ui.Image blank(int width, int height) {
    final recorder = ui.PictureRecorder();
    Canvas(recorder);
    return recorder.endRecording().toImageSync(width, height);
  }

  /// 把 [draw] 画出来的东西变成一张 [width] × [height] 的图。
  static ui.Image render(int width, int height, void Function(Canvas canvas) draw) {
    final recorder = ui.PictureRecorder();
    draw(Canvas(recorder, Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble())));
    return recorder.endRecording().toImageSync(width, height);
  }

  void _changed() {
    version++;
    notifyListeners();
  }

  /// 在最上面加一个图层（官网也是加在最上面并选中它）。[model3d] 不为空时是 3D 模型图层。
  void addLayer({ui.Image? image, Model3DLayer? model3d, bool save = true}) {
    layers.add(CanvasLayer('layer-${_nextId++}', image ?? blank(width, height), model3d: model3d));
    selected = layers.length - 1;
    if (save) saveState();
    _changed();
  }

  /// 删掉一个图层；只剩一个时不让删。
  void removeLayer(int index) {
    if (layers.length <= 1 || index < 0 || index >= layers.length) return;
    layers.removeAt(index);
    if (selected >= layers.length) selected = layers.length - 1;
    saveState();
    _changed();
  }

  /// 把 [from] 挪到 [to]（下标大的在上面）。
  void moveLayer(int from, int to) {
    if (to < 0 || to >= layers.length || from == to) return;
    layers.insert(to, layers.removeAt(from));
    if (from == selected) {
      selected = to;
    } else if (from < selected && to >= selected) {
      selected--;
    } else if (from > selected && to <= selected) {
      selected++;
    }
    saveState();
    _changed();
  }

  void select(int index) {
    if (index < 0 || index >= layers.length || index == selected) return;
    selected = index;
    _changed();
  }

  /// 换掉一个图层的内容。[save] 为 false 时不记撤销（比如选区拿起来移动的中间状态）。
  void setLayerImage(int index, ui.Image image, {bool save = true}) {
    layers[index].image = image;
    if (save) saveState();
    _changed();
  }

  /// 换掉 3D 图层的内容和渲染出来的图。
  void setLayerModel3D(int index, Model3DLayer state, ui.Image image, {bool save = true}) {
    layers[index]
      ..model3d = state
      ..image = image;
    if (save) saveState();
    _changed();
  }

  void clearCurrentLayer() => setLayerImage(selected, blank(width, height));

  /// 记一步撤销。和官网一样只给这一步新出现的图算内存，超过上限从最早的丢。
  void saveState() {
    final previous = _undo.isEmpty ? null : _undo.last;
    var owned = 0;
    for (final l in layers) {
      final old = previous?.layers.where((e) => e.$1 == l.id).firstOrNull;
      if (old == null || !identical(old.$2, l.image)) owned += l.image.width * l.image.height * 4;
    }
    _undo.add(
      _CanvasState(
        width,
        height,
        [for (final l in layers) (l.id, l.image, l.opacity, l.model3d?.copy())],
        selected,
        owned,
      ),
    );
    _undoBytes += owned;
    _redo.clear();
    while (_undoBytes > undoMemoryCap && _undo.length > 1) {
      _undoBytes -= _undo.removeAt(0).ownedBytes;
    }
    if (_undo.length > 1) onCommitted?.call();
  }

  /// 清掉撤销记录，从现在算起（官网改画布大小后这样做）。
  void clearHistory() {
    _undo.clear();
    _redo.clear();
    _undoBytes = 0;
    saveState();
  }

  void _restore(_CanvasState s) {
    width = s.width;
    height = s.height;
    final byId = {for (final l in layers) l.id: l};
    layers
      ..clear()
      ..addAll([
        for (final (id, image, opacity, model3d) in s.layers)
          (byId[id] ?? CanvasLayer(id, image))
            ..image = image
            ..opacity = opacity
            ..model3d = model3d?.copy(),
      ]);
    selected = s.selected.clamp(0, layers.length - 1);
    _changed();
  }

  /// 回到最后记下的那一步（丢掉之后没记撤销的改动）。
  void revert() {
    if (_undo.isNotEmpty) _restore(_undo.last);
  }

  void undo() {
    if (!canUndo) return;
    final s = _undo.removeLast();
    _undoBytes -= s.ownedBytes;
    _redo.add(s);
    _restore(_undo.last);
  }

  void redo() {
    if (!canRedo) return;
    final s = _redo.removeLast();
    _undo.add(s);
    _undoBytes += s.ownedBytes;
    _restore(s);
  }

  /// 官网「改画布大小」：四边各加宽（正）或裁掉（负）多少像素。图层内容位置不变。
  /// 官网改完清空撤销记录；[undoable] 为真时改成记一步撤销（拖画布边改大小用）。
  void shiftEdges(EdgeShift shift, {bool undoable = false}) {
    final w = width + shift.left + shift.right, h = height + shift.top + shift.bottom;
    if (w < 1 || h < 1) return;
    for (final l in layers) {
      final old = l.image;
      l.image = render(
        w,
        h,
        (c) => c.drawImage(old, Offset(shift.left * 1.0, shift.top * 1.0), Paint()),
      );
    }
    width = w;
    height = h;
    if (undoable) {
      saveState();
    } else {
      clearHistory();
    }
    _changed();
  }

  /// 所有图层按不透明度叠在一起。
  ui.Image composite() => render(width, height, (c) {
    for (final l in layers) {
      c.drawImage(l.image, Offset.zero, Paint()..color = Color.fromRGBO(0, 0, 0, l.opacity));
    }
  });

  Future<Uint8List> encodePng() async {
    final data = await composite().toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  /// 存一份当前的图层，之后能原样恢复（官网保存后再打开同一张图会接着编辑）。
  CanvasSnapshot snapshot() => CanvasSnapshot(width, height, [
    for (final l in layers) (l.image, l.opacity, l.model3d?.copy()),
  ], selected);

  static CanvasDocument fromSnapshot(CanvasSnapshot s) {
    final doc = CanvasDocument(s.width, s.height);
    for (final (image, opacity, model3d) in s.layers) {
      doc.layers.add(
        CanvasLayer('layer-${doc._nextId++}', image, model3d: model3d?.copy())..opacity = opacity,
      );
    }
    doc.selected = s.selected.clamp(0, doc.layers.length - 1);
    doc.clearHistory();
    return doc;
  }
}

/// 保存时的图层，按输出图片的内容记住。
class CanvasSnapshot {
  CanvasSnapshot(this.width, this.height, this.layers, this.selected);

  final int width;
  final int height;
  final List<(ui.Image, double, Model3DLayer?)> layers;
  final int selected;
}

/// 官网把画布保存时的图层按输出图片的哈希存起来，再打开这张图编辑时恢复图层。
/// 这里只在这次打开程序期间记住最近几份。
class CanvasCache {
  CanvasCache._();

  static const _limit = 6;
  static final _items = <String, CanvasSnapshot>{};

  static String keyOf(Uint8List png) => sha256.convert(png).toString();

  static void put(Uint8List png, CanvasSnapshot s) {
    final key = keyOf(png);
    _items
      ..remove(key)
      ..[key] = s;
    while (_items.length > _limit) {
      _items.remove(_items.keys.first);
    }
  }

  static CanvasSnapshot? get(Uint8List png) => _items[keyOf(png)];
}

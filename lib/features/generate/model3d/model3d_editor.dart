// 画布里 3D 模型图层的编辑：工具（模型变换 / 姿势）、手柄（移动 / 旋转 / 缩放）、相机、导入。
// 照官网：选中 3D 图层时画布上的操作都给 3D；改完一次按画布大小渲染成图，记一步撤销。
import 'dart:async';
import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZipDecoder;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart'
    show kMiddleMouseButton, kPrimaryButton, kSecondaryMouseButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart' hide Matrix4;
import 'package:vector_math/vector_math.dart' hide Colors;

import '../../../l10n/language.dart';
import '../canvas_document.dart';
import 'gizmo.dart';
import 'model3d_engine.dart';
import 'model3d_state.dart';
import 'pmx.dart';

/// 官网 3D 图层的两种工具。
enum Model3DTool {
  modelTransform('T', Icons.open_with),
  pose('P', Icons.accessibility_new);

  const Model3DTool(this.key, this.icon);

  String get label => switch (this) {
    Model3DTool.modelTransform => tr.modelTransform,
    Model3DTool.pose => tr.pose,
  };
  final String key;
  final IconData icon;
}

/// 画布现在显示在屏幕哪里：左上角、缩放、画布像素大小。
typedef View3D = ({Offset origin, double scale, Size canvas});

/// 官网导入按钮接受的文件（官网还收 .pmd 和图片，这里还不支持）。
XTypeGroup get model3DTypes =>
    XTypeGroup(label: tr.model3d, extensions: ['vrm', 'glb', 'gltf', 'pmx', 'zip']);

/// 要导入的一个文件。[path] 是它在磁盘上的位置（PMX 要从旁边找贴图）。
class Model3DFile {
  const Model3DFile(this.name, this.bytes, {this.path});

  final String name;
  final Uint8List bytes;
  final String? path;
}

enum _DragKind { orbit, pan, dolly, gizmo }

class _Drag {
  _Drag(this.kind, this.start) : last = start;

  final _DragKind kind;
  final Offset start;
  Offset last;
  bool moved = false;
  GizmoAxis? axis;
  Gizmo? gizmo;
  Model3DLayer? before;
  BoneFrame? frame;
}

class _Slot {
  _Slot(this.engine);

  final Model3DEngine engine;
  late final Future<void> ready;
  bool ok = false;
  String? error;
  final loading = <String>{};
  final failed = <String>{};
}

class Model3DEditor extends ChangeNotifier {
  Model3DEditor({Model3DEngine Function()? engineFactory, required this.onMessage})
    : _factory = engineFactory ?? SceneModel3DEngine.new;

  final Model3DEngine Function() _factory;
  final void Function(String text) onMessage;

  CanvasDocument? doc;
  Model3DTool tool = Model3DTool.modelTransform;
  TransformMode mode = TransformMode.translate;

  final _slots = <String, _Slot>{};
  Model3DLayer? _working;
  String? _workingLayer;
  Model3DLayer? _committed;
  final _frameOnLoad = <String>{};
  _Drag? _drag;
  GizmoAxis? _hoverAxis;
  Timer? _commitTimer;
  int _nextId = 1;
  bool _disposed = false;

  CanvasLayer? get layer {
    final d = doc;
    return d == null || d.layers.isEmpty ? null : d.current;
  }

  /// 当前图层是 3D 图层。
  bool get active => layer?.is3D ?? false;

  /// 当前 3D 图层正在编辑的内容。
  Model3DLayer? get state => active ? _current() : null;

  _Slot? get _slot {
    final l = layer;
    return l == null ? null : _slots[l.id];
  }

  bool get ready => _slot?.ok ?? false;
  String? get error => _slot?.error;
  bool get loading =>
      (_slot?.loading.isNotEmpty ?? false) || (_slot != null && !_slot!.ok && _slot!.error == null);
  bool get dragging => _drag?.moved ?? false;
  bool get overGizmo => _hoverAxis != null;

  Model3DEngine? get engine => ready ? _slot!.engine : null;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 当前图层换了，或者撤销把内容换掉了：重新拿一份来编辑。
  Model3DLayer? _current() {
    final l = layer;
    if (l == null || !l.is3D) return null;
    if (_workingLayer != l.id || !identical(_committed, l.model3d)) {
      _commitTimer?.cancel();
      _workingLayer = l.id;
      _committed = l.model3d;
      _working = l.model3d!.copy();
      _drag = null;
      _hoverAxis = null;
      _attach(l);
    }
    return _working;
  }

  /// 画布的文档变了（选了别的图层、撤销等）时调用。
  void documentChanged() {
    if (active) _current();
  }

  void _attach(CanvasLayer l) {
    final existing = _slots[l.id];
    final slot = existing ?? _Slot(_factory());
    if (existing == null) {
      _slots[l.id] = slot;
      slot.ready = slot.engine.init().then(
        (_) {
          slot.ok = true;
          if (_workingLayer == l.id) _apply();
          _notify();
        },
        onError: (Object e) {
          if (_disposed) return;
          slot.error = e.toString().contains('Impeller') ? tr.unsupported3d : tr.layer3dFailed(e);
          if (_workingLayer == l.id) onMessage(slot.error!);
          _notify();
        },
      );
    } else if (slot.ok) {
      _apply();
    }
  }

  /// 把正在编辑的内容交给渲染，缺的模型去读。
  void _apply() {
    final s = _working, slot = _slot;
    if (s == null || slot == null || !slot.ok) return;
    slot.engine.sync(s);
    for (final m in s.models) {
      if (slot.engine.has(m.id) || slot.loading.contains(m.id) || slot.failed.contains(m.id)) {
        continue;
      }
      _load(slot, m);
    }
  }

  Future<void> _load(_Slot slot, Model3DItem m) async {
    slot.loading.add(m.id);
    _notify();
    try {
      final r = await slot.engine.load(m);
      if (r.warning != null) onMessage(r.warning!);
    } catch (e) {
      slot.failed.add(m.id);
      onMessage(tr.modelReadFailed(m.name, e));
    }
    slot.loading.remove(m.id);
    if (_disposed) return;
    final s = _working;
    if (s != null && identical(slot, _slot)) {
      if (slot.failed.contains(m.id) && _frameOnLoad.remove(m.id)) {
        // 刚导入就读不出来的，从图层里拿掉。
        s.models.removeWhere((e) => e.id == m.id);
        if (s.selectedModel == m.id) s.selectedModel = null;
        slot.engine.sync(s);
      } else if (_frameOnLoad.remove(m.id)) {
        slot.engine.sync(s);
        if (s.models.length == 1) {
          final b = slot.engine.bounds(m.id);
          if (b != null) {
            final size = _canvasSize;
            s.camera.frameBox(b.min, b.max, aspect: size.width / size.height);
          }
        }
        slot.engine.sync(s);
        _commit();
      } else {
        slot.engine.sync(s);
      }
    }
    _notify();
  }

  Size get _canvasSize {
    final d = doc;
    return d == null ? const Size(1, 1) : Size(d.width.toDouble(), d.height.toDouble());
  }

  /// 画布上能直接画这个 3D 图层（模型都读好了）。
  bool canPaintLive(CanvasLayer l) {
    if (l.id != _workingLayer || _working == null) return false;
    final slot = _slots[l.id];
    return slot != null && slot.ok && slot.loading.isEmpty;
  }

  /// 在画布坐标里（0, 0 到画布大小）画正在编辑的 3D 图层。
  void paintLive(Canvas canvas, double pixelRatio) {
    engine?.paint(canvas, _canvasSize, pixelRatio);
  }

  // ------------------------------------------------------------------ 改动和提交

  void _changed() {
    final s = _working;
    if (s != null) engine?.sync(s);
    _notify();
  }

  /// 改完一次：按画布大小渲染，存进图层，记一步撤销。
  void _commit() {
    _commitTimer?.cancel();
    final d = doc, l = layer, s = _working, e = engine;
    if (d == null || l == null || s == null || e == null || l.id != _workingLayer) return;
    if (_slot!.loading.isNotEmpty) return;
    final image = e.renderImage(d.width, d.height);
    final saved = s.copy();
    _committed = saved;
    d.setLayerModel3D(d.selected, saved, image);
  }

  void _commitSoon() {
    _commitTimer?.cancel();
    _commitTimer = Timer(const Duration(milliseconds: 400), _commit);
  }

  /// 保存前把还没提交的改动交上去。
  void flush() {
    if (_commitTimer?.isActive ?? false) _commit();
  }

  // ------------------------------------------------------------------ 官网顶栏的按钮

  void setTool(Model3DTool t) {
    if (tool == t) return;
    tool = t;
    _hoverAxis = null;
    _notify();
  }

  void setMode(TransformMode m) {
    if (mode == m) return;
    mode = m;
    _hoverAxis = null;
    _notify();
  }

  void selectModel(String? id) {
    final s = state;
    if (s == null) return;
    s.selectedModel = id;
    s.selectedBone = null;
    _notify();
  }

  void removeModel(String id) {
    final s = state;
    if (s == null) return;
    s.models.removeWhere((m) => m.id == id);
    if (s.selectedModel == id) {
      s.selectedModel = null;
      s.selectedBone = null;
    }
    _changed();
    _commit();
  }

  /// 官网「Reset」：选中的模型回到原点。
  void resetSelected() {
    final m = state?.selected;
    if (m == null) return;
    m.resetTransform();
    _changed();
    _commit();
  }

  /// 官网「Import」：选文件导入到当前 3D 图层。
  Future<void> pickAndImport() async {
    if (!active) return;
    final files = await openFiles(acceptedTypeGroups: [model3DTypes]);
    final list = <Model3DFile>[];
    for (final f in files) {
      list.add(Model3DFile(f.name, await f.readAsBytes(), path: f.path));
    }
    await importFiles(list);
  }

  /// 导入模型文件（.vrm .glb .gltf .pmx，或者装着它们的 .zip）。
  /// 只有 .pmx 要去磁盘上读贴图，别的格式是同步加进图层的。
  Future<void> importFiles(List<Model3DFile> files) async {
    if (state == null) return;
    final sources = <Model3DSource>[];
    for (final f in files) {
      final source = f.name.toLowerCase().endsWith('.pmx')
          ? await _pmxSource(f)
          : _sourceOf(f.name, f.bytes);
      if (source != null) sources.add(source);
    }
    final s = state;
    if (s == null || sources.isEmpty) return;
    for (final source in sources) {
      final item = Model3DItem(id: 'model-${_nextId++}', source: source);
      s.models.add(item);
      s.selectedModel = item.id;
      s.selectedBone = null;
      _frameOnLoad.add(item.id);
    }
    _apply();
    _notify();
  }

  /// PMX：贴图从它所在的文件夹里按相对路径读（拖进来或选文件时都有路径）。
  Future<Model3DSource?> _pmxSource(Model3DFile f) async {
    final PmxModel model;
    try {
      model = parsePmx(f.bytes);
    } on FormatException catch (e) {
      onMessage(tr.modelReadFailed(f.name, e.message));
      return null;
    }
    final resources = <String, Uint8List>{};
    final path = f.path;
    if (path != null && path.isNotEmpty) {
      final dir = File(path).parent.path;
      for (final i in model.usedTextures) {
        final rel = model.textures[i];
        final key = normalizeResourcePath(rel);
        if (key.isEmpty || resources.containsKey(key)) continue;
        try {
          final file = File('$dir/${rel.replaceAll(r'\', '/')}');
          if (await file.exists()) resources[key] = await file.readAsBytes();
        } catch (_) {
          // 读不了的贴图载入时会提示缺了哪些。
        }
      }
    }
    return Model3DSource(
      name: model3DName(f.name),
      format: Model3DFormat.pmx,
      bytes: f.bytes,
      resources: resources,
    );
  }

  Model3DSource? _sourceOf(String name, Uint8List bytes) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.pmd')) {
      onMessage(tr.unsupportedPmd(name));
      return null;
    }
    if (lower.endsWith('.zip')) {
      final Map<String, Uint8List> files;
      try {
        final archive = ZipDecoder().decodeBytes(bytes);
        files = {
          for (final f in archive.files)
            if (f.isFile) f.name.replaceAll('\\', '/'): Uint8List.fromList(f.content),
        };
      } catch (_) {
        onMessage(tr.invalidZip(name));
        return null;
      }
      final picked = pickModelFromArchive(files);
      if (picked == null) {
        onMessage(tr.zipWithoutModel(name));
        return null;
      }
      return Model3DSource(
        name: picked.name,
        format: picked.format,
        bytes: picked.bytes,
        resources: picked.resources,
      );
    }
    final format = model3DFormatOf(name);
    if (format == null) {
      onMessage(tr.invalidModel(name));
      return null;
    }
    return Model3DSource(name: model3DName(name), format: format, bytes: bytes);
  }

  // ------------------------------------------------------------------ 手柄和骨骼点

  Offset? _toScreen(Vector3 world, View3D v) {
    final p = engine?.project(world, v.canvas);
    return p == null ? null : v.origin + p * v.scale;
  }

  Gizmo? _gizmo(View3D v) {
    final s = _working, e = engine;
    final m = s?.selected;
    if (s == null || e == null || m == null || !e.has(m.id)) return null;
    Vector3 pivot;
    Matrix3 axes;
    if (tool == Model3DTool.pose) {
      final key = s.selectedBone;
      final f = key == null ? null : e.boneFrame(m.id, key);
      if (f == null) return null;
      pivot = f.global.getTranslation();
      axes = f.global.getRotation();
    } else {
      pivot = m.position.clone();
      axes = m.rotation.asRotationMatrix();
    }
    return Gizmo(
      mode: mode,
      pivot: pivot,
      project: (w) => _toScreen(w, v),
      cameraRight: s.camera.right,
      cameraUp: s.camera.up,
      localAxes: axes,
    );
  }

  /// 姿势工具显示的骨骼点（屏幕坐标）。
  List<({String model, Bone3D bone, Offset at})> _bonePoints(View3D v) {
    final s = _working, e = engine;
    if (s == null || e == null) return const [];
    final out = <({String model, Bone3D bone, Offset at})>[];
    for (final m in s.models) {
      for (final b in e.bones(m.id)) {
        final p = _toScreen(b.position, v);
        if (p != null) out.add((model: m.id, bone: b, at: p));
      }
    }
    return out;
  }

  /// 画骨骼点和手柄（屏幕坐标）。
  void paintOverlay(Canvas canvas, View3D v) {
    final s = _working;
    if (!active || s == null || engine == null) return;
    if (tool == Model3DTool.pose) {
      final pts = _bonePoints(v);
      final byKey = {for (final p in pts) '${p.model}/${p.bone.key}': p};
      for (final p in pts) {
        final dim = p.model != s.selectedModel;
        final parent = p.bone.parentKey == null ? null : byKey['${p.model}/${p.bone.parentKey}'];
        if (parent != null) {
          canvas.drawLine(
            parent.at,
            p.at,
            Paint()
              ..strokeWidth = 1.5
              ..color = Colors.white.withValues(alpha: dim ? 0.25 : 0.6),
          );
        }
      }
      for (final p in pts) {
        final selected = p.model == s.selectedModel && p.bone.key == s.selectedBone;
        final dim = p.model != s.selectedModel;
        canvas.drawCircle(p.at, selected ? 7 : 5, Paint()..color = const Color(0xAA000000));
        canvas.drawCircle(
          p.at,
          selected ? 5.5 : 3.5,
          Paint()
            ..color = selected ? gizmoActive : Colors.white.withValues(alpha: dim ? 0.45 : 0.95),
        );
      }
    }
    final d = _drag;
    final g = d?.kind == _DragKind.gizmo ? d!.gizmo : _gizmo(v);
    g?.paint(canvas, active: d?.axis ?? _hoverAxis);
  }

  // ------------------------------------------------------------------ 鼠标

  void hoverAt(Offset p, View3D v) {
    if (_drag != null || !ready) return;
    final axis = _gizmo(v)?.hit(p);
    if (axis != _hoverAxis) {
      _hoverAxis = axis;
      _notify();
    }
  }

  void pointerDown(Offset p, int buttons, View3D v) {
    if (!ready || state == null) return;
    if (buttons & kSecondaryMouseButton != 0) {
      _drag = _Drag(_DragKind.pan, p);
      return;
    }
    if (buttons & kMiddleMouseButton != 0) {
      _drag = _Drag(_DragKind.dolly, p);
      return;
    }
    if (buttons & kPrimaryButton == 0) return;
    final g = _gizmo(v);
    final axis = g?.hit(p);
    if (g != null && axis != null) {
      final s = _working!;
      _drag = _Drag(_DragKind.gizmo, p)
        ..axis = axis
        ..gizmo = g
        ..before = s.copy();
      if (tool == Model3DTool.pose && s.selectedBone != null) {
        _drag!.frame = engine!.boneFrame(s.selectedModel!, s.selectedBone!);
      }
      _notify();
      return;
    }
    _drag = _Drag(_DragKind.orbit, p);
  }

  void pointerMove(Offset p, View3D v) {
    final d = _drag, s = _working;
    if (d == null || s == null) return;
    final delta = p - d.last;
    if (!d.moved && (p - d.start).distance < 3) return;
    d.moved = true;
    d.last = p;
    switch (d.kind) {
      case _DragKind.orbit:
        s.camera.orbit(delta.dx, delta.dy);
      case _DragKind.pan:
        s.camera.pan(delta.dx, delta.dy, v.canvas.height * v.scale);
      case _DragKind.dolly:
        s.camera.dolly(-delta.dy * (s.camera.position - s.camera.target).length * 0.005);
      case _DragKind.gizmo:
        _applyGizmo(d, d.gizmo!.drag(d.axis!, d.start, p));
    }
    _changed();
  }

  void pointerUp(Offset p, View3D v) {
    final d = _drag;
    _drag = null;
    if (d == null) return;
    if (!d.moved && d.kind == _DragKind.orbit) {
      _click(p, v);
    } else if (d.moved) {
      _commit();
    }
    _notify();
  }

  void _click(Offset p, View3D v) {
    final s = _working, e = engine;
    if (s == null || e == null) return;
    if (tool == Model3DTool.pose) {
      ({String model, Bone3D bone, Offset at})? best;
      var bestDist = 12.0;
      for (final b in _bonePoints(v)) {
        final dist = (b.at - p).distance;
        // 同样近时优先选中的模型。
        final bias = b.model == s.selectedModel ? 0.5 : 0;
        if (dist - bias < bestDist) {
          bestDist = dist - bias;
          best = b;
        }
      }
      if (best != null) {
        s.selectedModel = best.model;
        s.selectedBone = best.bone.key;
        _notify();
        return;
      }
    }
    final hit = e.pickModel((p - v.origin) / v.scale, v.canvas);
    if (hit != null) {
      if (s.selectedModel != hit) s.selectedBone = null;
      s.selectedModel = hit;
    } else if (tool == Model3DTool.pose) {
      s.selectedBone = null;
    } else {
      s.selectedModel = null;
      s.selectedBone = null;
    }
    _notify();
  }

  void _applyGizmo(_Drag d, GizmoDelta delta) {
    final s = _working!, before = d.before!;
    final id = before.selectedModel;
    final m = id == null ? null : s.byId(id);
    final m0 = id == null ? null : before.byId(id);
    if (m == null || m0 == null) return;
    if (tool == Model3DTool.modelTransform) {
      switch (delta) {
        case GizmoMove(:final offset):
          m.position = m0.position + offset;
        case GizmoTurn(:final axis, :final angle):
          m.rotation = (Quaternion.axisAngle(axis, angle) * m0.rotation)..normalize();
        case GizmoResize(:final factors):
          m.scale = m0.scale.clone()..multiply(factors);
      }
      return;
    }
    final key = before.selectedBone, f = d.frame;
    if (key == null || f == null) return;
    final pose0 = m0.bones[key] ?? BonePose();
    final BonePose next;
    switch (delta) {
      case GizmoMove(:final offset):
        next = applyWorldOp(
          parentGlobal: f.parentGlobal,
          restLocal: f.restLocal,
          current: pose0,
          worldOp: Matrix4.translation(offset),
        );
      case GizmoTurn(:final axis, :final angle):
        next = applyWorldOp(
          parentGlobal: f.parentGlobal,
          restLocal: f.restLocal,
          current: pose0,
          worldOp: rotationAbout(f.global.getTranslation(), axis, angle),
        );
      case GizmoResize(:final factors):
        next = BonePose.fromMatrix(pose0.matrix * Matrix4.diagonal3(factors) as Matrix4);
    }
    if (next.isIdentity) {
      m.bones.remove(key);
    } else {
      m.bones[key] = next;
    }
  }

  // ------------------------------------------------------------------ 触屏

  /// 两指操作镜头以来动过（抬手时要存一步）。
  bool _touchMoved = false;

  /// 第二根手指按下：第一根手指的拖动作废（拖了一半的变换退回去），改成两指操作镜头。
  /// 第一根手指已经转过的镜头留着，抬手时一起存。
  void touchStart() {
    final d = _drag;
    _drag = null;
    _touchMoved = false;
    if (d != null && d.moved) {
      if (d.kind == _DragKind.gizmo && d.before != null) {
        _working = d.before;
        _changed();
      } else {
        _touchMoved = true;
      }
    }
    _notify();
  }

  /// 两指：中点移动 [pan] 像素平移镜头；两指距离变成原来的 [scale] 倍，
  /// 张开拉近、捏合拉远（和滚轮一样往看的那一点靠近）。
  void touchMove(Offset pan, double scale, View3D v) {
    final s = state;
    if (s == null || !ready) return;
    s.camera.pan(pan.dx, pan.dy, v.canvas.height * v.scale);
    if (scale > 0 && scale != 1) s.camera.zoom(-math.log(scale) / math.log(1.1));
    _touchMoved = true;
    _changed();
  }

  /// 两指都抬起来：动过就存进图层，记一步撤销。
  void touchEnd() {
    if (_touchMoved && state != null && ready) _commit();
    _touchMoved = false;
  }

  /// 滚轮：相机拉近拉远。
  void scroll(double dy) {
    final s = state;
    if (s == null || !ready) return;
    s.camera.zoom(dy > 0 ? 1 : -1);
    _changed();
    _commitSoon();
  }

  /// 官网 3D 的按键：T / P 换工具，WASD QE 移动相机，Esc 取消选中。没用到时返回 false。
  bool key(LogicalKeyboardKey k) {
    final s = state;
    if (s == null) return false;
    if (k == LogicalKeyboardKey.keyT) {
      setTool(Model3DTool.modelTransform);
      return true;
    }
    if (k == LogicalKeyboardKey.keyP) {
      setTool(Model3DTool.pose);
      return true;
    }
    if (k == LogicalKeyboardKey.escape) {
      if (s.selectedBone != null) {
        s.selectedBone = null;
      } else if (s.selectedModel != null) {
        s.selectedModel = null;
      } else {
        return false;
      }
      _notify();
      return true;
    }
    final step = math.max(0.02, (s.camera.position - s.camera.target).length * 0.05);
    final c = s.camera;
    switch (k) {
      case LogicalKeyboardKey.keyW:
        c.dolly(step);
      case LogicalKeyboardKey.keyS:
        c.dolly(-step);
      case LogicalKeyboardKey.keyA:
        c.strafe(-step, 0);
      case LogicalKeyboardKey.keyD:
        c.strafe(step, 0);
      case LogicalKeyboardKey.keyQ:
        c.strafe(0, step);
      case LogicalKeyboardKey.keyE:
        c.strafe(0, -step);
      default:
        return false;
    }
    if (!ready) return true;
    _changed();
    _commitSoon();
    return true;
  }

  /// 画布改了大小：已经能画的 3D 图层按新大小重新渲染（不记撤销）。
  void canvasResized() {
    final d = doc;
    if (d == null) return;
    for (final (i, l) in d.layers.indexed) {
      final slot = _slots[l.id];
      final s = l.id == _workingLayer ? _working : l.model3d;
      if (!l.is3D || slot == null || !slot.ok || slot.loading.isNotEmpty || s == null) continue;
      slot.engine.sync(s);
      d.setLayerModel3D(i, l.model3d!, slot.engine.renderImage(d.width, d.height), save: false);
    }
  }

  /// 给测试和界面看的：图层面板里 3D 图层的说明。
  static String describe(Model3DLayer s) => s.models.isEmpty
      ? tr.empty3d
      : tr.modelNames(s.models.map((m) => m.name).join(tr.listSeparator));

  @override
  void dispose() {
    _disposed = true;
    _commitTimer?.cancel();
    for (final s in _slots.values) {
      s.engine.dispose();
    }
    _slots.clear();
    super.dispose();
  }
}

/// 渲染精度：跟着画布在屏幕上的大小走，太小太大都不划算。
double model3DPixelRatio(double scale, double devicePixelRatio) =>
    (scale * devicePixelRatio).clamp(0.25, 2.0);

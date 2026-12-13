import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:esora/app/app.dart' show buildTheme;
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/canvas_document.dart';
import 'package:esora/features/generate/canvas_editor.dart';
import 'package:esora/features/generate/model3d/gizmo.dart';
import 'package:esora/features/generate/model3d/model3d_editor.dart';
import 'package:esora/features/generate/model3d/model3d_engine.dart';
import 'package:esora/features/generate/model3d/model3d_state.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kPrimaryButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide Matrix4;
import 'package:vector_math/vector_math.dart' hide Colors;

/// 不碰显卡的 3D 渲染：正交投影，画布中心是原点，一个单位 100 像素。
/// 每个模型有两根骨骼：hips 在模型位置，head 在上面 1 个单位。
class FakeEngine implements Model3DEngine {
  final loaded = <String>{};
  Model3DLayer? last;
  int renders = 0;

  @override
  Future<void> init() async {}

  @override
  Future<Model3DLoadResult> load(Model3DItem item) async {
    if (item.name.startsWith('bad')) throw StateError('坏文件');
    loaded.add(item.id);
    return const Model3DLoadResult();
  }

  @override
  bool has(String modelId) => loaded.contains(modelId);

  @override
  void sync(Model3DLayer state) {
    loaded.removeWhere((id) => state.byId(id) == null);
    last = state.copy();
  }

  @override
  void paint(ui.Canvas canvas, ui.Size size, double pixelRatio) {
    canvas.drawRect(ui.Offset.zero & size, ui.Paint()..color = const ui.Color(0x2200FF00));
  }

  @override
  ui.Image renderImage(int width, int height) {
    renders++;
    return CanvasDocument.blank(width, height);
  }

  @override
  ui.Offset? project(Vector3 world, ui.Size size) =>
      ui.Offset(size.width / 2 + world.x * 100, size.height / 2 - world.y * 100);

  @override
  Ray rayAt(ui.Offset point, ui.Size size) => Ray.originDirection(Vector3.zero(), Vector3(0, 0, 1));

  Model3DItem? _item(String id) => last?.byId(id);

  @override
  List<Bone3D> bones(String modelId) {
    final m = _item(modelId);
    if (m == null) return const [];
    return [
      Bone3D(key: 'hips', position: m.position.clone()),
      Bone3D(key: 'head', position: m.position + Vector3(0, 1, 0), parentKey: 'hips'),
    ];
  }

  @override
  BoneFrame? boneFrame(String modelId, String boneKey) {
    final m = _item(modelId);
    if (m == null) return null;
    final rest = Matrix4.translation(boneKey == 'head' ? Vector3(0, 1, 0) : Vector3.zero());
    final parent = Matrix4.translation(m.position);
    final local = rest * (m.bones[boneKey]?.matrix ?? Matrix4.identity()) as Matrix4;
    return BoneFrame(parentGlobal: parent, restLocal: rest, global: parent * local as Matrix4);
  }

  @override
  String? pickModel(ui.Offset point, ui.Size size) {
    for (final m in last?.models ?? const <Model3DItem>[]) {
      final p = project(m.position, size)!;
      if ((p - point).distance < 50) return m.id;
    }
    return null;
  }

  @override
  ({Vector3 min, Vector3 max})? bounds(String modelId) =>
      (min: Vector3(-0.3, 0, -0.1), max: Vector3(0.3, 1.6, 0.1));

  @override
  void dispose() {}
}

const _view = (origin: Offset.zero, scale: 1.0, canvas: Size(400, 300));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('3D 图层的数据', () {
    test('相机：转、平移、远近都绕着看的那一点，取景把东西放进画面', () {
      final c = Camera3D(position: Vector3(0, 1, -3), target: Vector3(0, 1, 0));
      expect(c.right.x, closeTo(1, 1e-5), reason: 'flutter_scene 左手系：朝 +Z 看时右边是 +X');
      c.orbit(100, 0);
      expect((c.position - c.target).length, closeTo(3, 1e-5));
      expect(c.position.x, lessThan(0), reason: '往右拖，相机往左绕');
      c.orbit(0, 50);
      expect(c.position.y, greaterThan(1), reason: '往下拖，相机往上绕');
      final before = c.target.clone();
      c.pan(10, 0, 300);
      expect(c.target.x, isNot(closeTo(before.x, 1e-5)));
      expect((c.position - c.target).length, closeTo(3, 1e-5));
      c.zoom(-1);
      expect((c.position - c.target).length, closeTo(3 / 1.1, 1e-5));
      c.frameBox(Vector3(-0.3, 0, -0.1), Vector3(0.3, 1.6, 0.1), aspect: 0.75);
      expect(c.target, Vector3(0, 0.8, 0));
      // 高 1.6、竖直视角 30°：至少要 0.8 / tan(15°) ≈ 3 远。
      expect((c.position - c.target).length, inInclusiveRange(3.0, 4.0));
      expect(c.position.y, closeTo(0.8, 1e-5), reason: '取景时放平');
    });

    test('复制出来的互不影响（撤销栈靠这个）', () {
      final s = Model3DLayer(
        models: [
          Model3DItem(
            id: 'a',
            source: Model3DSource(name: 'a', format: Model3DFormat.glb, bytes: Uint8List(1)),
          ),
        ],
      );
      final c = s.copy();
      s.models.first.position.x = 5;
      s.models.first.bones['hips'] = BonePose(translation: Vector3(1, 0, 0));
      s.camera.position.y = 9;
      expect(c.models.first.position.x, 0);
      expect(c.models.first.bones, isEmpty);
      expect(c.camera.position.y, isNot(9));
      expect(identical(c.models.first.source, s.models.first.source), true);
    });

    test('骨骼：世界坐标里转和移，换成本地的姿势', () {
      // 父节点在 (1, 0, 0) 并绕 Y 转了 90°；骨骼原始位置在父节点 +X 方向 1。
      final parent = Matrix4.compose(
        Vector3(1, 0, 0),
        Quaternion.axisAngle(Vector3(0, 1, 0), math.pi / 2),
        Vector3.all(1),
      );
      final rest = Matrix4.translation(Vector3(1, 0, 0));
      final global = parent * rest as Matrix4;
      final pivot = global.getTranslation();
      final turned = applyWorldOp(
        parentGlobal: parent,
        restLocal: rest,
        current: BonePose(),
        worldOp: rotationAbout(pivot, Vector3(1, 0, 0), math.pi / 2),
      );
      final after = parent * (rest * turned.matrix) as Matrix4;
      expect((after.getTranslation() - pivot).length, closeTo(0, 1e-4), reason: '绕自己转，位置不变');
      final yAxis = after.getRotation().transform(Vector3(0, 1, 0));
      expect(yAxis.z, closeTo(1, 1e-4), reason: '世界 X 轴转 90° 后 Y 朝 +Z');
      final moved = applyWorldOp(
        parentGlobal: parent,
        restLocal: rest,
        current: BonePose(),
        worldOp: Matrix4.translation(Vector3(0, 0.5, 0)),
      );
      final after2 = parent * (rest * moved.matrix) as Matrix4;
      expect((after2.getTranslation() - (pivot + Vector3(0, 0.5, 0))).length, closeTo(0, 1e-4));
    });

    test('格式和文件名', () {
      expect(model3DFormatOf('A.VRM'), Model3DFormat.vrm);
      expect(model3DFormatOf('x.glb'), Model3DFormat.glb);
      expect(model3DFormatOf('x.pmx'), Model3DFormat.pmx);
      expect(model3DFormatOf('x.pmd'), isNull);
      expect(model3DName(r'C:\m\Seed-san.vrm'), 'Seed-san');
      final picked = pickModelFromArchive({
        'pack/scene.gltf': Uint8List(2),
        'pack/scene.bin': Uint8List(3),
        'pack/tex/a.png': Uint8List(4),
        'other/readme.txt': Uint8List(1),
      })!;
      expect(picked.format, Model3DFormat.gltf);
      expect(picked.name, 'scene');
      expect(picked.resources.keys, unorderedEquals(['scene.bin', 'tex/a.png']));
    });
  });

  group('手柄', () {
    // 正交投影：中心 (200, 150)，一个单位 100 像素，相机从 -Z 看过去。
    Gizmo make(TransformMode mode) => Gizmo(
      mode: mode,
      pivot: Vector3.zero(),
      project: (w) => Offset(200 + w.x * 100, 150 - w.y * 100),
      cameraRight: Vector3(1, 0, 0),
      cameraUp: Vector3(0, 1, 0),
    );

    test('移动：点到 X 轴，往右拖 50 像素就是沿 X 移 0.5', () {
      final g = make(TransformMode.translate);
      expect(g.hit(const Offset(270, 150)), GizmoAxis.x);
      expect(g.hit(const Offset(200, 80)), GizmoAxis.y);
      expect(g.hit(const Offset(200, 150)), GizmoAxis.center);
      expect(g.hit(const Offset(320, 260)), isNull);
      final d = g.drag(GizmoAxis.x, const Offset(270, 150), const Offset(320, 170)) as GizmoMove;
      expect(d.offset.x, closeTo(0.5, 1e-5));
      expect(d.offset.y, closeTo(0, 1e-5));
      final free = g.drag(GizmoAxis.center, const Offset(200, 150), const Offset(220, 130));
      expect((free as GizmoMove).offset.y, closeTo(0.2, 1e-5));
    });

    test('旋转：沿 Z 环拖，转的方向跟着鼠标', () {
      final g = make(TransformMode.rotate);
      // Z 轴朝着屏幕里外，它的环在屏幕上是个圆；取 45° 那一点（不在另外两个环上）。
      final r = 0.8 / math.sqrt2;
      final start = Offset(200 + r * 100, 150 - r * 100);
      expect(g.hit(start), GizmoAxis.z);
      final d = g.drag(GizmoAxis.z, start, const Offset(200, 70)) as GizmoTurn;
      // 把环上那一点按算出来的角度转，投影后应该到鼠标那里（90° 处）。
      // 用矩阵转（和画骨骼、模型用的 Matrix4.compose 一样；Quaternion.rotated 方向是反的）。
      final q = Quaternion.axisAngle(
        d.axis,
        d.angle,
      ).asRotationMatrix().transform(Vector3(r, r, 0));
      expect(
        Offset(200 + q.x * 100, 150 - q.y * 100),
        offsetMoreOrLessEquals(const Offset(200, 70), epsilon: 1e-4),
      );
    });

    test('缩放：沿轴拖一个手柄长度是 2 倍，中间等比', () {
      final g = make(TransformMode.scale);
      final d = g.drag(GizmoAxis.x, const Offset(280, 150), const Offset(360, 150)) as GizmoResize;
      expect(d.factors.x, closeTo(2, 1e-5));
      expect(d.factors.y, 1);
      final u =
          g.drag(GizmoAxis.center, const Offset(200, 150), const Offset(240, 110)) as GizmoResize;
      expect(u.factors.x, closeTo(1.5, 1e-5));
      expect(u.factors.z, closeTo(1.5, 1e-5));
    });
  });

  group('3D 图层编辑', () {
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
    }

    testWidgets('导入、取景、拖手柄移动、撤销', (tester) async {
      final messages = <String>[];
      final engine = FakeEngine();
      final doc = CanvasDocument(400, 300)
        ..addLayer(save: false)
        ..clearHistory();
      final ed = Model3DEditor(engineFactory: () => engine, onMessage: messages.add)..doc = doc;
      doc.addListener(ed.documentChanged);
      doc.addLayer(model3d: Model3DLayer());
      await settle(tester);
      expect(ed.active, true);
      expect(ed.ready, true);

      ed.importFiles([Model3DFile('girl.glb', Uint8List(4)), Model3DFile('m.pmd', Uint8List(4))]);
      await settle(tester);
      expect(messages, hasLength(1));
      expect(messages.single, contains('还不支持 PMD'));
      final layer = doc.current;
      expect(layer.model3d!.models.map((m) => m.name), ['girl']);
      expect(layer.model3d!.camera.target, Vector3(0, 0.8, 0), reason: '第一个模型导入后取景');
      expect(engine.renders, 1);
      expect(doc.canUndo, true);

      // 读不出来的模型拿掉并提示。
      ed.importFiles([Model3DFile('bad.glb', Uint8List(4))]);
      await settle(tester);
      expect(messages.last, contains('读不出「bad」'));
      expect(ed.state!.models.length, 1);

      // 模型在画布中心 (200, 150)，X 轴手柄末端在 (280, 150)。
      ed.selectModel(ed.state!.models.first.id);
      ed.pointerDown(const Offset(270, 150), kPrimaryButton, _view);
      ed.pointerMove(const Offset(300, 150), _view);
      ed.pointerMove(const Offset(320, 150), _view);
      ed.pointerUp(const Offset(320, 150), _view);
      expect(doc.current.model3d!.models.first.position.x, closeTo(0.5, 1e-5));
      expect(engine.renders, 2);

      doc.undo();
      expect(ed.state!.models.first.position.x, 0, reason: '撤销后编辑的内容跟着回去');
      doc.redo();
      expect(ed.state!.models.first.position.x, closeTo(0.5, 1e-5));
      ed.dispose();
    });

    testWidgets('姿势：点骨骼点选中，转骨骼；空白处拖是转镜头', (tester) async {
      final engine = FakeEngine();
      final doc = CanvasDocument(400, 300)
        ..addLayer(save: false)
        ..clearHistory();
      final ed = Model3DEditor(engineFactory: () => engine, onMessage: (_) {})..doc = doc;
      doc.addListener(ed.documentChanged);
      doc.addLayer(model3d: Model3DLayer());
      await settle(tester);
      ed.importFiles([Model3DFile('a.vrm', Uint8List(4))]);
      await settle(tester);

      expect(ed.key(LogicalKeyboardKey.keyP), true);
      expect(ed.tool, Model3DTool.pose);
      // head 骨骼在 (200, 50)。
      ed.pointerDown(const Offset(203, 52), kPrimaryButton, _view);
      ed.pointerUp(const Offset(203, 52), _view);
      expect(ed.state!.selectedBone, 'head');

      ed.setMode(TransformMode.rotate);
      // Z 环在 head (200, 50) 周围半径 80 像素；从 45° 那点拖到正上方，转 45°。
      final k = 80 / math.sqrt2;
      ed.pointerDown(Offset(200 + k, 50 - k), kPrimaryButton, _view);
      ed.pointerMove(const Offset(230, -20), _view);
      ed.pointerMove(const Offset(200, -30), _view);
      ed.pointerUp(const Offset(200, -30), _view);
      final pose = doc.current.model3d!.models.first.bones['head']!;
      expect(pose.rotation.radians, closeTo(math.pi / 4, 1e-4));
      expect(pose.translation.length, closeTo(0, 1e-4), reason: '绕骨骼自己转，位置不动');

      final camBefore = ed.state!.camera.position.clone();
      ed.pointerDown(const Offset(380, 280), kPrimaryButton, _view);
      ed.pointerMove(const Offset(360, 280), _view);
      ed.pointerUp(const Offset(360, 280), _view);
      expect(ed.state!.camera.position, isNot(camBefore));
      expect(ed.key(LogicalKeyboardKey.keyB), false, reason: '3D 图层上画笔快捷键不管用');
      ed.dispose();
    });

    testWidgets('触屏两指：拖了一半的手柄退回去，两指平移镜头、张开拉近，抬手记一步撤销', (tester) async {
      final engine = FakeEngine();
      final doc = CanvasDocument(400, 300)
        ..addLayer(save: false)
        ..clearHistory();
      final ed = Model3DEditor(engineFactory: () => engine, onMessage: (_) {})..doc = doc;
      doc.addListener(ed.documentChanged);
      doc.addLayer(model3d: Model3DLayer());
      await settle(tester);
      ed.importFiles([Model3DFile('girl.glb', Uint8List(4))]);
      await settle(tester);
      ed.selectModel(ed.state!.models.first.id);

      // 第一根手指拖 X 轴手柄，拖到一半第二根手指按下。
      ed.pointerDown(const Offset(270, 150), kPrimaryButton, _view);
      ed.pointerMove(const Offset(320, 150), _view);
      expect(ed.state!.models.first.position.x, closeTo(0.5, 1e-5));
      ed.touchStart();
      expect(ed.state!.models.first.position.x, 0, reason: '拖了一半的移动退回去');

      final cam = ed.state!.camera;
      final target0 = cam.target.clone();
      final right = cam.right.clone();
      final dist0 = (cam.position - cam.target).length;
      ed.touchMove(const Offset(40, 0), 1, _view);
      expect((cam.target - target0).dot(right), lessThan(0), reason: '两指往右，镜头往左，画面跟着手指走');
      ed.touchMove(Offset.zero, 2, _view);
      expect((cam.position - cam.target).length, closeTo(dist0 / 2, 1e-4), reason: '两指距离变两倍，拉近一半');

      final renders = engine.renders;
      ed.touchEnd();
      expect(engine.renders, renders + 1, reason: '抬手存一步');
      expect(doc.current.model3d!.models.first.position.x, 0);
      doc.undo();
      expect(ed.state!.camera.target, target0, reason: '撤销一步镜头回去');
      ed.dispose();
    });

    testWidgets('画布：3D 图层上两指操作的是镜头', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final engine = FakeEngine();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: CanvasEditor(
            width: 64,
            height: 64,
            prefs: CanvasPrefs(layerPanelOpen: true),
            model3dEngine: () => engine,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byTooltip('添加 3D 模型图层'));
      await settle(tester);
      final before = engine.last!.camera;
      final dist0 = (before.position - before.target).length;
      const c = Offset(600, 450);
      final a = await tester.startGesture(c - const Offset(40, 0), kind: PointerDeviceKind.touch);
      await tester.pump();
      final b = await tester.startGesture(c + const Offset(40, 0), kind: PointerDeviceKind.touch);
      await tester.pump();
      for (var i = 1; i <= 4; i++) {
        await a.moveTo(c - Offset(40 + 10.0 * i, 0));
        await b.moveTo(c + Offset(40 + 10.0 * i, 0));
        await tester.pump();
      }
      await a.up();
      await b.up();
      await settle(tester);
      final after = engine.last!.camera;
      expect((after.position - after.target).length, closeTo(dist0 / 2, 1e-3));
      expect(tester.takeException(), isNull);
    });

    testWidgets('画布：加 3D 图层后工具栏换成 3D 工具，图层上标着 3D', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final engine = FakeEngine();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: CanvasEditor(
            width: 64,
            height: 64,
            prefs: CanvasPrefs(layerPanelOpen: true),
            model3dEngine: () => engine,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byTooltip('画笔（B）'), findsOneWidget);
      await tester.tap(find.byTooltip('添加 3D 模型图层'));
      await settle(tester);
      expect(find.byTooltip('画笔（B）'), findsNothing);
      expect(find.byTooltip('模型变换（T）'), findsOneWidget);
      expect(find.byTooltip('姿势（P）'), findsOneWidget);
      expect(find.text('导入'), findsOneWidget);
      expect(find.text('3D'), findsOneWidget);
      expect(find.textContaining('点「导入」加一个模型'), findsOneWidget);

      // 选回普通图层（面板里排在最下面），工具栏换回来。
      await tester.tap(find.byType(RawImage).last);
      await settle(tester);
      expect(find.byTooltip('画笔（B）'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

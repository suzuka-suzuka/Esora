import 'dart:math';
import 'dart:ui' as ui;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:esora/app/app.dart' show buildTheme;
import 'package:esora/core/canvas_pixels.dart';
import 'package:esora/core/inpaint.dart' show encodePng;
import 'package:esora/core/mask_grid.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/touch.dart';
import 'package:esora/features/generate/canvas_document.dart';
import 'package:esora/features/generate/canvas_editor.dart';
import 'package:esora/features/generate/widgets.dart' show SquareButton;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Uint8List _solid(int width, int height, List<int> rgba) {
  final out = Uint8List(width * height * 4);
  for (var i = 0; i < out.length; i += 4) {
    out.setRange(i, i + 4, rgba);
  }
  return out;
}

List<int> _px(Uint8List rgba, int width, int x, int y) {
  final i = (y * width + x) * 4;
  return rgba.sublist(i, i + 4);
}

Future<Uint8List> _decodePixels(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  return readPixels((await codec.getNextFrame()).image);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('画布的像素算法', () {
    test('填充：只填连在一起、颜色相近的像素；容差按 RGBA 距离算', () {
      // 4 × 3：中间一列是墙，左右两块分开。
      final px = _solid(4, 3, [255, 255, 255, 255]);
      for (var y = 0; y < 3; y++) {
        px.setRange((y * 4 + 1) * 4, (y * 4 + 1) * 4 + 4, [0, 0, 0, 255]);
      }
      // 右边有一点和白色差 10。
      px.setRange((0 * 4 + 3) * 4, (0 * 4 + 3) * 4 + 4, [245, 255, 255, 255]);
      expect(floodFill(px, 4, 3, 2, 1, (255, 0, 0, 255), 0), true);
      expect(_px(px, 4, 2, 0), [255, 0, 0, 255]);
      expect(_px(px, 4, 3, 2), [255, 0, 0, 255]);
      expect(_px(px, 4, 3, 0), [245, 255, 255, 255], reason: '差 10 超过容差 0');
      expect(_px(px, 4, 0, 0), [255, 255, 255, 255], reason: '墙另一边不填');
      expect(_px(px, 4, 1, 1), [0, 0, 0, 255]);

      final px2 = _solid(4, 1, [255, 255, 255, 255])..setRange(12, 16, [245, 255, 255, 255]);
      floodFill(px2, 4, 1, 0, 0, (0, 0, 255, 255), 15);
      expect(_px(px2, 4, 3, 0), [0, 0, 255, 255]);
      // 起点已经是这个颜色时什么都不做。
      expect(floodFill(px2, 4, 1, 0, 0, (0, 0, 255, 255), 15), false);
    });

    test('HSV 调整：色相转 120° 红变绿，饱和度 -100 变灰，全透明的不动', () {
      final px = Uint8List.fromList([255, 0, 0, 255, 10, 20, 30, 0]);
      expect(_px(adjustHsv(px, 120, 0, 0), 2, 0, 0), [0, 255, 0, 255]);
      expect(_px(adjustHsv(px, 0, -100, 0), 2, 0, 0), [255, 255, 255, 255]);
      expect(_px(adjustHsv(px, 0, 0, -50), 2, 0, 0), [128, 0, 0, 255]);
      expect(_px(adjustHsv(px, 120, 0, 0), 2, 1, 0), [10, 20, 30, 0]);
    });

    test('裁到最近的合法尺寸：两边平均裁到 64 的倍数', () {
      expect(cropToMultiple(832, 1216, 64), (top: 0, left: 0, right: 0, bottom: 0));
      expect(cropToMultiple(1000, 1500, 64), (top: -14, left: -20, right: -20, bottom: -14));
      expect(cropToMultiple(1001, 64, 64), (top: 0, left: -21, right: -20, bottom: 0));
    });

    test('[ ] 改笔刷大小的步长', () {
      expect(brushSizeStep(20, up: true), 30);
      expect(brushSizeStep(3, up: true), 5);
      expect(brushSizeStep(100, up: true), 150);
      expect(brushSizeStep(20, up: false), 15);
      expect(brushSizeStep(5, up: false), 1);
      expect(brushSizeStep(60, up: false), 35);
    });

    test('读出的像素不预乘透明度，写回去再读一样', () async {
      final px = Uint8List.fromList([200, 100, 50, 128, 0, 0, 0, 0]);
      final back = await readPixels(await imageFromPixels(px, 2, 1));
      for (var i = 0; i < px.length; i++) {
        expect((back[i] - px[i]).abs() <= 1, true, reason: '第 $i 个：${back[i]} / ${px[i]}');
      }
    });
  });

  group('画布图层', () {
    ui.Image redSquare(int w, int h) => CanvasDocument.render(
      w,
      h,
      (c) => c.drawRect(const Rect.fromLTWH(0, 0, 2, 2), Paint()..color = const Color(0xFFFF0000)),
    );

    test('加图层、撤销重做、挪动、删除', () {
      final doc = CanvasDocument(4, 4)..addLayer(save: false);
      doc.clearHistory();
      expect(doc.canUndo, false);
      final blank = doc.current.image;
      doc.setLayerImage(0, redSquare(4, 4));
      doc.addLayer();
      expect(doc.layers.length, 2);
      expect(doc.selected, 1, reason: '新图层加在最上面并选中');
      doc.undo();
      expect(doc.layers.length, 1);
      doc.undo();
      expect(identical(doc.current.image, blank), true);
      expect(doc.canUndo, false);
      doc
        ..redo()
        ..redo();
      expect(doc.layers.length, 2);
      final top = doc.layers[1].id;
      doc.moveLayer(1, 0);
      expect(doc.layers[0].id, top);
      expect(doc.selected, 0, reason: '选中的图层跟着挪');
      doc.removeLayer(0);
      expect(doc.layers.length, 1);
      doc.removeLayer(0);
      expect(doc.layers.length, 1, reason: '只剩一个不让删');
    });

    test('没记撤销的改动可以退回最后一步', () {
      final doc = CanvasDocument(4, 4)..addLayer(save: false);
      doc.clearHistory();
      final blank = doc.current.image;
      doc.setLayerImage(0, redSquare(4, 4), save: false);
      doc.revert();
      expect(identical(doc.current.image, blank), true);
    });

    test('改画布大小：四边挪动后内容位置不变，撤销记录清空', () async {
      final doc = CanvasDocument(4, 4)..addLayer(image: redSquare(4, 4), save: false);
      doc
        ..clearHistory()
        ..addLayer();
      doc.shiftEdges((top: 1, left: 1, right: -1, bottom: 0));
      expect((doc.width, doc.height), (4, 5));
      expect(doc.canUndo, false);
      final px = await readPixels(doc.composite());
      expect(_px(px, 4, 1, 1), [255, 0, 0, 255]);
      expect(_px(px, 4, 2, 2), [255, 0, 0, 255]);
      expect(_px(px, 4, 0, 0)[3], 0);
      expect(_px(px, 4, 3, 3)[3], 0);
      final png = await doc.encodePng();
      final codec = await ui.instantiateImageCodec(png);
      final image = (await codec.getNextFrame()).image;
      expect((image.width, image.height), (4, 5));
    });

    test('拖边改大小记一步撤销：撤销回到原来的大小和内容，重做再变回来', () async {
      final doc = CanvasDocument(4, 4)..addLayer(image: redSquare(4, 4), save: false);
      doc.clearHistory();
      doc.shiftEdges((top: 0, left: 2, right: 0, bottom: 1), undoable: true);
      expect((doc.width, doc.height), (6, 5));
      expect(doc.canUndo, true);
      doc.undo();
      expect((doc.width, doc.height), (4, 4));
      expect((doc.current.image.width, doc.current.image.height), (4, 4));
      doc.redo();
      expect((doc.width, doc.height), (6, 5));
      final px = await readPixels(doc.composite());
      expect(_px(px, 6, 1, 0)[3], 0, reason: '左边加出来的是透明的');
      expect(_px(px, 6, 2, 0), [255, 0, 0, 255]);
    });

    test('蒙版跟着改大小：原来的格子位置不变，扩出来的地方连同往里一格涂上', () {
      final grid = MaskGrid(4, 3)..cells[1 * 4 + 1] = 1;
      final out = grid.shifted(0, 2, 1, 0, fillNew: true);
      expect((out.width, out.height), (7, 3));
      expect(out.at(3, 1), true, reason: '原来 (1, 1) 挪到 (3, 1)');
      for (var y = 0; y < 3; y++) {
        expect(
          [for (var x = 0; x < 7; x++) out.at(x, y) ? 1 : 0],
          [1, 1, 1, y == 1 ? 1 : 0, 0, 1, 1],
        );
      }
      final cropped = grid.shifted(-1, -1, 0, 0, fillNew: true);
      expect((cropped.width, cropped.height), (3, 2));
      expect(cropped.at(0, 0), true, reason: '裁掉的边不涂');
      expect(cropped.cells.where((c) => c != 0).length, 1);
    });

    test('圆形蒙版笔刷照官网取格：大小 2 是 3×3，大小 4 是 5×5 去掉四角', () {
      int count(double size) =>
          (MaskGrid(20, 20)..stamp(10.3, 10.7, size)).cells.where((c) => c != 0).length;
      expect(count(1), 9);
      expect(count(2), 9);
      expect(count(4), 21);
      final g = MaskGrid(20, 20)..stamp(10.3, 10.7, 4);
      expect(g.at(10, 10), true, reason: '以鼠标所在的格子为中心');
      expect(g.at(12, 11), true);
      expect(g.at(12, 12), false);
      expect(g.at(8, 8), false);
      final sq = MaskGrid(20, 20)..stamp(10.3, 10.7, 4, square: true);
      expect(sq.cells.where((c) => c != 0).length, 16);
    });

    test('保存过的画布按输出图片记住图层', () async {
      final doc = CanvasDocument(4, 4)..addLayer(image: redSquare(4, 4), save: false);
      doc.current.opacity = 0.5;
      doc.addLayer();
      final png = await doc.encodePng();
      CanvasCache.put(png, doc.snapshot());
      doc.layers.first.opacity = 1;
      final again = CanvasDocument.fromSnapshot(CanvasCache.get(png)!);
      expect(again.layers.length, 2);
      expect(again.layers.first.opacity, 0.5);
      expect(again.layers.last.opacity, 1);
      expect(again.selected, 1);
      expect(again.canUndo, false);
      expect(CanvasCache.get(Uint8List.fromList([1, 2, 3])), isNull);
    });
  });

  group('画布编辑器', () {
    Future<Future<Uint8List?> Function()> pumpEditor(WidgetTester tester, CanvasPrefs prefs) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Uint8List? result;
      var done = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async {
                    result = await openCanvasEditor(context, width: 64, height: 64, prefs: prefs);
                    done = true;
                  },
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );
      return () async {
        await tester.tap(find.text('保存并关闭'));
        for (var i = 0; i < 50 && !done; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
          await tester.pump();
        }
        return result;
      };
    }

    Future<void> open(WidgetTester tester) async {
      await tester.pump();
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.byType(CanvasEditor), findsOneWidget);
    }

    Future<void> drag(WidgetTester tester, Offset from, Offset to) async {
      final g = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      );
      for (var i = 1; i <= 5; i++) {
        await g.moveTo(Offset.lerp(from, to, i / 5)!);
        await tester.pump();
      }
      await g.up();
      await tester.pump();
    }

    // 64 × 64 的画布放大放在视口（整个窗口）中间。
    Offset canvasPoint(WidgetTester tester, double x, double y) {
      const view = Size(1200, 900);
      final scale = min(view.width / 64, view.height / 64) * 0.86;
      final origin = view.center(Offset.zero) - Offset(32 * scale, 32 * scale);
      return origin + Offset(x, y) * scale;
    }

    /// 等填充这类要读写像素的操作做完。
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
    }

    testWidgets('混合拖放只把图片加到新图层，保存后保留图片内容', (tester) async {
      final save = await pumpEditor(tester, CanvasPrefs(layerPanelOpen: true));
      await open(tester);
      final png = encodePng(_solid(64, 64, [255, 0, 0, 255]), 64, 64);
      final target = tester.widget<DropTarget>(find.byType(DropTarget));
      target.onDragDone!(
        DropDoneDetails(
          files: [
            DropItemFile('archive.zip'),
            DropItemFile.fromData(png, path: 'image.PNG'),
          ],
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await settle(tester);
      expect(find.byTooltip('删除图层'), findsNWidgets(2));
      final result = await save();
      final pixels = await tester.runAsync(() => _decodePixels(result!));
      expect(_px(pixels!, 64, 32, 32), [255, 0, 0, 255]);
    });

    testWidgets('手机图层面板新增绘图图层后可以保存并恢复选中位置', (tester) async {
      final save = await pumpEditor(tester, CanvasPrefs());
      tester.view.physicalSize = const Size(392, 850);
      await open(tester);
      await tester.tap(find.byTooltip('图层'));
      await tester.pumpAndSettle();
      expect(find.text('图层 1'), findsOneWidget);
      await tester.tap(find.byTooltip('添加图层'));
      await tester.pumpAndSettle();
      final result = await save();
      final snapshot = CanvasCache.get(result!)!;
      expect(snapshot.layers.length, 2);
      expect(snapshot.selected, 1);
    });

    testWidgets('手机宽度：撤销、重做在顶上那条，底部工具条可以左右滑', (tester) async {
      tester.view.physicalSize = const Size(392, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final whitePng = encodePng(_solid(64, 64, [255, 255, 255, 255]), 64, 64);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => openCanvasMaskEditor(
                    context,
                    image: whitePng,
                    baseImageProvider: MemoryImage(whitePng),
                    width: 64,
                    height: 64,
                    maskCanvasWidth: 64,
                    maskCanvasHeight: 64,
                    canvasPrefs: CanvasPrefs(),
                    maskPrefs: MaskPrefs(brushSize: 2),
                  ),
                  child: const Text('打开蒙版模式'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开蒙版模式'));
      await settle(tester);
      VoidCallback? undo() => tester
          .widget<SquareButton>(
            find.ancestor(of: find.byIcon(Icons.undo), matching: find.byType(SquareButton)),
          )
          .onPressed;
      expect(find.byTooltip('撤销').hitTestable(), findsOneWidget);
      expect(find.byTooltip('撤销（Ctrl+Z）'), findsNothing, reason: '底部工具条里不再重复放');
      expect(find.byTooltip('重做').hitTestable(), findsOneWidget);
      expect(undo(), isNull);

      const center = Offset(196, 425);
      await drag(tester, center - const Offset(40, 0), center + const Offset(40, 0));
      expect(undo(), isNotNull);
      await tester.tap(find.byTooltip('撤销'));
      await tester.pump();
      expect(undo(), isNull);

      // 底部工具条比屏幕宽，横着滑到最右边能看到蒙版尺寸。
      expect(find.byType(SingleChildScrollView), findsWidgets);
      await tester.tap(find.byTooltip('关闭（不保存）'));
      await settle(tester);
    });

    testWidgets('画一笔后保存：画到的地方是黑色，别处透明', (tester) async {
      final save = await pumpEditor(tester, CanvasPrefs(drawSize: 10));
      await open(tester);
      await drag(tester, canvasPoint(tester, 10, 32), canvasPoint(tester, 54, 32));
      final png = await save();
      expect(png, isNotNull);
      final px = await tester.runAsync(() => _decodePixels(png!));
      expect(_px(px!, 64, 32, 32), [0, 0, 0, 255]);
      expect(_px(px, 64, 32, 5)[3], 0);
    });

    testWidgets('缩小以后一笔的粗细不变，按图片像素算', (tester) async {
      final save = await pumpEditor(tester, CanvasPrefs(drawSize: 10));
      await open(tester);
      final c = canvasPoint(tester, 32, 32);
      final mouse = TestPointer(7, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(mouse.hover(c));
      // 滚轮 8 格，缩到四成多。
      for (var i = 0; i < 8; i++) {
        await tester.sendEventToBinding(mouse.scroll(const Offset(0, 20)));
      }
      await tester.pump();
      await drag(tester, c - const Offset(20, 0), c + const Offset(20, 0));
      final png = await save();
      final px = await tester.runAsync(() => _decodePixels(png!));
      final thick = [for (var y = 0; y < 64; y++) y].where((y) => _px(px!, 64, 32, y)[3] > 127);
      expect(thick.length, closeTo(10, 1));
    });

    testWidgets('触屏两指：不画东西，改成缩放；之后画的一笔按新的缩放落点', (tester) async {
      final save = await pumpEditor(tester, CanvasPrefs(drawSize: 4));
      await open(tester);
      final c = canvasPoint(tester, 32, 32);
      final a = await tester.startGesture(c - const Offset(40, 0), kind: PointerDeviceKind.touch);
      await tester.pump();
      final b = await tester.startGesture(c + const Offset(40, 0), kind: PointerDeviceKind.touch);
      await tester.pump();
      // 两指捏到一半距离：以中心缩小一半。
      for (var i = 1; i <= 4; i++) {
        await a.moveTo(c - Offset(40 - 5.0 * i, 0));
        await b.moveTo(c + Offset(40 - 5.0 * i, 0));
        await tester.pump();
      }
      await a.up();
      await b.up();
      await tester.pump();
      // 缩小一半后，画布 (32, 20) 那一点在中心往上 12 个画布像素 × 新缩放的位置。
      final scale = min(1200 / 64, 900 / 64) * 0.86 / 2;
      final target = c + Offset(0, -12 * scale);
      await drag(tester, target - const Offset(1, 0), target + const Offset(1, 0));
      final png = await save();
      final px = await tester.runAsync(() => _decodePixels(png!));
      expect(_px(px!, 64, 32, 20)[3], greaterThan(50), reason: '新的一笔落在缩小后的位置');
      expect(_px(px, 64, 32, 26)[3], 0, reason: '没缩放的话会落在这里');
      expect(_px(px, 64, 29, 32)[3], 0, reason: '第一根手指按下的地方没有画东西');
    });

    testWidgets('Ctrl+Z 撤销这一笔，G 换成填充后点一下铺满', (tester) async {
      final save = await pumpEditor(tester, CanvasPrefs(drawSize: 10));
      await open(tester);
      await drag(tester, canvasPoint(tester, 10, 32), canvasPoint(tester, 54, 32));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await tester.pump();
      expect(find.text('容差：15'), findsOneWidget);
      await tester.tapAt(canvasPoint(tester, 5, 5));
      await settle(tester);
      final png = await save();
      final px = await tester.runAsync(() => _decodePixels(png!));
      expect(_px(px!, 64, 60, 60), [0, 0, 0, 255], reason: '空白图层整块填上');
    });

    testWidgets('选区拖动：内容挪到新位置，原位置清空', (tester) async {
      final save = await pumpEditor(tester, CanvasPrefs(drawSize: 10, brushTip: BrushTip.square));
      await open(tester);
      // 左上角画一块方的。
      await drag(tester, canvasPoint(tester, 10, 10), canvasPoint(tester, 12, 10));
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.pump();
      await drag(tester, canvasPoint(tester, 2, 2), canvasPoint(tester, 20, 20));
      // 在选区里拖，往右下挪 30。
      await drag(tester, canvasPoint(tester, 10, 10), canvasPoint(tester, 40, 40));
      final png = await save();
      final px = await tester.runAsync(() => _decodePixels(png!));
      expect(_px(px!, 64, 41, 40), [0, 0, 0, 255]);
      expect(_px(px, 64, 11, 10)[3], 0);
    });

    SquareButton squareButton(WidgetTester tester, IconData icon) => tester.widget<SquareButton>(
      find.ancestor(of: find.byIcon(icon), matching: find.byType(SquareButton)),
    );

    for (final cut in [false, true]) {
      testWidgets(cut ? '选区：点「剪切到新图层」，原来的地方清空' : '选区：点「复制到新图层」，原来的地方还在', (tester) async {
        final save = await pumpEditor(tester, CanvasPrefs(drawSize: 10, brushTip: BrushTip.square));
        await open(tester);
        await drag(tester, canvasPoint(tester, 10, 10), canvasPoint(tester, 12, 10));
        await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
        await tester.pump();
        final icon = cut ? Icons.content_cut : Icons.library_add_outlined;
        expect(squareButton(tester, icon).onPressed, isNull, reason: '没有选区时不能点');
        await drag(tester, canvasPoint(tester, 2, 2), canvasPoint(tester, 20, 20));
        expect(squareButton(tester, icon).onPressed, isNotNull);
        await tester.tap(find.byIcon(icon));
        await tester.pump();
        // 新图层在最上面并选中：再框一次把它挪走，看原来的图层上还剩什么。
        await drag(tester, canvasPoint(tester, 2, 2), canvasPoint(tester, 20, 20));
        await drag(tester, canvasPoint(tester, 10, 10), canvasPoint(tester, 40, 40));
        final png = await save();
        final px = await tester.runAsync(() => _decodePixels(png!));
        expect(_px(px!, 64, 41, 40), [0, 0, 0, 255], reason: '新图层上的那块挪过去了');
        expect(_px(px, 64, 11, 10)[3], cut ? 0 : 255);
      });
    }

    for (final touch in [false, true]) {
      testWidgets(touch ? '仿制（手机）：选了工具先点画布设来源，再涂抹复制' : '仿制（电脑）：点「设来源」按钮再点画布，也能设来源', (tester) async {
        debugTouchOnly = touch;
        addTearDown(() => debugTouchOnly = null);
        final save = await pumpEditor(tester, CanvasPrefs(drawSize: 10, brushTip: BrushTip.square));
        await open(tester);
        await drag(tester, canvasPoint(tester, 10, 10), canvasPoint(tester, 12, 10));
        await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
        await tester.pump();
        if (touch) {
          expect(find.text('点要复制处'), findsOneWidget);
        } else {
          expect(find.text('Alt+点击设置来源'), findsOneWidget);
          await tester.tap(find.byIcon(Icons.my_location));
          await tester.pump();
          expect(find.text('点画布上要复制的地方'), findsOneWidget);
        }
        expect(squareButton(tester, Icons.my_location).selected, isTrue);
        await tester.tapAt(canvasPoint(tester, 11, 10));
        await tester.pump();
        expect(squareButton(tester, Icons.my_location).selected, isFalse);
        expect(find.text(touch ? '涂抹复制' : 'Alt+点击换来源'), findsOneWidget);
        await drag(tester, canvasPoint(tester, 41, 40), canvasPoint(tester, 43, 40));
        final png = await save();
        final px = await tester.runAsync(() => _decodePixels(png!));
        expect(_px(px!, 64, 42, 40)[3], greaterThan(200), reason: '从来源那块复制过来');
        expect(_px(px, 64, 11, 10)[3], 255, reason: '设来源那一下没有画东西');
      });
    }

    testWidgets('画布蒙版模式：涂蒙版、切到绘图图层画一笔、统一撤销并同时保存蒙版和图', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final whitePng = encodePng(_solid(64, 64, [255, 255, 255, 255]), 64, 64);
      final canvasPrefs = CanvasPrefs(drawSize: 10, layerPanelOpen: true);
      final maskPrefs = MaskPrefs(brushSize: 2);
      CanvasMaskResult? result;
      var done = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async {
                    result = await openCanvasMaskEditor(
                      context,
                      image: whitePng,
                      baseImageProvider: MemoryImage(whitePng),
                      width: 64,
                      height: 64,
                      maskCanvasWidth: 64,
                      maskCanvasHeight: 64,
                      canvasPrefs: canvasPrefs,
                      maskPrefs: maskPrefs,
                    );
                    done = true;
                  },
                  child: const Text('打开蒙版模式'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('打开蒙版模式'));
      await settle(tester);
      expect(find.text('蒙版层'), findsOneWidget);

      // 1. 在蒙版层中间涂一笔。
      await drag(tester, canvasPoint(tester, 16, 32), canvasPoint(tester, 48, 32));
      // 2. 切到「绘图」模式并新增图层画一笔（黑色）。
      await tester.tap(find.text('绘图'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('添加图层'));
      await tester.pumpAndSettle();
      await drag(tester, canvasPoint(tester, 10, 10), canvasPoint(tester, 50, 10));

      // 再画一笔然后按 Ctrl+Z 撤销这第二笔。
      await drag(tester, canvasPoint(tester, 10, 54), canvasPoint(tester, 50, 54));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      // 保存并关闭：应同时返回蒙版和带第一笔黑色线条的新底图。
      await tester.tap(find.text('保存并关闭'));
      for (var i = 0; i < 50 && !done; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump();
      }
      expect(result, isNotNull);
      expect(result!.mask.isNotEmpty, true);
      expect(result!.imageBytes, isNotNull);
      final px = await tester.runAsync(() => _decodePixels(result!.imageBytes!));
      expect(_px(px!, 64, 30, 10), [0, 0, 0, 255], reason: '普通图层第一笔画上的黑色保留');
      expect(_px(px, 64, 30, 54), [255, 255, 255, 255], reason: '第二笔已被撤销');
    });

    testWidgets('拖右边把画布加宽（按 8 像素吸附），Ctrl+Z 撤回去', (tester) async {
      final save = await pumpEditor(tester, CanvasPrefs(drawSize: 10));
      await open(tester);
      // 右边往外拖 13 个画布像素，吸附成 16。
      await drag(tester, canvasPoint(tester, 64, 32), canvasPoint(tester, 77, 32));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      final png = await save();
      final px = await tester.runAsync(() => _decodePixels(png!));
      expect(px!.length, 80 * 64 * 4, reason: '重做后是 80 × 64');
    });

    group('局部重绘', () {
      // 512 × 512 的白图，蒙版 64 × 64 格。
      const view = Size(1200, 900);
      final fit = min(view.width / 512, view.height / 512) * 0.86;
      final origin = view.center(Offset.zero) - Offset(256 * fit, 256 * fit);
      Offset at(double x, double y) => origin + Offset(x, y) * fit;

      Future<Future<CanvasMaskResult?> Function()> openMask(
        WidgetTester tester, {
        double brushSize = 4,
      }) async {
        tester.view.physicalSize = view;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final white = encodePng(_solid(512, 512, [255, 255, 255, 255]), 512, 512);
        CanvasMaskResult? result;
        var done = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () async {
                      result = await openCanvasMaskEditor(
                        context,
                        image: white,
                        baseImageProvider: MemoryImage(white),
                        width: 512,
                        height: 512,
                        maskCanvasWidth: 512,
                        maskCanvasHeight: 512,
                        canvasPrefs: CanvasPrefs(),
                        maskPrefs: MaskPrefs(brushSize: brushSize),
                      );
                      done = true;
                    },
                    child: const Text('打开'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.tap(find.text('打开'));
        await settle(tester);
        await tester.pumpAndSettle();
        return () async {
          await tester.tap(find.text('保存并关闭'));
          for (var i = 0; i < 100 && !done; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
            await tester.pump();
          }
          return result;
        };
      }

      int cellsNear(MaskGrid m, int cx, int cy, {int reach = 12}) {
        var n = 0;
        for (var y = cy - reach; y <= cy + reach; y++) {
          for (var x = cx - reach; x <= cx + reach; x++) {
            if (m.at(x, y)) n++;
          }
        }
        return n;
      }

      /// 在 [b] 处放大约 4.2 倍（滚轮 15 格）。
      Future<void> zoomIn(WidgetTester tester, Offset b) async {
        final mouse = TestPointer(7, PointerDeviceKind.mouse);
        await tester.sendEventToBinding(mouse.hover(b));
        for (var i = 0; i < 15; i++) {
          await tester.sendEventToBinding(mouse.scroll(const Offset(0, -20)));
        }
        await tester.pump();
      }

      testWidgets('放大以后涂到的格子不变', (tester) async {
        final save = await openMask(tester, brushSize: 20);
        // 适应窗口时点一下：大小 20 格，半径 10 格的圆。
        await drag(tester, at(16 * 8 + 4, 32 * 8 + 4), at(16 * 8 + 4, 32 * 8 + 4));
        // 在另一处放大约 4.2 倍再点一下，还是一样大的圆。
        final b = at(48 * 8 + 4, 32 * 8 + 4);
        await zoomIn(tester, b);
        await drag(tester, b, b);
        final mask = (await save())!.mask;
        expect(cellsNear(mask, 16, 32), greaterThan(300));
        expect(cellsNear(mask, 48, 32), cellsNear(mask, 16, 32));
      });

      testWidgets('大小 4 放大后还是 5×5 去掉四角的圆', (tester) async {
        final save = await openMask(tester);
        final b = at(32 * 8 + 4, 32 * 8 + 4);
        await zoomIn(tester, b);
        await drag(tester, b, b);
        final mask = (await save())!.mask;
        expect(cellsNear(mask, 32, 32), 21);
        expect(mask.at(32, 32), true);
        expect(mask.at(34, 33), true);
        expect(mask.at(34, 34), false, reason: '四角不涂，不是方的');
        expect(mask.at(30, 30), false);
      });

      testWidgets('拖右边往外扩 64 像素：蒙版加 8 列并自动涂上，底图加宽、扩出来的地方透明', (tester) async {
        final save = await openMask(tester);
        final right = at(512, 256);
        // 拖出约 66 个画布像素，按 64 吸附。
        await drag(tester, right, right + Offset(66 * fit, 0));
        expect(find.text('576 × 512'), findsOneWidget, reason: '底下的尺寸跟着变');
        final result = await save();
        final mask = result!.mask;
        expect((mask.width, mask.height), (72, 64));
        for (final y in [0, 30, 63]) {
          expect(mask.at(62, y), false);
          expect(mask.at(63, y), true, reason: '往里一格也涂上');
          expect(mask.at(71, y), true);
        }
        final px = await tester.runAsync(() => _decodePixels(result.imageBytes!));
        expect(px!.length, 576 * 512 * 4);
        expect(_px(px, 576, 300, 300), [255, 255, 255, 255]);
        expect(_px(px, 576, 550, 300)[3], 0);
      });

      testWidgets('扩完能撤销：蒙版和底图一起回到原来的大小', (tester) async {
        final save = await openMask(tester);
        final bottom = at(256, 512);
        await drag(tester, bottom, bottom + Offset(0, 70 * fit));
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(find.text('512 × 512'), findsOneWidget);
        final result = await save();
        expect((result!.mask.width, result.mask.height), (64, 64));
        expect(result.mask.isEmpty, true);
      });
    });
  });
}

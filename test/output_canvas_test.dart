import 'dart:ui' as ui;

import 'package:esora/api/generation.dart';
import 'package:esora/app/app.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/image_area.dart';
import 'package:esora/features/generate/pin_board_view.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_stores.dart';

Future<Uint8List> _png(int w, int h) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint());
  final img = await recorder.endRecording().toImage(w, h);
  return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

void main() {
  testWidgets('官网的输出画布：最近几批排成一列，点图选中，右上角钉图；简洁视图时不用画布', (tester) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = AppSettings(reducedMotion: true);
    final c = GenerateController(
      settings: settings,
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    final png = (await tester.runAsync(() => _png(64, 96)))!;
    final p = GenerationParams();
    final batch = Object();
    final a = HistoryEntry(params: p, seed: 1, batchSize: 2, bytes: png, batch: batch);
    final b = HistoryEntry(params: p, seed: 2, batchSize: 2, bytes: png, batch: batch, index: 1);
    final older = HistoryEntry(params: p, seed: 3, batchSize: 1, bytes: png);
    c.history.addAll([a, b, older]);
    c.select(a);
    expect(c.recentBatches().map((l) => l.length), [2, 1]);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => ImageArea(controller: c),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byWidgetPredicate((w) => w is PinBoardView && w.feed), findsOneWidget);

    final bKey = find.byKey(ValueKey((b.batch, b.index)));
    expect(bKey, findsOneWidget);
    await tester.tap(bKey);
    // 画布本身认双击（看全部），单击要等双击的时间过了才算。
    await tester.pump(const Duration(milliseconds: 400));
    expect(c.selected, b);

    // 鼠标移上去，右上角出现钉图按钮。
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(bKey));
    await tester.pump();
    await tester.tap(find.descendant(of: bKey, matching: find.byTooltip('钉到钉图板')));
    await tester.pump(const Duration(milliseconds: 400));
    expect(c.isPinned(b), isTrue);
    await mouse.removePointer();

    settings.simpleOutputViewer = true;
    c.settingsChanged();
    await tester.pump();
    expect(find.byWidgetPredicate((w) => w is PinBoardView && w.feed), findsNothing);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('生成中的那批插在最上面时镜头还停在选中的那张；回去看生成中的那批才过去', (tester) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = GenerateController(
      settings: AppSettings(reducedMotion: true),
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    final png = (await tester.runAsync(() => _png(64, 96)))!;
    final a = HistoryEntry(
      params: GenerationParams(),
      seed: 1,
      batchSize: 1,
      bytes: png,
      width: 832,
      height: 1216,
    );
    c.history.add(a);
    c.select(a);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => ImageArea(controller: c),
          ),
        ),
      ),
    );
    await tester.pump();
    final aKey = find.byKey(ValueKey((a.batch, a.index)));
    final before = tester.getRect(aKey);

    // 非流式开始生成：最上面多了生成中的那批（方图），选中的还是原来那张。
    c.params
      ..width = 1024
      ..height = 1024;
    c
      ..task = GenerationTask.generate
      ..live = LiveBatch(1024, 1024, 1);
    c.settingsChanged();
    await tester.pump();
    await tester.pump();
    final pending = find.byKey(ValueKey((c.live!.id, 0)));
    expect(pending, findsOneWidget);
    final after = tester.getRect(aKey);
    expect(after.left, closeTo(before.left, 0.5));
    expect(after.top, closeTo(before.top, 0.5));
    expect(after.width, closeTo(before.width, 0.5));

    // 点生成中的那格（或历史栏的占位）回去看它：镜头移过去，框住它。
    c.followGeneration();
    await tester.pump();
    await tester.pump();
    final view = tester.getRect(find.byWidgetPredicate((w) => w is PinBoardView && w.feed));
    expect(tester.getRect(pending).center.dy, closeTo(view.center.dy, 1));

    c
      ..task = null
      ..live = null;
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('输出画布上选中的图尽量占满画面；关掉「小图放大显示」时小图按原尺寸', (tester) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = AppSettings(reducedMotion: true);
    final c = GenerateController(
      settings: settings,
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    final png = (await tester.runAsync(() => _png(64, 96)))!;
    final p = GenerationParams();
    final big = HistoryEntry(
      params: p,
      seed: 1,
      batchSize: 1,
      bytes: png,
      width: 832,
      height: 1216,
    );
    final small = HistoryEntry(
      params: p,
      seed: 2,
      batchSize: 1,
      bytes: png,
      width: 256,
      height: 384,
    );
    c.history.addAll([big, small]);
    c.select(big);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => ImageArea(controller: c),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final view = tester.getRect(find.byWidgetPredicate((w) => w is PinBoardView && w.feed));
    Rect item(HistoryEntry e) => tester.getRect(find.byKey(ValueKey((e.batch, e.index))));

    // 竖图：上下各留 20 的边，几乎占满整个高度，居中。
    expect(item(big).height, moreOrLessEquals(view.height - 40, epsilon: 1));
    expect(item(big).center.dy, moreOrLessEquals(view.center.dy, epsilon: 1));

    // 小图默认也放大到占满。
    c.select(small);
    await tester.pump();
    await tester.pump();
    expect(item(small).height, moreOrLessEquals(view.height - 40, epsilon: 1));

    // 关掉「小图放大显示」：按原尺寸。
    settings.imageScaleUp = false;
    c.settingsChanged();
    await tester.pump();
    await tester.pump();
    expect(item(small).size, const Size(256, 384));

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('从窄窗口最大化或在宽窗口间切换，画布第一帧就对准选中的图', (tester) async {
    // Windows 缩放 125% 时，普通窗口可能小于 1200 逻辑像素，最大化后才创建画布。
    tester.view.physicalSize = const Size(1480, 807);
    tester.view.devicePixelRatio = 1.25;
    addTearDown(tester.view.reset);
    final c = GenerateController(
      settings: AppSettings(),
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    final png = (await tester.runAsync(() => _png(64, 96)))!;
    final entries = [
      for (var i = 0; i < 2; i++)
        HistoryEntry(
          params: GenerationParams(),
          seed: i,
          batchSize: 1,
          bytes: png,
          width: 832,
          height: 1216,
        ),
    ];
    c.history.addAll(entries);
    c.select(entries.last);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => ImageArea(controller: c),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final picture = find.byKey(ValueKey((entries.last.batch, entries.last.index)));

    expect(find.byType(OutputImage), findsOneWidget);
    Rect? previous;
    for (final size in const [Size(1920, 1020), Size(1582, 941), Size(1920, 1020)]) {
      tester.view.physicalSize = size;
      await tester.pump();
      final first = tester.getRect(picture);
      final viewport = tester.getRect(find.byType(PinBoardView));
      expect((first.center - viewport.center).distance, lessThan(1));
      if (previous != null) expect(first, isNot(previous));
      await tester.pumpAndSettle();
      expect(first, tester.getRect(picture));
      previous = first;
    }
    tester.view.physicalSize = const Size(1480, 807);
    await tester.pump();
    expect(tester.widget<OutputImage>(find.byType(OutputImage)).entry, entries.last);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('输出画布上钉了图：左边出现去钉图板的窄条，镜头移到板上并停在那里，右边窄条回来', (tester) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = GenerateController(
      settings: AppSettings(reducedMotion: true),
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    final png = (await tester.runAsync(() => _png(64, 96)))!;
    final p = GenerationParams();
    final a = HistoryEntry(params: p, seed: 1, batchSize: 1, bytes: png, width: 832, height: 1216);
    final b = HistoryEntry(params: p, seed: 2, batchSize: 1, bytes: png, width: 832, height: 1216);
    c.history.addAll([a, b]);
    c.select(a);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => ImageArea(controller: c),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final view = tester.getRect(find.byWidgetPredicate((w) => w is PinBoardView && w.feed));
    expect(find.byTooltip('去钉图板'), findsNothing);
    Rect shownA() => tester.getRect(find.byKey(ValueKey((a.batch, a.index))));
    final before = shownA();

    c.togglePin(b);
    await tester.pump();
    // 钉图不会让画布重建、镜头跳走。
    expect(shownA(), before);
    final pin = find.byKey(ValueKey(c.activeBoard.pins.single.id));
    // 钉上的图在左边的钉图板上，镜头没过去，板子也不从画面左边露出来；左边多了去钉图板的窄条。
    final boardRight = find.byKey(const ValueKey('frame-edge:1,0'));
    expect(tester.getRect(pin).right, lessThan(shownA().left));
    expect(tester.getCenter(boardRight).dx, lessThan(view.left));
    expect(shownA(), before);
    expect(find.byTooltip('去钉图板'), findsOneWidget);

    await tester.tap(find.byTooltip('去钉图板'));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    // 到了板上就停在那里（以前下一帧又被拉回选中的图）。
    expect(c.viewingPins, isTrue);
    expect(view.contains(tester.getRect(pin).center), isTrue);
    expect(find.byTooltip('回到生成的图'), findsOneWidget);

    await tester.tap(find.byTooltip('回到生成的图'));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(c.viewingPins, isFalse);
    expect(tester.getCenter(boardRight).dx, lessThan(view.left));
    expect(shownA().center.dy, moreOrLessEquals(view.center.dy, epsilon: 1));

    // 在板上时从历史里选一张图：也回到生成的图。
    c.showPinBoard(true);
    await tester.pump();
    await tester.pump();
    c.select(b);
    expect(c.viewingPins, isFalse);

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('输出画布上点了生成的图以后 Ctrl+Z 不动看不见的钉图板；点板子以后才撤销', (tester) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = GenerateController(
      settings: AppSettings(reducedMotion: true),
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    final png = (await tester.runAsync(() => _png(64, 96)))!;
    final p = GenerationParams();
    final a = HistoryEntry(params: p, seed: 1, batchSize: 1, bytes: png, width: 832, height: 1216);
    c.history.add(a);
    c.select(a);
    c.togglePin(a);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => ImageArea(controller: c),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    Future<void> undo() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    // 去板上点一下（板子拿到焦点），再回来点生成的图：焦点还回去。
    await tester.tap(find.byTooltip('去钉图板'));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    final pinRect = tester.getRect(find.byKey(ValueKey(c.activeBoard.pins.single.id)).first);
    await tester.tapAt(pinRect.topLeft - const Offset(40, 40));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byTooltip('回到生成的图'));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    await tester.tap(find.byKey(ValueKey((a.batch, a.index))));
    await tester.pump(const Duration(milliseconds: 400));
    await undo();
    expect(c.activeBoard.pins, hasLength(1));

    // 回到板上点一下，Ctrl+Z 撤销刚才的钉图。
    await tester.tap(find.byTooltip('去钉图板'));
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    await tester.tapAt(pinRect.topLeft - const Offset(40, 40));
    await tester.pump(const Duration(milliseconds: 400));
    await undo();
    expect(c.activeBoard.pins, isEmpty);

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('双击看全部时左右两条窄条都有，各自能过去；点已经选中的图也回到它', (tester) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = GenerateController(
      settings: AppSettings(reducedMotion: true),
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    final png = (await tester.runAsync(() => _png(64, 96)))!;
    final p = GenerationParams();
    final a = HistoryEntry(params: p, seed: 1, batchSize: 1, bytes: png, width: 832, height: 1216);
    c.history.add(a);
    c.select(a);
    c.togglePin(a);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => ImageArea(controller: c),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
    }

    await settle();
    final view = tester.getRect(find.byWidgetPredicate((w) => w is PinBoardView && w.feed));
    Rect shownA() => tester.getRect(find.byKey(ValueKey((a.batch, a.index))));
    Rect pinRect() => tester.getRect(find.byKey(ValueKey(c.activeBoard.pins.single.id)).first);
    final framed = shownA();
    expect(find.byTooltip('去钉图板'), findsOneWidget);
    expect(find.byTooltip('回到生成的图'), findsNothing);

    // 在空白处双击：看全部，两条都有。
    Future<void> doubleTapEmpty() async {
      await tester.tapAt(view.bottomCenter - const Offset(0, 10));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(view.bottomCenter - const Offset(0, 10));
      await tester.pump(const Duration(milliseconds: 400));
      await settle();
    }

    await doubleTapEmpty();
    expect(view.contains(pinRect().center), isTrue);
    expect(find.byTooltip('去钉图板'), findsOneWidget);
    expect(find.byTooltip('回到生成的图'), findsOneWidget);

    // 去钉图板：只剩右边那条。
    await tester.tap(find.byTooltip('去钉图板'));
    await settle();
    expect(c.viewingPins, isTrue);
    expect(pinRect().height, greaterThan(view.height * 0.3));
    expect(find.byTooltip('去钉图板'), findsNothing);
    expect(find.byTooltip('回到生成的图'), findsOneWidget);

    // 从板上双击看全部，再「回到生成的图」：回到选中的那张。
    await doubleTapEmpty();
    expect(find.byTooltip('去钉图板'), findsOneWidget);
    await tester.tap(find.byTooltip('回到生成的图'));
    await settle();
    expect(c.viewingPins, isFalse);
    expect(shownA(), framed);

    // 看全部时点已经选中的那张：镜头回到它。
    await doubleTapEmpty();
    expect(shownA(), isNot(framed));
    await tester.tapAt(shownA().center);
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
    expect(shownA(), framed);

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('双击空白只缩小看全部，看全部时再双击不动；双击图把放大的镜头还原；点钉图板去钉图板；最新一批的底边和板子对齐', (tester) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = GenerateController(
      settings: AppSettings(reducedMotion: true),
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    final png = (await tester.runAsync(() => _png(64, 96)))!;
    final p = GenerationParams();
    final pinned = HistoryEntry(
      params: p,
      seed: 1,
      batchSize: 1,
      bytes: png,
      width: 1216,
      height: 832,
    );
    final a = HistoryEntry(params: p, seed: 2, batchSize: 1, bytes: png, width: 832, height: 1216);
    c.history.addAll([a, pinned]);
    c.select(a);
    c.togglePin(pinned);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => ImageArea(controller: c),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
    }

    await settle();
    final view = tester.getRect(find.byWidgetPredicate((w) => w is PinBoardView && w.feed));
    Rect shownA() => tester.getRect(find.byKey(ValueKey((a.batch, a.index))));
    Rect pinRect() => tester.getRect(find.byKey(ValueKey(c.activeBoard.pins.single.id)).first);
    Future<void> doubleTapEmpty() async {
      await tester.tapAt(view.bottomCenter - const Offset(0, 10));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(view.bottomCenter - const Offset(0, 10));
      await tester.pump(const Duration(milliseconds: 400));
      await settle();
    }

    Future<void> doubleTapAt(Offset at) async {
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 400));
      await settle();
    }

    // Ctrl+滚轮在 [at] 放大。
    Future<void> zoomIn(Offset at) async {
      final mouse = TestPointer(9, PointerDeviceKind.mouse);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendEventToBinding(mouse.addPointer(location: at));
      await tester.sendEventToBinding(mouse.hover(at));
      for (var i = 0; i < 4; i++) {
        await tester.sendEventToBinding(mouse.scroll(const Offset(0, -100)));
      }
      await tester.sendEventToBinding(mouse.removePointer());
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle();
    }

    final framed = shownA();

    // 双击看全部；看全部时再双击不动（不再回到原来的地方）。
    await doubleTapEmpty();
    final overview = shownA();
    expect(overview, isNot(framed));
    expect(view.contains(pinRect().center), isTrue);
    // 板子摆在最新一批旁边：钉的图在板子默认那块的右下角，底边和最新一批的底边一样高。
    expect(pinRect().bottom, moreOrLessEquals(shownA().bottom, epsilon: 0.5));
    await doubleTapEmpty();
    expect(shownA(), overview);
    expect(find.byTooltip('回到生成的图'), findsOneWidget);

    // 看全部时双击生成的图：回到它平常的大小。
    await doubleTapAt(shownA().center);
    expect(shownA(), framed);
    expect(find.byTooltip('回到生成的图'), findsNothing);

    // 放大看以后双击这张图：还原。
    await zoomIn(framed.center);
    expect(shownA().width, greaterThan(framed.width * 1.3));
    await doubleTapAt(framed.center);
    expect(shownA(), framed);
    expect(c.selected, a);

    // 看全部时点板上的图：去钉图板（不是选中那张钉的图）。
    await doubleTapEmpty();
    final small = pinRect();
    await tester.tapAt(small.center);
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
    expect(c.viewingPins, isTrue);
    expect(pinRect().height, greaterThan(small.height * 2));
    expect(find.byTooltip('去钉图板'), findsNothing);
    final onBoard = pinRect();

    // 在板上放大看钉的图，双击它：镜头回到整块钉图板。
    await zoomIn(onBoard.center);
    expect(pinRect().width, greaterThan(onBoard.width * 1.3));
    await doubleTapAt(pinRect().center);
    expect(pinRect(), onBoard);
    expect(c.viewingPins, isTrue);

    // 在板上双击看全部，点板子空白处（框里、图外面）也去钉图板；再看全部、再双击还在看全部。
    await doubleTapEmpty();
    final boardInOverview = pinRect();
    expect(boardInOverview, isNot(onBoard));
    final frameTop = tester.getCenter(find.byKey(const ValueKey('frame-edge:0,-1'))).dy;
    await tester.tapAt(Offset(pinRect().left - 4, frameTop + 6));
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
    expect(pinRect(), onBoard);
    await doubleTapEmpty();
    await doubleTapEmpty();
    expect(pinRect(), boardInOverview);
    // 看全部时双击钉的图：去钉图板。
    await doubleTapAt(pinRect().center);
    expect(pinRect(), onBoard);

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('哪块板上都没东西时输出画布上没有钉图板；钉了图出现，拿掉后又没了', (tester) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = GenerateController(
      settings: AppSettings(reducedMotion: true),
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    final png = (await tester.runAsync(() => _png(64, 96)))!;
    final a = HistoryEntry(
      params: GenerationParams(),
      seed: 1,
      batchSize: 1,
      bytes: png,
      width: 832,
      height: 1216,
    );
    c.history.add(a);
    c.select(a);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => ImageArea(controller: c),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
    }

    await settle();
    final view = tester.getRect(find.byWidgetPredicate((w) => w is PinBoardView && w.feed));
    Rect shownA() => tester.getRect(find.byKey(ValueKey((a.batch, a.index))));
    // 板子的标题栏（加便签）、边都不在，双击看全部也只框生成的图、没有去钉图板的窄条。
    expect(find.byTooltip('加便签'), findsNothing);
    expect(find.byKey(const ValueKey('frame-edge:1,0')), findsNothing);
    await tester.tapAt(view.bottomCenter - const Offset(0, 10));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(view.bottomCenter - const Offset(0, 10));
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
    expect(find.byTooltip('去钉图板'), findsNothing);
    expect(shownA().center.dx, moreOrLessEquals(view.center.dx, epsilon: 1));

    c.togglePin(a);
    await settle();
    expect(find.byTooltip('加便签'), findsOneWidget);
    expect(find.byTooltip('去钉图板'), findsOneWidget);

    // 在板上拿掉最后一张：板子先留着（还能撤销），回到生成的图以后没了。
    await tester.tap(find.byTooltip('去钉图板'));
    await settle();
    c.removeBoardItem(c.activeBoard.pins.single.id);
    await settle();
    expect(find.byTooltip('加便签'), findsOneWidget);
    await tester.tap(find.byTooltip('回到生成的图'));
    await settle();
    expect(find.byTooltip('加便签'), findsNothing);
    expect(find.byTooltip('去钉图板'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('工具条放不下时照官网收进「更多」菜单', (tester) async {
    tester.view.physicalSize = const Size(230, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = GenerateController(
      settings: AppSettings(simpleOutputViewer: true),
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    final png = (await tester.runAsync(() => _png(64, 96)))!;
    final e = HistoryEntry(params: GenerationParams(), seed: 1, batchSize: 1, bytes: png);
    c.history.add(e);
    c.select(e);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => ImageArea(controller: c),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('更多'), findsWidgets);
    // 放不下的还在树里，只是不画、点不到。
    expect(find.byTooltip('导演工具').hitTestable(), findsNothing);
    await tester.tap(find.byTooltip('更多').first);
    await tester.pumpAndSettle();
    // 菜单里多了一份收起来的按钮。
    expect(find.byTooltip('导演工具'), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
}

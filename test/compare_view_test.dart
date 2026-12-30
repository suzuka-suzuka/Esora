import 'dart:ui' as ui;

import 'package:esora/api/generation.dart';
import 'package:esora/app/app.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/compare_view.dart';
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
  GenerateController make([AppSettings? settings]) => GenerateController(
    settings: settings ?? AppSettings(reducedMotion: true),
    settingsStore: MemorySettingsStore(),
    imageStore: UnusedImageStore(),
  );

  HistoryEntry entry(int seed, {Uint8List? bytes, String prompt = 'a, b', int steps = 23}) =>
      HistoryEntry(
        params: GenerationParams(prompt: prompt, steps: steps),
        seed: seed,
        batchSize: 1,
        bytes: bytes ?? Uint8List(0),
        width: 832,
        height: 1216,
      );

  test('对比模式：板上没图时先钉上当前这张当参照；换参照、把当前这张当参照；板上没图了就退出', () {
    final c = make();
    final a = entry(1), b = entry(2), d = entry(3);
    c.history.addAll([a, b, d]);
    expect(c.comparing, isFalse);
    c.toggleCompare(); // 没选中图：不开
    expect(c.comparing, isFalse);

    c.select(a);
    c.toggleCompare();
    expect(c.comparing, isTrue);
    expect(c.isPinned(a), isTrue);
    expect(c.compareRef!.entry, a);

    // 换图只换右边，参照不变。
    c.select(b);
    expect(c.compareRef!.entry, a);
    // 把右边这张当参照：没钉的先钉上。
    c.compareWithCurrent();
    expect(c.isPinned(b), isTrue);
    expect(c.compareRef!.entry, b);
    c.setCompareRef(c.activeBoard.pins.first.id);
    expect(c.compareRef!.entry, a);
    // 参照被拿掉：用最新钉的那张。
    c.removeBoardItem(c.compareRef!.id);
    expect(c.compareRef!.entry, b);

    // 方向键换图：-1 是上面一张（更新的），1 是下面一张，到头不动。
    c.select(b);
    c.selectAdjacent(1);
    expect(c.selected, d);
    c.selectAdjacent(1);
    expect(c.selected, d);
    c.selectAdjacent(-1);
    c.selectAdjacent(-1);
    expect(c.selected, a);

    // 板上没图了：退出；再钉图也不会自己回到对比。
    c.removeBoardItem(c.activeBoard.pins.single.id);
    expect(c.comparing, isFalse);
    c.togglePin(d);
    expect(c.comparing, isFalse);

    // 去看钉图板时退出对比。
    c.toggleCompare();
    expect(c.comparing, isTrue);
    c.showPinBoard(true);
    expect(c.comparing, isFalse);
    c.dispose();
  });

  test('参数差异：提示词按逗号比多了少了哪些词，其它列出不一样的项', () {
    final a = entry(1, prompt: 'girl, red hair, smile', steps: 23);
    final b = entry(2, prompt: 'girl, blue hair,smile, night', steps: 28);
    final diff = diffParams(a, b);
    expect(diff.tags.single.label, '提示词');
    expect(diff.tags.single.removed, ['red hair']);
    expect(diff.tags.single.added, ['blue hair', 'night']);
    expect(
      {for (final v in diff.values) v.label: (v.from, v.to)},
      {'种子': ('1', '2'), '步数': ('23', '28')},
    );
    expect(diffParams(a, entry(1, prompt: 'girl,red hair ,  smile')).same, isTrue);
  });

  test('参数差异：有一张没有参数时只比尺寸和处理', () {
    HistoryEntry line(int width) => HistoryEntry(
      params: GenerationParams(prompt: 'cat', steps: 28),
      seed: 9,
      batchSize: 1,
      bytes: Uint8List(0),
      width: width,
      height: 1216,
      tool: 'lineart',
      action: GenerateAction.img2img,
    );
    final diff = diffParams(entry(1), line(1024));
    expect(diff.tags, isEmpty);
    expect(
      {for (final v in diff.values) v.label: (v.from, v.to)},
      {'尺寸': ('832 × 1216', '1024 × 1216'), '处理': ('无', '线稿')},
    );
    final same = diffParams(line(832), line(832));
    expect((same.same, same.known), (true, false));
  });

  testWidgets('对比模式：左边参照不动，换图只换右边；同步缩放；按住空格看参照；分割线；参数差异；退出', (tester) async {
    tester.view.physicalSize = const Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = AppSettings(reducedMotion: true);
    final c = make(settings);
    final pa = (await tester.runAsync(() => _png(8, 12)))!;
    final pb = (await tester.runAsync(() => _png(8, 12)))!;
    final a = entry(1, bytes: pa), b = entry(2, bytes: pb, steps: 28);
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
    expect(find.byWidgetPredicate((w) => w is PinBoardView && w.feed), findsOneWidget);

    // 图片下方钉图旁边的「对比」：钉上 a 当参照，进入对比。
    await tester.tap(find.byTooltip('和钉的图对比'));
    await tester.pump();
    expect(find.byType(CompareView), findsOneWidget);
    expect(find.byType(PinBoardView), findsNothing);
    expect(c.isPinned(a), isTrue);

    Finder imageIn(String pane) =>
        find.descendant(of: find.byKey(ValueKey(pane)), matching: find.byType(Image));
    Uint8List bytesIn(String pane) =>
        ((tester.widget<Image>(imageIn(pane)).image) as MemoryImage).bytes;

    // 换成 b：左边还是 a，右边变成 b；两边位置不动。
    final refRect = tester.getRect(find.byKey(const ValueKey('compare-ref')));
    c.select(b);
    await tester.pump();
    expect(bytesIn('compare-ref'), same(pa));
    expect(bytesIn('compare-current'), same(pb));
    expect(tester.getRect(find.byKey(const ValueKey('compare-ref'))), refRect);
    // 参数差异：种子、步数。
    expect(find.byKey(const ValueKey('compare-diff')), findsOneWidget);
    expect(find.textContaining('种子', findRichText: true), findsOneWidget);

    // 两张图贴着中间排，中间只隔一条缝（竖图不在各自半边居中）。
    Rect viewIn(String pane) => tester.getRect(
      find.descendant(of: find.byKey(ValueKey(pane)), matching: find.byType(ClipRect)),
    );
    void expectHugging() {
      expect(viewIn('compare-current').left - viewIn('compare-ref').right, 12);
      expect(
        viewIn('compare-ref').right,
        tester.getRect(find.byKey(const ValueKey('compare-ref'))).right,
      );
    }

    final left0 = tester.getRect(imageIn('compare-ref'));
    final right0 = tester.getRect(imageIn('compare-current'));
    expect(left0.width, lessThan(refRect.width - 50));
    expect(right0.left - left0.right, 12);
    expectHugging();

    // 在左边滚轮放大：同步开着时右边一起放大。
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    final at = tester.getCenter(find.byKey(const ValueKey('compare-ref')));
    await tester.sendEventToBinding(mouse.hover(at));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -100)));
    await tester.pump();
    final left1 = tester.getRect(imageIn('compare-ref'));
    expect(left1.width, moreOrLessEquals(left0.width * 1.15, epsilon: 0.5));
    expect(
      tester.getRect(imageIn('compare-current')).width,
      moreOrLessEquals(right0.width * 1.15, epsilon: 0.5),
    );
    // 放大以后间距不变；拖着平移，两张一起动，间距还是不变，也拖不出空白。
    expectHugging();
    await tester.drag(find.byKey(const ValueKey('compare-ref')), const Offset(300, 300));
    await tester.pump();
    final left2 = tester.getRect(imageIn('compare-ref'));
    expect(left2.top, greaterThan(left1.top));
    expect(left2.top, viewIn('compare-ref').top);
    expect(tester.getRect(imageIn('compare-current')).top, left2.top);
    expectHugging();
    // 关掉同步：只放大左边。
    await tester.tap(find.byTooltip('两边一起缩放、平移'));
    await tester.pump();
    expect(settings.compareSync, isFalse);
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -100)));
    await tester.pump();
    expect(tester.getRect(imageIn('compare-ref')).width, greaterThan(left1.width + 1));
    expect(
      tester.getRect(imageIn('compare-current')).width,
      moreOrLessEquals(right0.width * 1.15, epsilon: 0.5),
    );

    // 按住空格：右边临时显示参照图，松开回来。
    await tester.tapAt(at);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(bytesIn('compare-current'), same(pa));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(bytesIn('compare-current'), same(pb));
    // 方向键换图：↑ 回到上面一张。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(c.selected, a);
    expect(find.text('参数一样'), findsOneWidget);
    // 导演工具的结果没有参数，不能说成参数一样。
    final line = HistoryEntry(
      params: a.params,
      seed: 1,
      batchSize: 1,
      bytes: pb,
      width: 832,
      height: 1216,
      tool: 'lineart',
    );
    final ref = c.compareRef!.id;
    c.history.add(line);
    c.select(line);
    c.compareWithCurrent();
    await tester.pump();
    expect(find.text('没有参数可以比较'), findsOneWidget);
    expect(find.text('参数一样'), findsNothing);
    c.removeBoardItem(c.compareRef!.id);
    c.setCompareRef(ref);
    c.history.remove(line);
    c.select(b);
    await tester.pump();

    // 叠在一起看：拖分割线。
    await tester.tap(find.byTooltip('叠在一起，拖分割线看'));
    await tester.pump();
    expect(settings.compareMode, 'wipe');
    final divider = find.byKey(const ValueKey('compare-divider'));
    final x0 = tester.getCenter(divider).dx;
    await tester.drag(divider, const Offset(-200, 0));
    await tester.pump();
    expect(tester.getCenter(divider).dx, lessThan(x0 - 150));

    // 退出对比：回到输出画布。
    await tester.tap(find.byTooltip('退出对比').first);
    await tester.pump();
    expect(find.byType(CompareView), findsNothing);
    expect(find.byWidgetPredicate((w) => w is PinBoardView && w.feed), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
}

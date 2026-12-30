import 'dart:io';

import 'package:esora/api/generation.dart';
import 'package:esora/app/app.dart';
import 'package:esora/app/palette.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/local_image.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/touch.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/history_panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'image_ops_test.dart' show solidPng;
import 'support/test_stores.dart';
import 'support/widget_io.dart';

void main() {
  late Directory temp;
  late GenerateController c;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('esora_history_panel_');
    c = GenerateController(
      settings: AppSettings(),
      settingsStore: MemorySettingsStore(),
      imageStore: ImageStore(temp),
    );
  });

  tearDown(() {
    c.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<void> showPanel(
    WidgetTester tester, {
    double width = 140,
    bool director = false,
    bool phone = false,
    bool horizontal = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: SizedBox(
            width: width,
            height: horizontal ? 116 : null,
            child: ListenableBuilder(
              listenable: c,
              builder: (_, _) => HistoryPanel(
                controller: c,
                directorMode: director,
                onSelected: phone ? () {} : null,
                horizontal: horizontal,
              ),
            ),
          ),
        ),
      ),
    );
  }

  final thumbs = find.byType(Image);
  Finder tile(int index) => find.byKey(ValueKey(c.history[index]));

  Future<void> addPictures(WidgetTester tester, int count) async {
    final bytes = await tester.runAsync(() => solidPng(40, 60));
    final params = GenerationParams();
    for (var i = 0; i < count; i++) {
      c.history.add(
        HistoryEntry(params: params, seed: i, batchSize: 1, bytes: bytes, width: 40, height: 60),
      );
    }
  }

  List<int?> widths(WidgetTester tester) => [
    for (var i = 0; i < thumbs.evaluate().length; i++)
      tester
          .widgetList<RawImage>(find.descendant(of: thumbs.at(i), matching: find.byType(RawImage)))
          .firstOrNull
          ?.image
          ?.width,
  ];

  testWidgets('生成中最前面有一格占位（中间加载图标，多张标张数），点了回去看生成中的那批', (tester) async {
    c.live = LiveBatch(832, 1216, 2);
    await showPanel(tester);
    final pending = find.byKey(const ValueKey('pending'));
    expect(pending, findsOneWidget);
    expect(find.text('×2'), findsOneWidget);
    expect(find.descendant(of: pending, matching: find.byType(LoadingRings)), findsOneWidget);
    expect(tester.getSize(find.byType(LoadingRings)), const Size(24, 24));
    final size = tester.getSize(pending);
    expect(size.width / size.height, closeTo(832 / 1216, 0.01));
    expect(c.followingGeneration, isFalse);
    await tester.tap(pending);
    await tester.pump();
    expect(c.followingGeneration, isTrue);
  });

  testWidgets('手机按列表可用宽度排满方格，保留外边距，最新的从左到右逐行排', (tester) async {
    await addPictures(tester, 6);
    for (final (width, columns) in [
      (320.0, 3),
      (360.0, 3),
      (390.0, 3),
      (430.0, 3),
      (519.0, 3),
      (520.0, 4),
      (600.0, 4),
      (648.0, 5),
    ]) {
      await showPanel(tester, width: width, phone: true);
      final grid = tester.getRect(find.byType(GridView));
      final step = (width - 8) / columns;
      for (var i = 0; i < c.history.length; i++) {
        final rect = tester.getRect(tile(i));
        expect(rect.width, closeTo(step - 8, 0.001));
        expect(rect.height, closeTo(rect.width, 0.001));
        expect(rect.left, closeTo(grid.left + 8 + i % columns * step, 0.001));
        expect(rect.top, closeTo(grid.top + 8 + i ~/ columns * step, 0.001));
      }
      expect(tester.getRect(tile(columns - 1)).right, closeTo(grid.right - 8, 0.001));
    }
    await unmountImageUi(tester);
  });

  testWidgets('手机生成占位和图片一样大，插入首格时已显示的图跨行移动，出图当帧不串图', (tester) async {
    for (final w in [40, 44, 48, 52]) {
      c.history.add(
        HistoryEntry(
          params: GenerationParams(),
          seed: w,
          batchSize: 1,
          width: w,
          height: 60,
          bytes: await tester.runAsync(() => solidPng(w, 60)),
        ),
      );
    }
    await showPanel(tester, width: 360, phone: true);
    await pumpUntilIo(tester, () => widths(tester).whereType<int>().length == 4);
    final first = tester.getRect(tile(0));
    final nextRow = tester.getRect(tile(3));
    final loaded = tester.element(thumbs.at(2));
    c.live = LiveBatch(1216, 832, 3);
    c.followGeneration();
    await tester.pump();
    final pending = find.byKey(const ValueKey('pending'));
    expect(tester.getRect(pending), first);
    expect(tester.getCenter(find.byType(LoadingRings)), first.center);
    expect(find.descendant(of: pending, matching: find.text('×3')), findsOneWidget);
    expect(tester.getRect(tile(2)), nextRow);
    expect(tester.element(thumbs.at(2)), same(loaded));
    expect(widths(tester), [40, 44, 48, 52]);
    final entry = HistoryEntry(
      params: GenerationParams(),
      seed: 1,
      batchSize: 1,
      bytes: await tester.runAsync(() => solidPng(56, 60)),
    );
    tester.binding.imageCache.clear();
    c.live = null;
    c.history.insert(0, entry);
    c.historyAdded++;
    c.select(entry);
    await tester.pump();
    expect(pending, findsNothing);
    expect(tester.getRect(tile(0)), first);
    expect(tester.element(thumbs.at(3)), same(loaded));
    expect(widths(tester), [null, 40, 44, 48, 52]);
    await pumpUntilIo(tester, () => widths(tester).first == 56);
    await unmountImageUi(tester);
  });

  testWidgets('手机两千条历史只构建视口附近的方格，跳到末尾也一样', (tester) async {
    await addPictures(tester, 2000);
    await showPanel(tester, width: 360, phone: true);
    expect(tile(0), findsOneWidget);
    expect(tile(1999), findsNothing);
    expect(thumbs.evaluate().length, inInclusiveRange(12, 36));
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable)).position;
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pump();
    expect(tile(0), findsNothing);
    expect(tile(1999), findsOneWidget);
    expect(thumbs.evaluate().length, inInclusiveRange(12, 36));
    await unmountImageUi(tester);
  });

  testWidgets('桌面竖栏和指定横栏保持原比例和间距', (tester) async {
    await addPictures(tester, 2);
    await showPanel(tester);
    final first = tester.getRect(tile(0));
    expect(first.size, const Size(124, 186));
    expect(tester.getTopLeft(tile(1)), first.bottomLeft + const Offset(0, 8));
    await showPanel(tester, width: 600, horizontal: true);
    final left = tester.getRect(tile(0));
    expect(left.height, 100);
    expect(left.width, closeTo(100 * 2 / 3, 0.001));
    expect(tester.getTopLeft(tile(1)), left.topRight + const Offset(8, 0));
    await unmountImageUi(tester);
  });

  testWidgets('连续两批插到最前面，已显示的缩略图当帧随记录下移，不串图', (tester) async {
    final entries = await tester.runAsync(
      () async => [
        for (final w in [40, 44, 48])
          HistoryEntry(
            params: GenerationParams(),
            seed: w,
            batchSize: 1,
            file: File('${temp.path}/$w.png')..writeAsBytesSync(await solidPng(w, 60)),
          ),
      ],
    );
    final [old, first, second] = entries!;
    c.history.add(old);
    await showPanel(tester);
    await pumpUntilIo(tester, () => widths(tester).contains(40));
    for (final e in [first, second]) {
      // 不依赖图片缓存命中，已经在显示的图仍然要跟着记录走。
      if (e == second) PaintingBinding.instance.imageCache.clear();
      c.history.insert(0, e);
      c.historyAdded++;
      c.select(e);
      await tester.pump();
      expect(widths(tester), e == first ? [null, 40] : [null, 44, 40]);
      await pumpUntilIo(tester, () => widths(tester).contains(e.seed));
    }
    expect(widths(tester), [48, 44, 40]);
    await tester.tap(thumbs.at(1));
    await tester.pump();
    expect(c.selected, first);
    c.removeFromHistory(second);
    await tester.pump();
    expect(widths(tester), [44, 40]);
    await unmountImageUi(tester);
    await c.flush();
  });

  testWidgets('首张还没解码就插入共用同一文件的变体原图，两条记录都能显示', (tester) async {
    final file = File('${temp.path}/shared.png');
    file.writeAsBytesSync((await tester.runAsync(() => solidPng(40, 60)))!);
    final params = GenerationParams();
    final first = HistoryEntry(params: params, seed: 1, batchSize: 1, file: file);
    final mirror = HistoryEntry(
      params: params,
      seed: 1,
      batchSize: 1,
      file: file,
      variationOriginal: true,
    );
    c.history.add(first);
    await showPanel(tester);
    c.history.insert(0, mirror);
    c.historyAdded++;
    c.select(mirror);
    await tester.pump();
    await pumpUntilIo(tester, () => widths(tester).whereType<int>().length == 2);
    expect(find.text('原图'), findsOneWidget);
    await tester.tap(thumbs.at(1));
    await tester.pump();
    expect(c.selected, first);
    await unmountImageUi(tester);
    await c.flush();
  });

  for (final phone in [false, true]) {
    testWidgets('${phone ? '手机方格' : '历史栏'}暂时读不到时显示重试，文件恢复后能在原位重新加载', (tester) async {
      final file = File('${temp.path}/missing.png');
      c.history.add(HistoryEntry(params: GenerationParams(), seed: 1, batchSize: 1, file: file));
      await showPanel(tester, width: phone ? 320 : 140, phone: phone);
      final retry = find.byTooltip('图片加载失败，点击重试');
      await pumpUntilIo(tester, () => retry.evaluate().isNotEmpty);
      file.writeAsBytesSync((await tester.runAsync(() => solidPng(40, 60)))!);
      await tester.tap(retry);
      await tester.pump();
      await pumpUntilIo(tester, () => widths(tester).contains(40));
      expect(retry, findsNothing);
      expect(c.selected, isNull);
      await unmountImageUi(tester);
    });
  }

  testWidgets('窄栏仍解成 240 宽，手机方格按图的实际物理宽度分档，居中显示完整图片', (tester) async {
    for (final (w, h) in [(400, 800), (800, 400), (640, 640)]) {
      final bytes = (await tester.runAsync(() => solidPng(w, h)))!;
      c.history.add(
        HistoryEntry(
          params: GenerationParams(),
          seed: w,
          batchSize: 1,
          width: w,
          height: h,
          file: w == 640 ? null : (File('${temp.path}/$w.png')..writeAsBytesSync(bytes)),
          bytes: w == 640 ? bytes : null,
        ),
      );
    }
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await showPanel(tester);
    List<ImageProvider> providers() =>
        tester.widgetList<Image>(thumbs).map((i) => i.image).toList();
    expect(
      providers(),
      everyElement(isA<LocalImageProvider>().having((p) => p.width, 'width', 240)),
    );
    await pumpUntilIo(tester, () => widths(tester).every((w) => w == 240));

    int? decodeWidth(ImageProvider image) => switch (image) {
      LocalImageProvider p => p.width,
      ResizeImage p => p.width,
      _ => fail('历史方格直接用了原图 $image'),
    };

    tester.view.devicePixelRatio = 3.5;
    tester.view.physicalSize = const Size(2100, 2800);
    await showPanel(tester, width: 360, phone: true);
    final small = providers();
    expect(small.map(decodeWidth), [240, 384, 384]);
    await showPanel(tester, width: 359, phone: true);
    expect(providers(), small, reason: '宽度微调沿用同一份缓存');
    await showPanel(tester, width: 430, phone: true);
    expect(providers().map(decodeWidth), [240, 576, 576]);
    await pumpUntilIo(tester, () => widths(tester).whereType<int>().length == 3);
    expect(widths(tester), [240, 576, 576]);
    for (final (i, entry) in c.history.indexed) {
      final image = tester.widget<Image>(thumbs.at(i));
      expect(image.image, isNot(entry.image));
      expect(image.fit, BoxFit.contain);
      expect(image.alignment, Alignment.center);
      final raw = find.descendant(of: tile(i), matching: find.byType(RawImage));
      expect(tester.getRect(raw), tester.getRect(tile(i)));
      final decoded = tester.widget<RawImage>(raw).image!;
      expect(decoded.width / decoded.height, closeTo(entry.width / entry.height, 0.001));
      final background = find.ancestor(of: raw, matching: find.byType(ColoredBox)).first;
      expect(tester.widget<ColoredBox>(background).color, Palette.inset);
    }
    await unmountImageUi(tester);
  });

  testWidgets('小屏方格的删除按钮不挡原图标记，多选时换成勾选标记', (tester) async {
    final entry = HistoryEntry(
      params: GenerationParams(),
      seed: 1,
      batchSize: 1,
      variationOriginal: true,
      bytes: await tester.runAsync(() => solidPng(40, 60)),
    );
    c.history.add(entry);
    c.select(entry);
    await showPanel(tester, width: 320, phone: true);
    final remove = find.descendant(of: tile(0), matching: find.byType(InkWell));
    final rect = tester.getRect(tile(0));
    final button = tester.getRect(remove);
    expect(button.right, closeTo(rect.right - 3, 0.001));
    expect(button.top, closeTo(rect.top + 3, 0.001));
    expect(button.left, greaterThan(tester.getTopRight(find.text('原图')).dx));
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(find.text('删掉这张图？'), findsOneWidget);
    await tester.tap(find.text('算了'));
    await tester.pumpAndSettle();
    c.toggleHistorySelection(entry);
    await tester.pump();
    expect(remove, findsNothing);
    expect(
      tester.getTopRight(find.byIcon(Icons.check_circle)),
      rect.topRight + const Offset(-4, 4),
    );
    await unmountImageUi(tester);
  });

  testWidgets('Ctrl / Shift 点导演工具的结果只提示没有参数，放大的照常复用', (tester) async {
    addTearDown(() => debugTouchOnly = null);
    debugTouchOnly = false;
    final bytes = (await tester.runAsync(() => solidPng(40, 60)))!;
    HistoryEntry entry(String tool, int seed) => HistoryEntry(
      params: GenerationParams(prompt: tool),
      seed: seed,
      batchSize: 1,
      tool: tool,
      toolParams: tool == 'lineart' ? {'tool': tool} : null,
      file: File('${temp.path}/$seed.png')..writeAsBytesSync(bytes),
    );
    c.history.addAll([entry('lineart', 11), entry('upscale', 22)]);
    c.params
      ..prompt = 'mine'
      ..seed = 42;
    await showPanel(tester);
    await pumpUntilIo(tester, () => widths(tester).every((w) => w == 40));

    Future<void> click(int index, List<LogicalKeyboardKey> keys) async {
      for (final k in keys) {
        await tester.sendKeyDownEvent(k);
      }
      await tester.tap(thumbs.at(index));
      for (final k in keys) {
        await tester.sendKeyUpEvent(k);
      }
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> clearMessage() async {
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
    }

    const ctrl = LogicalKeyboardKey.controlLeft, shift = LogicalKeyboardKey.shiftLeft;
    for (final keys in [
      [ctrl],
      [shift],
      [ctrl, shift],
    ]) {
      await click(0, keys);
      expect(find.text('这张图没有可以复用的参数和种子'), findsOneWidget);
      expect((c.params.prompt, c.params.seed), ('mine', 42));
      await clearMessage();
    }
    await click(1, [ctrl, shift]);
    expect((c.params.prompt, c.params.seed), ('upscale', 22));
    await clearMessage();

    String? tip(int index) => tester
        .widget<Tooltip>(find.ancestor(of: thumbs.at(index), matching: find.byType(Tooltip)).first)
        .message;
    expect(tip(0), isEmpty);
    expect(tip(1), 'Ctrl+点击：复用参数（不含种子）');
    await showPanel(tester, director: true);
    expect(tip(0), 'Ctrl+点击：复用导演工具设置');
    expect(tip(1), isEmpty);
    await unmountImageUi(tester);
  });

  testWidgets('长按历史图：电脑上弹键盘操作提示，手机上不弹，选中的那张直接有删除按钮', (tester) async {
    final file = File('${temp.path}/a.png');
    file.writeAsBytesSync((await tester.runAsync(() => solidPng(40, 60)))!);
    final entry = HistoryEntry(params: GenerationParams(), seed: 1, batchSize: 1, file: file);
    c.history.add(entry);
    c.select(entry);
    addTearDown(() => debugTouchOnly = null);

    debugTouchOnly = false;
    await showPanel(tester);
    await pumpUntilIo(tester, () => widths(tester).contains(40));
    expect(find.byIcon(Icons.close), findsNothing, reason: '电脑上悬停才出删除按钮');
    await tester.longPress(thumbs);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Ctrl+点击'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));

    debugTouchOnly = true;
    await showPanel(tester);
    await tester.longPress(thumbs);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Ctrl+点击'), findsNothing);
    expect(find.byIcon(Icons.close), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await unmountImageUi(tester);
  });
}

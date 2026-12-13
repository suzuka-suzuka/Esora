import 'dart:io';

import 'package:esora/api/generation.dart';
import 'package:esora/app/app.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/local_image.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/touch.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/history_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'image_ops_test.dart' show solidPng;

void main() {
  late Directory temp;
  late GenerateController c;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('esora_history_panel_');
    c = GenerateController(
      settings: AppSettings(),
      settingsStore: SettingsStore(File('${temp.path}/settings.json')),
      imageStore: ImageStore(temp),
    );
  });

  tearDown(() {
    c.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<void> showPanel(WidgetTester tester, {double width = 140}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: SizedBox(
            width: width,
            child: ListenableBuilder(
              listenable: c,
              builder: (_, _) => HistoryPanel(controller: c),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> waitUntil(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 100 && !ready(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(ready(), isTrue);
  }

  final thumbs = find.byType(Image);
  List<int?> widths(WidgetTester tester) => [
    for (var i = 0; i < thumbs.evaluate().length; i++)
      tester
          .widgetList<RawImage>(find.descendant(of: thumbs.at(i), matching: find.byType(RawImage)))
          .firstOrNull
          ?.image
          ?.width,
  ];

  testWidgets('生成中最前面有一格占位（中间加载图标，多张标张数），点了回去看生成中的那批', (tester) async {
    c
      ..pendingBatch = true
      ..pendingCount = 2
      ..pendingWidth = 832
      ..pendingHeight = 1216;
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
    await waitUntil(tester, () => widths(tester).contains(40));
    for (final e in [first, second]) {
      // 不依赖图片缓存命中，已经在显示的图仍然要跟着记录走。
      if (e == second) PaintingBinding.instance.imageCache.clear();
      c.history.insert(0, e);
      c.historyAdded++;
      c.select(e);
      await tester.pump();
      expect(widths(tester), e == first ? [null, 40] : [null, 44, 40]);
      await waitUntil(tester, () => widths(tester).contains(e.seed));
    }
    expect(widths(tester), [48, 44, 40]);
    await tester.tap(thumbs.at(1));
    await tester.pump();
    expect(c.selected, first);
    c.removeFromHistory(second);
    await tester.pump();
    expect(widths(tester), [44, 40]);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(c.flush);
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
    await waitUntil(tester, () => widths(tester).whereType<int>().length == 2);
    expect(find.text('原图'), findsOneWidget);
    await tester.tap(thumbs.at(1));
    await tester.pump();
    expect(c.selected, first);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(c.flush);
  });

  testWidgets('历史图暂时读不到时显示重试，文件恢复后能在原位重新加载', (tester) async {
    final file = File('${temp.path}/missing.png');
    c.history.add(HistoryEntry(params: GenerationParams(), seed: 1, batchSize: 1, file: file));
    await showPanel(tester);
    final retry = find.byTooltip('图片加载失败，点击重试');
    await waitUntil(tester, () => retry.evaluate().isNotEmpty);
    file.writeAsBytesSync((await tester.runAsync(() => solidPng(40, 60)))!);
    await tester.tap(retry);
    await tester.pump();
    await waitUntil(tester, () => widths(tester).contains(40));
    expect(retry, findsNothing);
    expect(c.selected, isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('窄栏里用缩略图；手机上整宽一列直接用原图，和大图区共用', (tester) async {
    final file = File('${temp.path}/big.png');
    file.writeAsBytesSync((await tester.runAsync(() => solidPng(400, 600)))!);
    final entry = HistoryEntry(params: GenerationParams(), seed: 1, batchSize: 1, file: file);
    c.history.add(entry);
    ImageProvider shown() => tester.widget<Image>(thumbs).image;

    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    await showPanel(tester);
    expect(shown(), isA<LocalImageProvider>().having((p) => p.width, 'width', historyThumbWidth));
    await waitUntil(tester, () => widths(tester).contains(historyThumbWidth));

    tester.view.devicePixelRatio = 3;
    await showPanel(tester, width: 392);
    expect(shown(), entry.image);
    await waitUntil(tester, () => widths(tester).contains(400));
    await tester.pumpWidget(const SizedBox());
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
    await waitUntil(tester, () => widths(tester).contains(40));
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
    await tester.pumpWidget(const SizedBox());
  });
}

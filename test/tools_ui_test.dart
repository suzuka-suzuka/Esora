import 'dart:convert';
import 'dart:io';

import 'package:esora/api/generation.dart';
import 'package:esora/api/nai_client.dart';
import 'package:esora/app/app.dart';
import 'package:esora/app/palette.dart';
import 'package:esora/core/png_metadata.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/touch.dart';
import 'package:esora/features/generate/director_page.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/generate_page.dart';
import 'package:esora/features/generate/image_area.dart';
import 'package:esora/features/generate/import_flow.dart';
import 'package:esora/features/generate/layout/page_layout.dart';
import 'package:esora/features/generate/output_picture.dart';
import 'package:esora/features/generate/photo_pager.dart';
import 'package:esora/features/generate/progress_bar.dart';
import 'package:esora/features/generate/prompt_field.dart';
import 'package:esora/features/generate/touch_preview.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'image_fields_test.dart' show hiddenPng;
import 'image_ops_test.dart' show solidPng;
import 'support/test_stores.dart';
import 'support/widget_io.dart';

void main() {
  http.Response account() => http.Response(
    jsonEncode({
      'tier': 3,
      'active': true,
      'trainingStepsLeft': {'fixedTrainingStepsLeft': 500},
    }),
    200,
  );

  GenerateController makeController({String prompt = ''}) {
    final client = MockClient((request) async {
      if (request.url.path == '/ai/generate-image/suggest-tags') {
        return http.Response(
          jsonEncode({
            'tags': [
              {'tag': 'long hair', 'count': 50000},
              {'tag': 'long sleeves', 'count': 20000},
            ],
          }),
          200,
        );
      }
      return account();
    });
    return GenerateController(
      settings: AppSettings(
        baseUrl: 'relay.example.com',
        apiKey: 'k',
        params: GenerationParams(model: ImageModel.v45Full, steps: 28, prompt: prompt),
      ),
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
      clientFactory: (s) => NaiClient(baseUrl: s.baseUrl, apiKey: s.apiKey, httpClient: client),
    );
  }

  Future<void> pump(WidgetTester tester, GenerateController c) async {
    tester.view.physicalSize = const Size(1500, 1500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: GeneratePage(
          settings: c.settings,
          settingsStore: c.settingsStore,
          imageStore: c.imageStore,
          controller: c,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> finish(WidgetTester tester, GenerateController c) async {
    await tester.pumpWidget(const SizedBox());
    await c.flush();
    c.dispose();
  }

  testWidgets('像素修整时回到生成页，画布显示等待进度，生成按钮不可用', (t) async {
    final c = makeController();
    await pump(t, c);
    c.task = GenerationTask.pixelSnap;
    c.directorParamsChanged();
    await t.pump();
    final bar = t.widget<GenerationProgressBar>(find.byType(GenerationProgressBar));
    expect(bar.generating, isTrue);
    expect(bar.progress, isNull);
    expect(find.text('像素修整中…'), findsOneWidget);
    final button = find.descendant(of: find.byType(GenerateButton), matching: find.byType(InkWell));
    expect(t.widget<InkWell>(button).onTap, isNull);
    c.task = null;
    c.directorParamsChanged();
    await t.pumpAndSettle();
    expect(t.widget<GenerationProgressBar>(find.byType(GenerationProgressBar)).generating, isFalse);
    expect(t.widget<InkWell>(button).onTap, isNotNull);
    await finish(t, c);
  });

  testWidgets('参考图面板：Vibe 和精准参考的设置跟着模型变', (tester) async {
    final c = makeController(prompt: 'x');
    await pump(tester, c);
    expect(find.text('Vibe 迁移'), findsOneWidget);
    expect(find.text('精准参考'), findsOneWidget);

    await tester.runAsync(() async {
      final image = await solidPng(64, 64);
      await c.addVibeImage(image);
      c.vibes.single.name = '雨天';
      await c.addPreciseImage(image);
    });
    await tester.pumpAndSettle();
    expect(find.text('雨天'), findsOneWidget);
    expect(find.text('参考强度'), findsOneWidget);
    expect(find.text('信息提取'), findsOneWidget);
    expect(find.text('保真度'), findsOneWidget);
    expect(find.textContaining('两种只能用一种'), findsOneWidget);

    // V5 没有 Vibe：卡片隐藏（V4.5 那组还在，换回去就有）。
    c.update((p) => p.model = ImageModel.v5Full);
    await tester.pumpAndSettle();
    expect(find.text('Vibe 迁移'), findsNothing);
    expect(find.text('保真度'), findsNothing);
    expect(find.text('保留原服装'), findsOneWidget);
    // 基础生成由 Opus 额度覆盖，但精准参考仍要付点数。
    expect(c.cost!.anlas, 5);
    expect(find.byTooltip('预计消耗点数'), findsOneWidget);
    expect(find.byTooltip('使用 Opus 免费额度'), findsNothing);
    expect(tester.takeException(), isNull);
    await finish(tester, c);
  });

  testWidgets('种子：电脑上右键复制；手机上长按复制，不弹写着右键的提示', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
      call,
    ) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
      debugTouchOnly = null;
    });
    final c = makeController(prompt: 'x');
    late Uint8List bytes;
    await tester.runAsync(() async => bytes = await solidPng(64, 96));
    final entry = HistoryEntry(params: GenerationParams(), seed: 4321, batchSize: 1, bytes: bytes);
    c.history.add(entry);
    c.selected = entry;
    final seed = find.text('4321');

    debugTouchOnly = false;
    await pump(tester, c);
    await tester.tap(seed, buttons: kSecondaryButton);
    await tester.pump();
    expect(copied, ['4321']);
    // 等提示条进场、停 3 秒、退场，别挡住下面的种子。
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    debugTouchOnly = true;
    await pump(tester, c);
    await tester.longPress(seed);
    await tester.pump(const Duration(milliseconds: 100));
    expect(copied, ['4321', '4321']);
    expect(find.textContaining('右键'), findsNothing);
    expect(find.text('已复制种子 4321'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await finish(tester, c);
  });

  testWidgets('工具条：导演工具的结果没有复用参数和种子，放大的和普通的照常有', (tester) async {
    final c = makeController(prompt: 'x');
    late Uint8List bytes;
    await tester.runAsync(() async => bytes = await solidPng(64, 96));
    // '线稿' 是以前存的历史里的写法。
    for (final (tool, shown) in [
      (null, true),
      ('upscale', true),
      ('线稿', false),
      for (final t in DirectorTool.values) (t.id, false),
      ('放大线稿', false),
    ]) {
      final entry = HistoryEntry(
        params: GenerationParams(),
        seed: 4321,
        batchSize: 1,
        bytes: bytes,
        tool: tool == '放大线稿' ? 'upscale' : tool,
        // 循环里前一张是导演工具的结果。
        original: tool == '放大线稿' ? c.history.first : null,
      );
      c.history.insert(0, entry);
      c.selected = entry;
      await pump(tester, c);
      final count = shown ? findsOneWidget : findsNothing;
      expect(find.text('4321'), count, reason: '$tool');
      expect(find.byTooltip('复用参数（不含种子）'), count, reason: '$tool');
      expect(find.byTooltip('变体'), findsOneWidget, reason: '$tool');
    }
    expect(tester.takeException(), isNull);
    await finish(tester, c);
  });

  testWidgets('图片工具栏：按住眼睛看原图，松开、取消、失焦或选别的图都恢复', (tester) async {
    debugTouchOnly = false;
    addTearDown(() => debugTouchOnly = null);
    final c = makeController();
    c.settings.simpleOutputViewer = true;
    final source = HistoryEntry(
      params: GenerationParams(),
      seed: 4321,
      batchSize: 1,
      bytes: await tester.runAsync(() => solidPng(64, 96)),
    );
    final result = HistoryEntry(
      params: source.params,
      seed: source.seed,
      batchSize: 1,
      bytes: await tester.runAsync(() => solidPng(64, 96, Colors.blue)),
      tool: 'lineart',
      original: source,
    );
    c.history.addAll([result, source]);
    c.select(result);
    await pump(tester, c);
    const label = '按住查看原图';
    final eye = find.bySemanticsLabel(label);
    final picture = find.descendant(of: find.byType(OutputPicture), matching: find.byType(Image));
    void check(bool held) {
      expect(find.byType(PhotoPager), findsNothing);
      expect(c.selected, same(result));
      expect(c.showingOriginal, held);
      expect(tester.widget<Image>(picture).image, (held ? source : result).image);
      final icon = tester.widget<Icon>(find.descendant(of: eye, matching: find.byType(Icon)));
      expect(icon.icon, held ? Icons.visibility : Icons.visibility_outlined);
      expect(icon.color, held ? Palette.accent : Palette.text);
    }

    expect(viewerWidgetInfo('display.old-compare')!.name, label);
    expect(find.byTooltip(label), findsOneWidget);
    expect(find.text('4321'), findsNothing);
    expect(find.byTooltip('复用参数（不含种子）'), findsNothing);
    expect(tester.getSize(eye), tester.getSize(find.byTooltip('钉到钉图板')));
    check(false);
    for (final cancel in [false, true]) {
      final press = await tester.startGesture(
        tester.getCenter(eye),
        kind: cancel ? PointerDeviceKind.touch : PointerDeviceKind.mouse,
      );
      await tester.pump();
      check(true);
      if (cancel) {
        await press.cancel();
      } else {
        await press.up();
      }
      await tester.pump();
      check(false);
    }

    final focus = Focus.of(tester.element(find.byIcon(Icons.visibility_outlined)));
    focus.requestFocus();
    await tester.pump();
    for (final key in [LogicalKeyboardKey.space, LogicalKeyboardKey.enter]) {
      await tester.sendKeyDownEvent(key);
      await tester.pump();
      check(true);
      if (key == LogicalKeyboardKey.enter) {
        focus.unfocus();
        await tester.pumpAndSettle();
        check(false);
      }
      await tester.sendKeyUpEvent(key);
      await tester.pump();
      check(false);
    }

    c.settings.imageLayoutPresetId = 'layout-e';
    c.settingsChanged();
    await tester.pumpAndSettle();
    expect(tester.getSize(eye), tester.getSize(find.byTooltip('钉到钉图板')));
    final press = await tester.startGesture(tester.getCenter(eye));
    await tester.pump();
    check(true);
    c.select(source);
    await tester.pump();
    expect(eye, findsNothing);
    expect(c.showingOriginal, isFalse);
    await press.up();
    await finish(tester, c);
  });

  testWidgets('图片工具栏：增强、放大、导演工具的对话框', (tester) async {
    final c = makeController(prompt: 'x');
    late Uint8List bytes;
    await tester.runAsync(() async => bytes = await solidPng(832, 1216));
    final entry = HistoryEntry(
      params: GenerationParams(model: ImageModel.v45Full, steps: 28),
      seed: 5,
      batchSize: 1,
      bytes: bytes,
    );
    c.history.add(entry);
    c.selected = entry;
    await pump(tester, c);
    await c.refreshAccount();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('增强'));
    await tester.pumpAndSettle();
    expect(find.text('幅度'), findsOneWidget);
    expect(find.textContaining('预计'), findsOneWidget);
    expect(find.textContaining('1280 × 1856'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    c.update((p) => p.model = ImageModel.v5Full);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('增强'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1×'));
    await tester.pumpAndSettle();
    expect(find.text('使用 Opus 免费额度'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('放大 4 倍'));
    await tester.pumpAndSettle();
    expect(find.textContaining('3328 × 4864'), findsOneWidget);
    expect(find.text('1 点'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('钉到钉图板'));
    await tester.pumpAndSettle();
    expect(c.isPinned(entry), true);
    expect(tester.takeException(), isNull);
    await finish(tester, c);
  });

  Future<void> pumpDirector(WidgetTester tester, GenerateController c) async {
    tester.view.physicalSize = const Size(392, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => openDirectorPage(context, c),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('手机宽度的导演工具：一张大图切原图和结果，底栏选工具、开历史，返回键先关历史', (tester) async {
    debugTouchOnly = false;
    addTearDown(() => debugTouchOnly = null);
    final c = makeController();
    final png = await tester.runAsync(() => solidPng(64, 96));
    await tester.runAsync(() => c.addDirectorInput(png!, name: 'a.png'));
    await pumpDirector(tester, c);
    expect(find.text('导演工具'), findsOneWidget);
    expect(find.text('64 × 96'), findsOneWidget, reason: '先看原图');

    await tester.tap(find.text('结果'));
    await tester.pump();
    expect(find.text('64 × 96'), findsNothing);
    await tester.tap(find.text('原图'));
    await tester.pump();
    expect(find.text('64 × 96'), findsOneWidget);

    // 底栏左边下拉选工具：换成表情后，设置竖着排在上面。
    expect(find.textContaining('只适用于动漫风格'), findsNothing);
    await tester.tap(find.text('移除背景'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('表情').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(c.directorTool, DirectorTool.emotion);
    expect(find.textContaining('只适用于动漫风格'), findsOneWidget);

    // 历史整页打开，返回键先关历史，还在导演工具里。
    await tester.tap(find.byTooltip('历史'));
    await tester.pump();
    expect(find.text('历史'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('历史'), findsNothing);
    expect(find.text('导演工具'), findsOneWidget);

    // 电脑上的窄窗口也用这个布局，结果仍是单图。
    final output = await tester.runAsync(() => solidPng(64, 96, Colors.blue));
    c.history.addAll([
      for (final seed in [1, 2])
        HistoryEntry(
          params: GenerationParams(width: 64, height: 96),
          seed: seed,
          batchSize: 1,
          bytes: output,
        ),
    ]);
    c.select(c.history.first);
    await tester.pumpAndSettle();
    expect(find.byType(PhotoPager), findsNothing);
    final center = tester.getCenter(find.image(c.history.first.image));
    await tester.dragFrom(center, const Offset(-200, 0));
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(c.selected, same(c.history.first));
    expect(find.byType(FullscreenImage), findsNothing);
    await finish(tester, c);
  });

  testWidgets('手机导演工具：输入图不翻页，结果和全屏共用历史，像素修整不插值，按住眼睛看原图', (t) async {
    debugTouchOnly = true;
    addTearDown(() => debugTouchOnly = null);
    final c = makeController();
    c.settings
      ..imageScaleUp = false
      ..transparencyBackground = 'red';
    final source = HistoryEntry(
      params: GenerationParams(width: 64, height: 96),
      seed: 5,
      batchSize: 1,
      bytes: await t.runAsync(() => solidPng(64, 96)),
    );
    final pixels = HistoryEntry(
      params: source.params,
      seed: source.seed,
      batchSize: 1,
      width: 16,
      height: 24,
      bytes: await t.runAsync(() => solidPng(16, 24, Colors.blue)),
      tool: DirectorTool.pixelSnap.id,
      original: source,
    );
    c.history.addAll([pixels, source]);
    c.select(pixels);
    await t.runAsync(() => c.sendToDirector(source));
    await pumpDirector(t, c);
    final input = find.byType(TouchPreview);
    expect(find.descendant(of: input, matching: find.byType(InteractiveViewer)), findsOneWidget);
    expect(find.byType(PhotoPager), findsNothing);
    await t.drag(input, const Offset(-200, 0));
    await t.pumpAndSettle();
    expect(c.selected, same(pixels));
    expect(find.byType(FullscreenImage), findsNothing);
    await t.tap(find.text('结果'));
    await t.pumpAndSettle();

    final pager = find.byType(PhotoPager).hitTestable();
    final current = find.descendant(of: pager, matching: find.byType(RawImage)).hitTestable();
    int? width() => t.widgetList<RawImage>(current).singleOrNull?.image?.width;
    Future<void> checkPixels() async {
      await pumpUntilIo(t, () => width() == pixels.width);
      expect(c.selected, same(pixels));
      expect(t.widget<RawImage>(current).filterQuality, FilterQuality.none);
      expect(t.getSize(current).width, closeTo(t.getSize(pager).width, 0.01));
      final background = find.ancestor(
        of: current,
        matching: find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is TransparencyPainter,
        ),
      );
      expect((t.widget<CustomPaint>(background).painter as TransparencyPainter).mode, 'checker');
    }

    Future<void> swipe(double dx) async {
      await t.timedDrag(pager, Offset(dx, 0), const Duration(milliseconds: 200));
      await t.pumpAndSettle();
    }

    await checkPixels();
    await swipe(-200);
    expect(c.selected, same(source));
    expect(find.text('64 × 96'), findsOneWidget);
    expect(find.byType(FullscreenImage), findsNothing);
    await t.tap(pager);
    await t.pump();
    expect(find.byType(FullscreenImage), findsOneWidget);
    await t.pumpAndSettle();
    final eye = find.bySemanticsLabel('按住查看原图');
    expect(eye, findsNothing);
    await swipe(200);
    await checkPixels();
    final hold = await t.startGesture(t.getCenter(eye));
    await t.pump();
    await pumpUntilIo(t, () => width() == source.width);
    await pixels.image.evict();
    await hold.up();
    await t.pump();
    expect(width(), pixels.width, reason: '松开时第一帧就恢复像素图');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('16 × 24'), findsOneWidget);
    await checkPixels();
    await finish(t, c);
  });

  testWidgets('手机导演工具的结果绕双指中心放大，放大后只平移，换图重新适应', (t) async {
    debugTouchOnly = true;
    addTearDown(() => debugTouchOnly = null);
    final c = makeController();
    final bytes = await t.runAsync(() => solidPng(64, 96));
    final [first, second] = [
      for (final seed in [2, 1])
        HistoryEntry(
          params: GenerationParams(width: 64, height: 96),
          seed: seed,
          batchSize: 1,
          bytes: bytes,
        ),
    ];
    c.history.addAll([first, second]);
    c.select(first);
    await pumpDirector(t, c);
    final pager = find.byType(PhotoPager);
    final center = t.getCenter(pager);
    Rect rect(HistoryEntry entry) =>
        t.getRect(find.byWidgetPredicate((w) => w is OutputPicture && w.entry == entry));
    final fit = rect(first);
    final a = await t.startGesture(center + const Offset(120, 0));
    await a.moveBy(const Offset(-130, 0));
    await t.pump();
    final b = await t.startGesture(center + const Offset(50, 0));
    for (var i = 0; i < 4; i++) {
      await a.moveBy(const Offset(-12.5, 0));
      await b.moveBy(const Offset(17.5, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await b.up();
    await a.up();
    await t.pumpAndSettle();
    final zoomed = rect(first);
    expect(zoomed.width, closeTo(3 * fit.width, 0.01));
    expect(zoomed.center.dx + 20 * 3, closeTo(center.dx + 30, 0.01));
    await t.drag(pager, const Offset(-210, 0));
    await t.pumpAndSettle();
    expect(c.selected, same(first));
    expect(rect(first).center.dx, lessThan(zoomed.center.dx - 120));
    await t.drag(pager, const Offset(-600, 0));
    await t.pumpAndSettle();
    expect(c.selected, same(first));
    expect(rect(first).right, closeTo(t.getRect(pager).right, 0.01));
    c.select(second);
    await t.pump();
    expect(rect(second), fit);
    await finish(t, c);
  });

  testWidgets('手机导演工具：运行时不能翻页，拖动结果时切换条、尺寸和按钮不动', (t) async {
    debugTouchOnly = true;
    addTearDown(() => debugTouchOnly = null);
    final c = makeController();
    final bytes = await t.runAsync(() => solidPng(64, 96));
    final batch = Object();
    const tool = DirectorTool.removeBackground;
    final variants = [
      for (final (index, variant) in tool.variantIds!.indexed)
        HistoryEntry(
          params: GenerationParams(width: 64, height: 96),
          seed: 5,
          batch: batch,
          index: index,
          batchSize: 3,
          bytes: bytes,
          tool: tool.id,
          variant: variant,
        ),
    ];
    for (final entry in variants) {
      entry.variants = variants;
    }
    c.history.addAll(variants);
    c.select(variants.first);
    await pumpDirector(t, c);
    final pager = find.byType(PhotoPager);
    final center = t.getCenter(pager);
    c.task = GenerationTask.pixelSnap;
    c.directorParamsChanged();
    await t.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await t.dragFrom(center, const Offset(-200, 0));
    await t.tapAt(center);
    await t.pump();
    expect(c.selected, same(variants.first));
    expect(find.byType(FullscreenImage), findsNothing);
    c.task = null;
    c.directorParamsChanged();
    await t.pumpAndSettle();

    List<Rect> controls() => [
      t.getRect(find.text('蒙版')),
      t.getRect(find.text('64 × 96')),
      t.getRect(find.byIcon(Icons.download_outlined)),
    ];
    final before = controls();
    final finger = await t.startGesture(center);
    await finger.moveBy(const Offset(-30, 0));
    await finger.moveBy(const Offset(-140, 0));
    await t.pump();
    expect(controls(), before);
    expect(c.selected, same(variants.first));
    await finger.up();
    await t.pumpAndSettle();
    expect(c.selected, same(variants[1]));
    await finish(t, c);
  });

  testWidgets('权重高亮：{} [] 和数字权重换颜色', (tester) async {
    final controller = PromptTextController(text: 'a, {b}, [c], 1.5::d::, -1::e::, ||f|g||');
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) {
            context = ctx;
            return const SizedBox();
          },
        ),
      ),
    );
    const white = Color(0xFFFFFFFF);
    final span = controller.buildTextSpan(
      context: context,
      style: const TextStyle(color: white),
      withComposing: false,
    );
    Color? colorOf(String text) {
      for (final s in span.children!.cast<TextSpan>()) {
        if (s.text!.contains(text)) return s.style?.color;
      }
      return null;
    }

    expect(span.toPlainText(), controller.text);
    expect(colorOf('a'), white);
    expect(colorOf('b'), isNot(white));
    expect(colorOf('c'), isNot(white));
    expect(colorOf('b'), isNot(colorOf('c')));
    expect(colorOf('d'), isNot(white));
    expect(colorOf('e'), isNot(colorOf('d')));
    expect(colorOf('||f|g||'), isNot(white));

    controller.highlight = false;
    final plain = controller.buildTextSpan(context: context, withComposing: false);
    expect(plain.children, isNull);
  });

  testWidgets('标签补全：Tab 选中；@ 插入片段', (tester) async {
    final c = makeController();
    c.settings.chunks.add(PromptChunk(label: '发型', expansion: 'long hair, ponytail'));
    await pump(tester, c);
    final field = find.byType(TextField).first;

    await tester.enterText(field, '1girl, long');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('long hair'), findsOneWidget);
    expect(find.text('5.0 万'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(c.params.prompt, '1girl, long sleeves, ');

    await tester.enterText(field, '1girl, @发');
    await tester.pumpAndSettle();
    expect(find.text('发型'), findsOneWidget);
    await tester.tap(find.text('发型'));
    await tester.pumpAndSettle();
    expect(c.params.prompt, '1girl, !macro:发型!');
    expect(find.text('long hair'), findsNothing);
    expect(tester.takeException(), isNull);
    await finish(tester, c);
  });

  testWidgets('双击提示词里的片段展开成内容，连同里面引用的片段；能撤销；点空白、点一下、没有的片段不动', (tester) async {
    const text = 'girl, !macro:外景!, !macro:夜晚!';
    final c = makeController(prompt: text);
    c.saveChunk(PromptChunk(label: '夜晚', expansion: 'starry sky'));
    c.saveChunk(PromptChunk(label: '外景', expansion: '!macro:夜晚!, field'));
    await pump(tester, c);
    final field = find.byType(PromptField).first;
    PromptTextController controller() => tester.widget<PromptField>(field).controller;
    final render = tester
        .state<EditableTextState>(find.descendant(of: field, matching: find.byType(EditableText)))
        .renderEditable;
    Rect boxOf(String reference) {
      final start = controller().text.indexOf(reference);
      final box = render
          .getBoxesForSelection(
            TextSelection(baseOffset: start, extentOffset: start + reference.length),
          )
          .first
          .toRect();
      return render.localToGlobal(box.topLeft) & box.size;
    }

    Future<void> doubleTap(Offset at) async {
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(at);
      await tester.pumpAndSettle(const Duration(milliseconds: 600));
    }

    await tester.tapAt(boxOf('!macro:外景!').center);
    await tester.pump(const Duration(milliseconds: 600));
    expect(c.params.prompt, text);

    await doubleTap(boxOf('!macro:外景!').center);
    expect(c.params.prompt, 'girl, starry sky, field, !macro:夜晚!');
    expect(
      controller().selection,
      const TextSelection.collapsed(offset: 'girl, starry sky, field'.length),
    );

    // 行尾空白离最后那个片段最近，但没点在它上面。
    await doubleTap(boxOf('!macro:夜晚!').centerRight + const Offset(20, 0));
    expect(c.params.prompt, 'girl, starry sky, field, !macro:夜晚!');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(c.params.prompt, text);

    await tester.enterText(field, '!macro:没有!');
    await tester.pumpAndSettle();
    await doubleTap(boxOf('!macro:没有!').center);
    expect(c.params.prompt, '!macro:没有!');
    await finish(tester, c);
  });

  testWidgets('图生图的上传和换一张都先问用途；带 Vibe 的图和 Vibe 文件直接加进 Vibe', (tester) async {
    final temp = Directory.systemTemp.createTempSync('esora_upload');
    addTearDown(() => temp.deleteSync(recursive: true));
    final c = makeController();
    final vibe = jsonEncode({
      'identifier': 'novelai-vibe-transfer',
      'version': 1,
      'type': 'encoding',
      'id': 'a' * 64,
      'encodings': {
        'v4-5full': {
          'b' * 64: {
            'encoding': base64Encode([1, 2, 3]),
            'params': {'information_extracted': 1},
          },
        },
      },
      'name': '雨天',
      'importInfo': {
        'model': 'nai-diffusion-4-5-full',
        'information_extracted': 1,
        'strength': 0.6,
      },
    });
    late File image, other, vibeImage;
    await tester.runAsync(() async {
      image = File('${temp.path}/a.png')..writeAsBytesSync(await solidPng(64, 96));
      final bytes = await solidPng(96, 64);
      other = File('${temp.path}/b.png')..writeAsBytesSync(bytes);
      vibeImage = File('${temp.path}/c.png')
        ..writeAsBytesSync(writePngText(bytes, {'naidata': base64Encode(utf8.encode(vibe))}));
    });
    final vibeFile = File('${temp.path}/d.naiv4vibe')..writeAsStringSync(vibe);

    var picked = image;
    const channel = MethodChannel('plugins.flutter.io/file_selector');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => [picked.path]);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await pump(tester, c);

    final dialog = find.byType(Dialog);
    Future<void> upload(String tooltip, File file) async {
      picked = file;
      await tester.tap(find.byTooltip(tooltip));
      await tester.pump();
    }

    Future<void> use(String label) async {
      await pumpUntilIo(tester, () => find.text('这张图要怎么用？').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: dialog, matching: find.text(label)));
      await tester.pumpAndSettle();
    }

    await upload('上传图片', image);
    await pumpUntilIo(tester, () => dialog.evaluate().isNotEmpty);
    expect(c.baseImage, isNull);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: dialog, matching: find.byTooltip('关闭')));
    await tester.pumpAndSettle();
    expect(c.baseImage, isNull);

    await upload('上传图片', image);
    await use('图生图');
    await pumpUntilIo(tester, () => c.baseImage != null);
    await tester.pumpAndSettle();

    await upload('换一张', other);
    await use('精准参考');
    await pumpUntilIo(tester, () => c.preciseRefs.isNotEmpty);
    await tester.pumpAndSettle();
    expect(c.baseImage!.height, 96, reason: '选了别的用途，基础图不变');

    for (final (i, file) in [vibeImage, vibeFile].indexed) {
      await upload('换一张', file);
      await pumpUntilIo(tester, () => c.vibes.length == i + 1);
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
    }
    expect(c.baseImage!.height, 96);
    await finish(tester, c);
  });

  testWidgets('导入图片对话框：取消勾选的项不改，勾了设置才导入步数', (tester) async {
    final c = makeController(prompt: 'mine');
    await pump(tester, c);
    late Uint8List image;
    await tester.runAsync(() async {
      image = writePngText(await solidPng(64, 64), {
        'Software': 'NovelAI',
        'Source': 'NovelAI Diffusion V4.5 1229B44F',
        'Comment': jsonEncode({
          'prompt': 'theirs',
          'uc': 'their uc',
          'steps': 12,
          'seed': 42,
          'width': 832,
          'height': 1216,
          'request_type': 'Img2ImgRequest',
        }),
      });
    });
    showImageImportDialog(tester.element(find.byType(GeneratePage)), c, image);
    await tester.pumpAndSettle();
    expect(find.text('这张图要怎么用？'), findsOneWidget);
    expect(find.text('这张图带着生成参数！'), findsOneWidget);
    expect(find.textContaining('用了图生图'), findsOneWidget);
    await tester.tap(find.text('负面提示词').last);
    await tester.tap(find.text('设置').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入参数'));
    await tester.pumpAndSettle();
    expect(c.params.prompt, 'theirs');
    expect(c.params.negativePrompt, isNot('their uc'));
    expect(c.params.steps, 12);
    expect(c.params.model, ImageModel.v45Full);
    expect(c.params.seed, isNull);
    expect(c.importOptions.uc, false);
    // 提示词框按新参数重建。
    expect(find.text('theirs'), findsOneWidget);

    // 文字块丢了、参数藏在透明度里的图要解码，在后台读完再弹出来。
    await tester.runAsync(() async {
      showImageImportDialog(tester.element(find.byType(GeneratePage)), c, hiddenPng());
      while (find.text('这张图要怎么用？').evaluate().isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入参数'));
    await tester.pumpAndSettle();
    expect(c.params.prompt, '风');
    await finish(tester, c);
  });
}

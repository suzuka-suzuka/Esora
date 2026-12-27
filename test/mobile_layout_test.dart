import 'dart:io';

import 'package:esora/api/generation.dart';
import 'package:esora/api/nai_client.dart' show AccountInfo;
import 'package:esora/app/app.dart';
import 'package:esora/app/palette.dart';
import 'package:esora/app/shell.dart';
import 'package:esora/core/android_bridge.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/touch.dart';
import 'package:esora/features/gallery/gallery_page.dart';
import 'package:esora/features/gallery/thumbnails.dart';
import 'package:esora/features/generate/canvas_editor.dart';
import 'package:esora/features/generate/director_page.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/generate_page.dart';
import 'package:esora/features/generate/history_panel.dart';
import 'package:esora/features/generate/import_flow.dart';
import 'package:esora/features/generate/mobile_layout.dart';
import 'package:esora/features/generate/touch_preview.dart';
import 'package:esora/features/generate/widgets.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show MethodChannel, MethodCall, SystemChrome;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'image_ops_test.dart' show solidPng;
import 'support/test_stores.dart';
import 'support/widget_io.dart';

void main() {
  late Directory temp;
  late GenerateController c;
  final bar = find.byKey(const ValueKey('mobile-prompt-bar'));
  final history = find.byType(HistoryPanel);
  final photos = find.descendant(of: history, matching: find.byType(Image));

  setUp(() {
    temp = Directory.systemTemp.createTempSync('esora_mobile_');
    debugTouchOnly = true;
  });

  tearDown(() {
    debugTouchOnly = null;
    temp.deleteSync(recursive: true);
  });

  // 图片解码和图库索引会在真实时钟上执行。
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 14; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 50));
    }
    await t.pumpAndSettle();
  }

  Future<void> start(WidgetTester t, {Size size = const Size(360, 740), double scale = 1}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: SafeArea(child: child!),
        ),
        home: AppShell(
          settings: AppSettings(),
          settingsStore: MemorySettingsStore(),
          imageStore: ImageStore(Directory('${temp.path}/images')),
        ),
      ),
    );
    await t.pumpAndSettle();
    c = t.widget<GeneratePage>(find.byType(GeneratePage)).controller!;
    expect(find.byType(MobileGenerateLayout), findsOneWidget);
  }

  Future<void> finish(WidgetTester t) async {
    await unmountImageUi(t);
    expect(t.takeException(), isNull);
  }

  Future<void> tap(WidgetTester t, Finder finder) async {
    await t.tap(finder);
    await t.pumpAndSettle();
  }

  Future<void> back(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
  }

  Future<void> fillHistory(WidgetTester t) async {
    final bytes = await t.runAsync(() => solidPng(96, 64));
    c.history.addAll([
      for (var i = 1; i <= 3; i++)
        HistoryEntry(
          params: GenerationParams(prompt: 'photo $i'),
          width: 96,
          height: 64,
          seed: 100 + i,
          batchSize: 1,
          bytes: bytes,
        ),
    ]);
    c.select(c.history.last);
    await t.pumpAndSettle();
  }

  testWidgets('手机状态栏和各页顶栏同色，底部手势区保留原色', (t) async {
    const padding = FakeViewPadding(top: 28, bottom: 16);
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(360, 740)
      ..viewPadding = padding
      ..padding = padding;
    addTearDown(t.view.reset);
    final folder = Directory('${temp.path}/images')..createSync();
    final bytes = await t.runAsync(() => solidPng(64, 96));
    File('${folder.path}/example.png').writeAsBytesSync(bytes!);
    final screen = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: screen,
        child: EsoraApp(
          settings: AppSettings(language: AppLanguage.simplified, welcomeCompleted: true),
          settingsStore: MemorySettingsStore(),
          imageStore: ImageStore(folder),
        ),
      ),
    );
    await settle(t);
    final content = t.getRect(find.byType(AppShell));
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(screen));
    Future<void> checkColors() async {
      expect(SystemChrome.latestStyle?.statusBarColor, Colors.transparent);
      expect(SystemChrome.latestStyle?.statusBarIconBrightness, Brightness.light);
      expect(SystemChrome.latestStyle?.systemStatusBarContrastEnforced, isFalse);
      final pixels = await t.runAsync(() async {
        final image = await boundary.toImage();
        final data = (await image.toByteData())!;
        final width = image.width;
        image.dispose();
        // 在左边空白处取色，避开菜单按钮。Windows 测试宿主还有一层标题栏。
        Color pixel(int y) {
          final offset = (y * width + 2) * 4;
          return Color(0xff000000 | (data.getUint32(offset) >> 8));
        }

        final top = content.top.round();
        return [pixel(top - 14), pixel(top - 1), pixel(top + 2), pixel(content.bottom.round() + 2)];
      });
      expect(pixels, [Palette.panel, Palette.panel, Palette.panel, Palette.inset]);
    }

    await checkColors();
    for (final entry in [find.byTooltip('导演工具'), find.text('新建画布')]) {
      await t.tap(entry);
      await settle(t);
      await checkColors();
      await back(t);
    }
    for (final page in ['应用设置', '图库']) {
      await tap(t, find.byTooltip('菜单'));
      await t.tap(find.descendant(of: find.byType(Drawer), matching: find.text(page)));
      await settle(t);
      await checkColors();
    }
    await t.tap(find.byType(ThumbImage).first);
    await settle(t);
    expect(find.byTooltip('显示参数'), findsOneWidget);
    await checkColors();
    await finish(t);
  });

  testWidgets('左上角导航统一，关闭抽屉、切换主页面都保留当前图', (t) async {
    await start(t);
    await fillHistory(t);
    final selected = c.selected;
    final menu = find.byTooltip('菜单').hitTestable();
    final drawer = find.byType(Drawer);
    Future<void> go(String label) async {
      expect(t.getCenter(menu).dx, closeTo(28, 1));
      await tap(t, menu);
      expect(t.getTopLeft(drawer).dx, closeTo(0, 1));
      await t.tap(find.descendant(of: drawer, matching: find.text(label)));
      await settle(t);
    }

    expect(find.byType(NavBackButton), findsNothing);
    expect(find.byTooltip('取消选中图片'), findsNothing);
    expect(find.byTooltip('图片显示设置'), findsOneWidget);
    await tap(t, menu);
    expect(find.descendant(of: drawer, matching: find.text('Esora')), findsOneWidget);
    await tap(t, find.byTooltip('关闭菜单'));
    expect(drawer, findsNothing);
    await go('图库');
    await tap(t, menu);
    await back(t);
    expect(drawer, findsNothing);
    expect(find.byType(GalleryPage), findsOneWidget);
    await go('应用设置');
    await go('生成');
    expect(c.selected, same(selected));
    expect(find.byType(TouchPreview), findsOneWidget);
    expect(find.text('参数'), findsOneWidget);
    await tap(t, bar);
    await tap(t, menu);
    await back(t);
    expect(drawer, findsNothing);
    expect(find.text('参考图'), findsOneWidget);
    await back(t);
    expect(find.text('参考图'), findsNothing);
    await finish(t);
  });

  testWidgets('顶栏导演工具只有一个，空白页可进入，反复打开和切图复用正确的输入', (t) async {
    await start(t, size: const Size(320, 640));
    final director = find.byTooltip('导演工具');
    Future<void> open() async {
      expect(director, findsOneWidget);
      await t.tap(director);
      await settle(t);
      expect(find.byType(DirectorPage), findsOneWidget);
    }

    await open();
    expect(c.directorInputs, isEmpty);
    await back(t);
    await fillHistory(t);
    for (final i in [2, 2, 0, 2]) {
      final entry = c.history[i];
      c.select(entry);
      await t.pumpAndSettle();
      await open();
      expect(c.directorInput!.source, same(entry));
      await tap(t, find.byTooltip('回到生成图片'));
      expect(c.selected, same(entry));
    }
    expect(c.directorInputs, hasLength(2));
    await t.tap(find.byTooltip('用作基础图'));
    await settle(t);
    expect(c.baseImage, isNotNull);
    await open();
    expect(c.directorInput!.bytes, same(c.baseImage!.bytes));
    await back(t);
    await finish(t);
  });

  testWidgets('手机重置要确认且能撤销，输入、基础图与当前结果互相独立', (t) async {
    await start(t, size: const Size(800, 360), scale: 1.3);
    await fillHistory(t);
    final selected = c.selected;
    c.update(
      (p) => p
        ..prompt = 'mountain'
        ..negativePrompt = 'fog'
        ..steps = 17,
    );
    await t.runAsync(() => c.useAsBaseImage(c.history.first));
    final base = c.baseImage!;
    await t.pumpAndSettle();
    final reset = find.byTooltip('重置输入');
    await tap(t, reset);
    expect(find.text('重置输入？'), findsOneWidget);
    await tap(t, find.text('取消'));
    expect(c.params.prompt, 'mountain');
    expect(c.baseImage, same(base));
    await tap(t, reset);
    await tap(t, find.text('重置'));
    expect(c.params.prompt, isEmpty);
    expect(c.params.negativePrompt, isEmpty);
    expect(c.baseImage, isNull);
    expect(c.params.steps, 17);
    expect(c.selected, same(selected));
    expect(c.history, hasLength(3));
    await tap(t, find.text('撤销'));
    expect(c.baseImage, same(base));
    expect(c.params.prompt, 'mountain');
    expect(c.params.negativePrompt, 'fog');
    expect(c.selected, same(selected));
    await finish(t);
  });

  testWidgets('有生成结果时从参考图进入画布或图库，取消保留原图，选用后显示新基础图', (t) async {
    final folder = Directory('${temp.path}/images')..createSync();
    final source = await t.runAsync(() => solidPng(64, 96));
    File('${folder.path}/example.png').writeAsBytesSync(source!);
    await start(t);
    await fillHistory(t);
    final selected = c.selected;
    await tap(t, bar);
    await tap(t, find.text('参考图'));
    expect(find.text('导入图片').hitTestable(), findsOneWidget);
    await t.tap(find.text('新建画布'));
    await settle(t);
    expect(find.byType(CanvasEditor), findsOneWidget);
    await back(t);
    expect(c.selected, same(selected));
    await t.tap(find.text('从图库选择'));
    await settle(t);
    expect(find.byTooltip('返回参考图'), findsOneWidget);
    await back(t);
    expect(c.selected, same(selected));
    await t.tap(find.text('从图库选择'));
    await settle(t);
    await t.tap(find.byType(ThumbImage).first);
    await settle(t);
    expect(find.text('这张图要怎么用？'), findsOneWidget);
    await t.tap(find.text('图生图').hitTestable());
    await settle(t);
    expect(c.baseImage!.width, 64);
    expect(c.selected, isNull);
    expect(c.history, contains(selected));
    expect(find.text('基础图设置').hitTestable(), findsOneWidget);

    // 普通图库仍然能看大图，也能从详情页选用基础图。
    c.select(selected!);
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('菜单'));
    await t.tap(find.descendant(of: find.byType(Drawer), matching: find.text('图库')));
    await settle(t);
    expect(find.byTooltip('返回参考图'), findsNothing);
    await t.tap(find.byType(ThumbImage).first);
    await settle(t);
    await tap(t, find.byTooltip('显示参数'));
    await t.ensureVisible(find.text('用作基础图'));
    await t.tap(find.text('用作基础图'));
    await settle(t);
    expect(c.baseImage!.width, 64);
    expect(c.selected, isNull);
    expect(c.history, contains(selected));
    expect(find.text('基础图设置').hitTestable(), findsOneWidget);
    await finish(t);
  });

  for (final (size, keyboard) in [(const Size(320, 568), 290.0), (const Size(800, 360), 185.0)]) {
    testWidgets('提示词输入时片段建议在键盘上方，收起键盘保留内容 $size', (t) async {
      await start(t, size: size);
      c.settings.chunks.add(PromptChunk(label: '花朵', expansion: 'flower'));
      await tap(t, bar);
      final field = find.byType(EditableText).first;
      await t.showKeyboard(field);
      t.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await t.pumpAndSettle();
      await t.enterText(field, 'summer, @');
      await t.pumpAndSettle();
      final choice = find.text('花朵');
      expect(choice.hitTestable(), findsOneWidget);
      expect(t.getBottomLeft(choice).dy, lessThanOrEqualTo(size.height - keyboard));
      await tap(t, choice);
      expect(c.params.prompt, 'summer, !macro:花朵!');
      t.view.viewInsets = const FakeViewPadding();
      await t.pumpAndSettle();
      await tap(t, find.text('片段'));
      await tap(t, find.byTooltip('参数'));
      await tap(t, find.byTooltip('关闭生成参数'));
      expect(find.text('新建片段'), findsOneWidget);
      await tap(t, find.byTooltip('历史'));
      expect(find.byTooltip('清空历史（文件保留）'), findsNothing);
      await back(t);
      expect(find.text('新建片段'), findsOneWidget);
      await finish(t);
    });
  }

  for (final (width, scale) in [(360.0, 1.0), (412.0, 1.3)]) {
    testWidgets('生成批次分两行时标签和输入框分别对齐，屏宽 $width，字号倍率 $scale', (t) async {
      await start(t, size: Size(width, 800), scale: scale);
      await tap(t, find.byTooltip('参数'));
      await tap(t, find.byTooltip('换成生成批次'));

      final count = t.getRect(find.byKey(const ValueKey('batch-count')));
      final cooldown = t.getRect(find.byKey(const ValueKey('batch-cooldown')));
      expect(count.bottom, lessThan(cooldown.top));
      expect(t.getCenter(find.text('批次')).dx, closeTo(t.getCenter(find.text('冷却')).dx, 0.1));
      expect(count.left, closeTo(cooldown.left, 0.1));
      expect(count.right, closeTo(cooldown.right, 0.1));
      expect(t.getCenter(find.byTooltip('多一批')).dx, closeTo(t.getCenter(find.text('秒')).dx, 0.1));
      await finish(t);
    });
  }

  testWidgets('大字模式和五位余额下生成批次与费用左右分开', (t) async {
    await start(t, size: const Size(320, 640), scale: 1.4);
    c.settings
      ..baseUrl = 'example.invalid'
      ..apiKey = 'mock'
      ..batchCount = 10;
    c.account = const AccountInfo(anlas: 12345, tier: 3, active: true, v5Allowance: true);
    c.settingsChanged();
    await t.pumpAndSettle();
    final label = find.text('生成 1 张 × 10 批');
    final price = find.descendant(
      of: find.byType(GenerateButton),
      matching: find.byType(AnlasAmount),
    );
    expect(t.getTopRight(label).dx, lessThanOrEqualTo(t.getTopLeft(price).dx));
    expect(find.byTooltip('菜单').hitTestable(), findsOneWidget);
    expect(find.byTooltip('参数').hitTestable(), findsOneWidget);
    final reset = find.byTooltip('重置输入').hitTestable();
    final director = find.byTooltip('导演工具').hitTestable();
    final balance = find.byType(AnlasPill);
    expect(t.getRect(find.byTooltip('菜单')).right, lessThanOrEqualTo(t.getRect(balance).left));
    expect(t.getRect(balance).right, lessThanOrEqualTo(t.getRect(reset).left));
    expect(t.getRect(reset).right, lessThanOrEqualTo(t.getRect(director).left));
    expect(t.getSize(director).width, greaterThanOrEqualTo(44));
    expect(t.getSize(reset).width, greaterThanOrEqualTo(44));
    expect(find.byTooltip('历史').hitTestable(), findsOneWidget);
    await finish(t);
  });

  testWidgets('窄屏定位收起提示词，网格开关和角色画布可点击', (t) async {
    await start(t, size: const Size(320, 640), scale: 1.3);
    c.update((p) => p.characters.add(CharacterPrompt(gender: CharacterGender.female)));
    await tap(t, bar);
    final button = find.byTooltip('在图上摆放角色位置');
    final prompts = find.byKey(const PageStorageKey('mobile-prompts'));
    for (var i = 0; i < 6 && button.evaluate().isEmpty; i++) {
      await t.dragFrom(t.getBottomLeft(prompts) + const Offset(4, -16), const Offset(0, -132));
      await t.pumpAndSettle();
    }
    await t.ensureVisible(button);
    await t.pumpAndSettle();
    await tap(t, button.hitTestable());
    final canvas = find.byKey(const ValueKey('position-canvas'));
    expect(canvas.hitTestable(), findsOneWidget);
    expect(find.byTooltip('收起面板'), findsNothing);
    await tap(t, find.byTooltip('参考线'));
    await tap(t, find.text('网格'));
    expect(find.byTooltip('列数').hitTestable(), findsOneWidget);
    await back(t);
    await t.tapAt(t.getTopLeft(canvas) + const Offset(20, 30));
    await t.pumpAndSettle();
    expect(c.params.characters.single.x, lessThan(0.4));
    await tap(t, find.text('完成'));
    expect(bar.hitTestable(), findsOneWidget);
    await finish(t);
  });

  testWidgets('安卓启动与热分享依次消费，任务期间只启停一次服务并暂存分享', (t) async {
    const channel = MethodChannel('esora/android');
    final messenger = t.binding.defaultBinaryMessenger;
    final service = <bool>[];
    final bytes = (await t.runAsync(() => solidPng(18, 32)))!;
    final copies = <File>[];
    var queued = true;
    AndroidBridge.debugSessionCache = temp;
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      AndroidBridge.debugSessionCache = null;
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'generationService') {
        service.add(call.arguments != null);
        return true;
      }
      if (call.method == 'takeSharedPhotos' && queued) {
        queued = false;
        final copy = File('${call.arguments}/shared.png')..writeAsBytesSync(bytes);
        copies.add(copy);
        return [copy.path];
      }
      return null;
    });
    await start(t);
    await settle(t);
    expect(find.byType(Dialog), findsOneWidget);
    expect(copies.single.existsSync(), isTrue);
    await back(t);
    await settle(t);
    expect(copies.single.existsSync(), isFalse);
    c.task = GenerationTask.generate;
    c.settingsChanged();
    c.settingsChanged();
    await t.pump();
    queued = true;
    await messenger.handlePlatformMessage(
      'esora/android',
      channel.codec.encodeMethodCall(const MethodCall('imagesShared')),
      (_) {},
    );
    await t.pump();
    expect(service, [true]);
    expect(copies, hasLength(1));
    c.task = null;
    c.settingsChanged();
    await settle(t);
    expect(service, [true, false]);
    expect(copies, hasLength(2));
    expect(find.byType(Dialog), findsOneWidget);
    await back(t);
    await settle(t);
    expect(copies.last.existsSync(), isFalse);
    await finish(t);
  });

  testWidgets('全屏切图可以保持变换，解锁后到下一张才复位', (t) async {
    await start(t);
    await fillHistory(t);
    c.select(c.history.first);
    await t.pumpAndSettle();
    await tap(t, find.byType(TouchPreview));
    final zoom = find.descendant(
      of: find.byType(ImageZoom),
      matching: find.byType(InteractiveViewer),
    );
    final before = t.state(zoom);
    await tap(t, find.byTooltip('切图时保持缩放和位置'));
    expect(c.settings.lockGalleryZoom, isTrue);
    await tap(t, find.byTooltip('下一张'));
    expect(c.selected, same(c.history[1]));
    expect(t.state(zoom), same(before));
    await tap(t, find.byTooltip('切图时重置缩放和位置'));
    expect(t.state(zoom), same(before));
    await tap(t, find.byTooltip('上一张'));
    expect(t.state(zoom), isNot(same(before)));
    await back(t);
    await finish(t);
  });

  testWidgets('分享单图先选用途，多图在已有参考时也要选择，取消不改变草稿', (t) async {
    await start(t);
    final bytes = (await t.runAsync(() => solidPng(24, 32)))!;
    final file = File('${temp.path}/shared.png')..writeAsBytesSync(bytes);
    final context = t.element(find.byType(GeneratePage));
    final single = importSharedPhotos(context, c, [file.path]);
    await settle(t);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(Dialog), findsOneWidget);
    await tap(t, find.widgetWithText(OutlinedButton, '精准参考'));
    await settle(t);
    await single;
    expect(c.preciseRefs.single.image, bytes);
    final multiple = importSharedPhotos(context, c, [file.path, file.path]);
    await settle(t);
    expect(find.byType(AlertDialog), findsOneWidget);
    await back(t);
    await multiple;
    expect(c.preciseRefs, hasLength(1));
    expect(c.vibes, isEmpty);
    await finish(t);
  });

  testWidgets('窄屏参数页按两种体力的余额自动显示，也能始终显示', (t) async {
    await start(t, size: const Size(360, 740));
    c.account = const AccountInfo(
      anlas: 0,
      tier: 3,
      active: true,
      usagePercent: 0,
      purchasedPercent: 400,
    );
    await tap(t, find.byTooltip('参数'));
    expect(find.byType(StaminaBar), findsNothing);
    c.settings.alwaysShowOpusUsageBar = true;
    c.settingsChanged();
    await t.pumpAndSettle();
    expect(find.text('Opus 免费生成剩余 0%'), findsOneWidget);
    expect(find.text('额外体力 400%'), findsOneWidget);
    c.settings.alwaysShowOpusUsageBar = false;
    c.account = const AccountInfo(
      anlas: 0,
      tier: 3,
      active: true,
      usagePercent: 4,
      purchasedPercent: 4,
    );
    c.settingsChanged();
    await t.pumpAndSettle();
    expect(find.text('额外体力 4%'), findsOneWidget);
    c.switchModel(ImageModel.v4Full);
    await t.pumpAndSettle();
    expect(find.byType(StaminaBar), findsNothing);
    await finish(t);
  });

  for (final (label, closeLabel) in [('参数', '关闭生成参数'), ('历史', '关闭历史')]) {
    testWidgets('$label从底部滑入，关闭时滑回底部，底栏保持固定', (t) async {
      await start(t);
      final button = find.byTooltip(label);
      final close = find.byTooltip(closeLabel);
      final bottomBar = t.getRect(button);
      final workspaceBottom = t.getBottomLeft(bar).dy;
      double top() => t.getTopLeft(close).dy;

      await t.tap(button);
      await t.pump();
      expect(top(), greaterThanOrEqualTo(workspaceBottom));
      await t.pump(const Duration(milliseconds: 55));
      final entering = top();
      expect(entering, lessThan(workspaceBottom));
      expect(bar, findsOneWidget);
      expect(t.getRect(button), bottomBar);
      // Flutter 在超过 220 ms 的第一帧将动画标记为结束。
      await t.pump(const Duration(milliseconds: 166));
      final opened = top();
      expect(opened, lessThan(entering));
      expect(bar, findsNothing);

      await t.tap(close);
      await t.pump();
      await t.pump(const Duration(milliseconds: 55));
      expect(top(), inExclusiveRange(opened, workspaceBottom));
      expect(bar, findsOneWidget);
      expect(t.getRect(button), bottomBar);
      await t.pump(const Duration(milliseconds: 166));
      expect(close, findsNothing);
      expect(bar.hitTestable(), findsOneWidget);
      await finish(t);
    });
  }

  testWidgets('滑动中反复切换参数和历史，返回后恢复原提示词面板', (t) async {
    await start(t);
    await tap(t, bar);
    await tap(t, find.text('片段'));
    for (final label in ['历史', '参数', '历史']) {
      await t.tap(find.byTooltip(label));
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(history, findsOneWidget);
    }
    await t.pumpAndSettle();
    expect(find.byTooltip('关闭生成参数'), findsNothing);
    expect(find.byTooltip('关闭历史').hitTestable(), findsOneWidget);
    await back(t);
    expect(history, findsNothing);
    expect(find.text('新建片段'), findsOneWidget);
    await finish(t);
  });

  testWidgets('系统关闭动画时历史面板立即展开和收起', (t) async {
    final dispatcher = t.binding.platformDispatcher;
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    await start(t);
    await t.tap(find.byTooltip('历史'));
    await t.pump();
    expect(bar, findsNothing);
    await t.tap(find.byTooltip('关闭历史'));
    await t.pump();
    expect(history, findsNothing);
    await finish(t);
  });

  testWidgets('历史点按回大图，长按按需复用、取消多选和取消删除', (t) async {
    await start(t);
    await fillHistory(t);
    final first = c.history.first;
    await tap(t, find.byTooltip('历史'));
    await tap(t, photos.first);
    expect(c.selected, same(first));
    expect(history, findsNothing);
    await tap(t, find.byType(TouchPreview));
    expect(find.byTooltip('关闭大图'), findsOneWidget);
    await back(t);
    for (final (operation, prompt, seed) in [
      ('只复用种子', 'mine', 101),
      ('复用参数（不含种子）', 'photo 1', 42),
      ('复用参数和种子', 'photo 1', 101),
    ]) {
      c.params
        ..prompt = 'mine'
        ..seed = 42;
      await tap(t, find.byTooltip('历史'));
      await t.longPress(photos.first);
      await t.pumpAndSettle();
      await tap(t, find.text(operation));
      expect(c.params.prompt, prompt);
      expect(c.params.seed, seed);
      expect(history, findsNothing);
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
    }
    await tap(t, find.byTooltip('历史'));
    await t.longPress(photos.first);
    await t.pumpAndSettle();
    await tap(t, find.text('多选'));
    await tap(t, photos.at(1));
    expect(c.historySelection.length, 2);
    await tap(t, find.byTooltip('删掉选中的（文件保留）'));
    await tap(t, find.text('算了'));
    expect(c.history.length, 3);
    await back(t);
    expect(c.historySelection, isEmpty);
    expect(history, findsOneWidget);
    await back(t);
    expect(history, findsNothing);
    await finish(t);
  });

  testWidgets('历史重开保留位置，生成新批次时只在未锁定时回顶', (t) async {
    await start(t);
    await fillHistory(t);
    void addBatch() {
      final item = HistoryEntry(
        params: GenerationParams(),
        width: 96,
        height: 64,
        seed: 123,
        batchSize: 1,
        bytes: c.history.first.bytes,
      );
      c.history.insert(0, item);
      c.historyAdded++;
      c.select(item);
    }

    for (var i = 0; i < 5; i++) {
      addBatch();
    }
    final open = find.byTooltip('历史');
    final list = find.descendant(of: history, matching: find.byType(ListView));
    double position() => t.widget<ListView>(list).controller!.offset;
    Future<void> scroll() async {
      await t.drag(list, const Offset(0, -235));
      await t.pumpAndSettle();
      expect(position(), greaterThan(100));
    }

    await tap(t, open);
    await scroll();
    final before = position();
    await back(t);
    await tap(t, open);
    expect(position(), closeTo(before, 1));
    await back(t);
    addBatch();
    await tap(t, open);
    expect(position(), 0);
    await tap(t, find.byTooltip('锁定滚动位置'));
    await scroll();
    final locked = position();
    await back(t);
    addBatch();
    await tap(t, open);
    expect(position(), closeTo(locked, 1));
    await finish(t);
  });

  testWidgets('矮横屏保留大图高度，历史整图横滑，选图后关闭面板', (t) async {
    await start(t, size: const Size(800, 360));
    await fillHistory(t);
    expect(t.getSize(find.byType(TouchPreview)).height, greaterThan(175));
    await tap(t, find.byTooltip('历史'));
    expect(t.getTopRight(photos.first).dx, lessThanOrEqualTo(t.getTopLeft(photos.at(1)).dx));
    expect(t.getBottomLeft(photos.first).dy, lessThan(t.getTopLeft(find.byTooltip('历史')).dy));
    await tap(t, photos.at(1));
    expect(c.selected, same(c.history[1]));
    expect(history, findsNothing);
    await finish(t);
  });

  testWidgets('导演工具横屏键盘切换仍能输入，从历史看结果再切回原图', (t) async {
    await start(t, size: const Size(800, 360));
    await fillHistory(t);
    final input = await t.runAsync(() => solidPng(64, 96));
    await t.runAsync(() => c.addDirectorInput(input!, name: 'input.png'));
    c.setDirectorTool(DirectorTool.emotion);
    openDirectorPage(t.element(find.byType(GeneratePage)), c);
    await t.pumpAndSettle();
    expect(find.text('64 × 96'), findsOneWidget);
    final field = find.descendant(
      of: find.byType(DirectorPage),
      matching: find.byType(EditableText),
    );
    await t.ensureVisible(field);
    await t.showKeyboard(field);
    t.view.viewInsets = const FakeViewPadding(bottom: 185);
    await t.pumpAndSettle();
    expect(t.widget<EditableText>(field).focusNode.hasFocus, isTrue);
    await t.enterText(field, 'smile');
    await t.pumpAndSettle();
    t.view.viewInsets = const FakeViewPadding();
    await t.pumpAndSettle();
    expect(c.directorParams.emotionPrompt, 'smile');
    await tap(t, find.byTooltip('历史'));
    await tap(t, photos.first);
    expect(history, findsNothing);
    expect(find.text('96 × 64'), findsOneWidget);
    await tap(t, find.text('原图'));
    expect(find.text('64 × 96'), findsOneWidget);
    await tap(t, find.text('表情设置'));
    expect(field, findsNothing);
    await tap(t, find.text('表情设置'));
    expect(t.widget<EditableText>(field).controller.text, 'smile');
    await tap(t, find.text('表情设置'));
    c.history.insert(
      0,
      HistoryEntry(
        params: GenerationParams(),
        width: 96,
        height: 64,
        seed: 123,
        batchSize: 1,
        bytes: c.history.first.bytes,
        toolParams: {'tool': DirectorTool.emotion.id, 'prompt': 'laugh', 'defry': 3},
      ),
    );
    await tap(t, find.byTooltip('历史'));
    await t.longPress(photos.first);
    await t.pumpAndSettle();
    await tap(t, find.text('复用导演工具设置'));
    expect(history, findsNothing);
    expect(t.widget<EditableText>(field).controller.text, 'laugh');
    expect(c.directorParams.emotionDefry, 3);
    await finish(t);
  });

  testWidgets('历史图进入局部重绘，取消保留原图，保存后显示可继续编辑的蒙版', (t) async {
    await start(t);
    await fillHistory(t);
    final entry = c.selected;
    await t.tap(find.byTooltip('局部重绘'));
    await settle(t);
    await back(t);
    expect(c.selected, same(entry));
    await t.tap(find.byTooltip('局部重绘'));
    await settle(t);
    await t.tap(find.byKey(const ValueKey('canvas-workspace')));
    await t.pumpAndSettle();
    await t.tap(find.text('保存并关闭'));
    await settle(t);
    expect(c.baseImage!.hasMask, isTrue);
    expect(find.text('编辑蒙版').hitTestable(), findsOneWidget);
    expect(c.history, contains(entry));
    await finish(t);
  });

  testWidgets('手机画布可撤销，返回保护修改，画笔、蒙版和图层能同时保存', (t) async {
    await start(t, size: const Size(320, 640));
    final source = await t.runAsync(() => solidPng(128, 160));
    await t.runAsync(() => c.setBaseImage(source!));
    await t.pumpAndSettle();
    await t.tap(find.text('局部重绘'));
    await settle(t);
    final work = find.byKey(const ValueKey('canvas-workspace'));
    final undo = find.ancestor(of: find.byIcon(Icons.undo), matching: find.byType(SquareButton));
    expect(t.widget<SquareButton>(undo).onPressed, isNull);
    final center = t.getCenter(work);
    Future<void> pinch() async {
      final a = await t.startGesture(center - const Offset(15, 0));
      final b = await t.startGesture(center + const Offset(15, 0));
      await a.moveBy(const Offset(-15, 0));
      await b.moveBy(const Offset(15, 0));
      await a.up();
      await b.up();
      await t.pump();
    }

    await pinch();
    expect(t.widget<SquareButton>(undo).onPressed, isNull, reason: '双指缩放不能留下第一笔');
    await tap(t, find.byTooltip('适应窗口'));
    await t.dragFrom(center, const Offset(15, 24));
    await t.pumpAndSettle();
    expect(t.widget<SquareButton>(undo).onPressed, isNotNull);
    await tap(t, undo);
    await pinch();
    final redo = find.ancestor(of: find.byIcon(Icons.redo), matching: find.byType(SquareButton));
    expect(t.widget<SquareButton>(redo).onPressed, isNotNull, reason: '缩放后仍能重做');
    await tap(t, find.byTooltip('填充'));
    await pinch();
    expect(t.widget<SquareButton>(undo).onPressed, isNull, reason: '缩放时不能填充蒙版');
    await tap(t, redo);
    await back(t);
    expect(find.text('放弃未保存的修改？'), findsOneWidget);
    await tap(t, find.text('继续编辑'));
    await tap(t, find.byTooltip('图层（含蒙版层）'));
    await tap(t, find.byTooltip('添加图层'));
    expect(find.byTooltip('颜色'), findsOneWidget);
    await tap(t, find.byTooltip('收起工具设置'));
    expect(find.byTooltip('颜色'), findsNothing);
    await t.dragFrom(t.getCenter(work), const Offset(25, 20));
    await t.pumpAndSettle();
    await tap(t, find.text('蒙版'));
    await t.tap(find.text('保存'));
    await settle(t);
    expect(find.byType(CanvasEditor), findsNothing);
    expect(c.baseImage!.hasMask, isTrue);
    expect(c.baseImage!.bytes, isNot(same(source)));
    expect(find.text('编辑蒙版').hitTestable(), findsOneWidget);
    await finish(t);
  });

  testWidgets('安卓连接页只提供手动代理开关，地址独占一行，关闭后再开启保留地址', (t) async {
    debugSupportsSystemProxy = false;
    addTearDown(() => debugSupportsSystemProxy = null);
    await start(t, size: const Size(320, 640));
    await tap(t, find.text('连接绘图服务'));
    final toggle = find.text('手动设置代理');
    final fields = find.byType(TextField);
    expect(find.text('跟随系统'), findsNothing);
    expect(find.textContaining('Wi-Fi 代理'), findsOneWidget);
    expect(c.settings.proxyMode, ProxyMode.none);
    expect(fields, findsNWidgets(2));

    await tap(t, toggle);
    expect(c.settings.proxyMode, ProxyMode.manual);
    expect(fields, findsNWidgets(3));
    expect(t.getSize(fields.last).width, t.getSize(fields.first).width);
    await t.enterText(fields.last, 'socks5://127.0.0.1:7891');
    await t.pumpAndSettle();
    expect(find.textContaining('不支持 SOCKS 代理'), findsOneWidget);
    await t.enterText(fields.last, ' 127.0.0.1:7890 ');
    await t.pumpAndSettle();
    expect(find.textContaining('不支持 SOCKS 代理'), findsNothing);
    expect(c.settings.proxyAddress, '127.0.0.1:7890');

    await tap(t, toggle);
    expect(c.settings.proxyMode, ProxyMode.none);
    expect(fields, findsNWidgets(2));
    await tap(t, toggle);
    expect(c.settings.proxyMode, ProxyMode.manual);
    expect(t.widget<TextField>(fields.last).controller!.text.trim(), '127.0.0.1:7890');
    await finish(t);
  });

  testWidgets('连接入口直达服务地址，抽屉切图库可筛选并长按多选', (t) async {
    final folder = Directory('${temp.path}/images')..createSync();
    final bytes = await t.runAsync(() => solidPng(64, 96));
    for (int i = 0; i < 3; i++) {
      File('${folder.path}/test$i.png').writeAsBytesSync(bytes!);
    }
    await start(t);
    await tap(t, find.text('连接绘图服务'));
    expect(find.text('服务地址'), findsOneWidget);
    await back(t);
    expect(find.text('应用设置'), findsOneWidget);
    await tap(t, find.byTooltip('菜单'));
    await t.tap(find.descendant(of: find.byType(Drawer), matching: find.text('图库')));
    await settle(t);
    final gallery = t.widget<GalleryPage>(find.byType(GalleryPage)).gallery;
    await tap(t, find.byTooltip('筛选图库'));
    expect(find.text('缩略图大小'), findsOneWidget);
    await tap(t, find.text('收藏'));
    expect(gallery.visible, isEmpty);
    await tap(t, find.text('重置'));
    expect(gallery.visible.length, 3);
    await back(t);
    final thumbs = find.byType(ThumbImage);
    await t.longPress(thumbs.first);
    await t.pumpAndSettle();
    await tap(t, thumbs.at(1));
    expect(gallery.selection.length, 2);
    expect(find.text('已选 2 张'), findsOneWidget);
    await back(t);
    expect(gallery.hasExplicitSelection, isFalse);
    expect(find.byType(GalleryPage), findsOneWidget);
    await finish(t);
  });
}

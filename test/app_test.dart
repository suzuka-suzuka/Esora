import 'dart:convert';

import 'package:esora/api/generation.dart';
import 'package:esora/api/nai_client.dart';
import 'package:esora/app/app.dart';
import 'package:esora/app/esora_logo.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/ai_settings.dart';
import 'package:esora/features/generate/canvas_editor.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/generate_page.dart';
import 'package:esora/features/generate/history_panel.dart';
import 'package:esora/features/generate/image_area.dart';
import 'package:esora/features/generate/position_editor.dart';
import 'package:esora/features/generate/prompt_box.dart';
import 'package:esora/features/generate/widgets.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'image_ops_test.dart' show solidPng;
import 'support/test_stores.dart';

void main() {
  Future<AppSettings> pumpPage(WidgetTester tester, Size size, {bool connected = false}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = AppSettings(
      baseUrl: connected ? 'relay.example.com' : '',
      apiKey: connected ? 'k' : '',
    );
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'tier': 3,
          'active': true,
          'trainingStepsLeft': {'fixedTrainingStepsLeft': 500},
          'usage': {'isNegative': false, 'percent': 73, 'purchasedPercent': 300},
        }),
        200,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: GeneratePage(
          settings: settings,
          settingsStore: MemorySettingsStore(),
          imageStore: UnusedImageStore(),
          clientFactory: (s) => NaiClient(baseUrl: s.baseUrl, apiKey: s.apiKey, httpClient: client),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return settings;
  }

  Future<void> finish(WidgetTester tester, GenerateController c) async {
    await tester.pumpWidget(const SizedBox());
    await c.flush();
    c.dispose();
  }

  testWidgets('宽窗口：左栏、大图、历史三栏', (tester) async {
    await pumpPage(tester, const Size(1400, 900));
    expect(find.text('提示词'), findsOneWidget);
    expect(find.text('负面提示词'), findsOneWidget);
    expect(find.text('角色提示词'), findsOneWidget);
    expect(find.text('参考图'), findsOneWidget);
    expect(find.text('采样器'), findsOneWidget);
    expect(find.text('历史'), findsOneWidget);
    expect(find.text('生成 1 张图'), findsOneWidget);
    expect(find.text('未连接'), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：点右边箭头展开面板，恢复默认要先确认', (tester) async {
    final settings = await pumpPage(tester, const Size(1400, 900));
    expect(find.text('AI 设置'), findsNothing);
    await tester.tap(find.byTooltip('展开'));
    await tester.pumpAndSettle();
    expect(find.text('AI 设置'), findsOneWidget);
    expect(find.text('提示词引导'), findsOneWidget);
    expect(find.text('高级设置'), findsOneWidget);
    settings.params.steps = 40;
    await tester.tap(find.byTooltip('恢复默认'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(settings.params.steps, 40);
    await tester.tap(find.byTooltip('恢复默认'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复'));
    await tester.pumpAndSettle();
    expect(settings.params.steps, 23);
    await tester.tap(find.byTooltip('收起'));
    await tester.pumpAndSettle();
    expect(find.text('AI 设置'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置折着也能改：步数、引导、种子点了直接输，采样器点了选，骰子改回随机', (tester) async {
    final settings = await pumpPage(tester, const Size(1400, 900));
    final card = find.ancestor(of: find.text('采样器'), matching: find.byType(Material)).first;
    Finder inCard(String text) => find.descendant(of: card, matching: find.text(text));
    Future<void> type(String shown, String text) async {
      await tester.tap(inCard(shown));
      await tester.pump();
      final field = find.descendant(of: card, matching: find.byType(TextField));
      expect(field, findsOneWidget);
      // 点开时全选，直接打字就替换。
      final editing = tester.widget<TextField>(field).controller!.value;
      expect(
        editing.selection,
        TextSelection(baseOffset: 0, extentOffset: shown == '随机' ? 0 : shown.length),
      );
      await tester.enterText(field, text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.descendant(of: card, matching: find.byType(TextField)), findsNothing);
    }

    expect(find.descendant(of: card, matching: find.byType(TextField)), findsNothing);
    await type('23', '30');
    expect(settings.params.steps, 30);
    await type('7.0', '6.25');
    expect(settings.params.scale, 6.3);
    expect(inCard('6.3'), findsOneWidget);
    await type('随机', '12345');
    expect(settings.params.seed, 12345);
    // 超出范围的按范围截，显示整理过的值。
    await type('30', '80');
    expect(settings.params.steps, 50);
    expect(inCard('50'), findsOneWidget);
    // 点数字不会展开面板。
    expect(find.text('AI 设置'), findsNothing);

    // 骰子：改回每次随机。
    await tester.tap(find.byTooltip('每次随机'));
    await tester.pumpAndSettle();
    expect(settings.params.seed, isNull);
    expect(find.byTooltip('每次随机'), findsNothing);
    expect(inCard('随机'), findsOneWidget);

    // 采样器：点数值弹出选择，菜单从这一行上方往上展开，底边贴着卡片。
    await tester.tap(inCard('Euler Ancestral'));
    await tester.pumpAndSettle();
    final menu = tester.getRect(
      find.ancestor(of: find.text('DPM++ 2M SDE').last, matching: find.byType(Material)).first,
    );
    final cardRect = tester.getRect(card);
    expect(menu.bottom, lessThanOrEqualTo(cardRect.top));
    expect(menu.bottom, greaterThan(cardRect.top - 6));
    expect(menu.left, closeTo(tester.getRect(inCard('采样器')).left - 4, 1));
    await tester.tap(find.text('DPM++ 2M SDE').last);
    await tester.pumpAndSettle();
    expect(settings.params.sampler, Sampler.dpmpp2mSde);
    expect(find.text('AI 设置'), findsNothing);
    // 点标签和空白处不展开，只有点右边的箭头才展开。
    await tester.tap(find.text('采样器'));
    await tester.tapAt(tester.getRect(card).topLeft + const Offset(60, 3));
    await tester.pumpAndSettle();
    expect(find.text('AI 设置'), findsNothing);
    await tester.tap(find.byTooltip('展开'));
    await tester.pumpAndSettle();
    expect(find.text('AI 设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('历史栏可以收起和展开', (tester) async {
    await pumpPage(tester, const Size(1400, 900));
    await tester.tap(find.text('历史'));
    await tester.pumpAndSettle();
    expect(find.text('历史'), findsNothing);
    await tester.tap(find.byTooltip('展开历史'));
    await tester.pumpAndSettle();
    expect(find.text('历史'), findsOneWidget);
  });

  testWidgets('中等宽度：和官网布局 A 一样历史还在右边，图片区变窄', (tester) async {
    await pumpPage(tester, const Size(900, 800));
    expect(find.text('历史'), findsOneWidget);
    expect(find.byType(HistoryPanel), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空白输出区在宽屏、窄屏和手机上都只有星星', (tester) async {
    await pumpPage(tester, const Size(1400, 900));
    final output = find.byType(ImageArea);
    for (final size in const [Size(1400, 900), Size(1000, 800), Size(400, 800), Size(800, 360)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      final icons = find.descendant(of: output, matching: find.byType(Icon));
      expect(tester.widget<Icon>(icons).icon, Icons.auto_awesome, reason: '$size');
      expect(find.descendant(of: output, matching: find.byType(Text)), findsNothing);
    }
  });

  testWidgets('手机宽度：底部参数/生成/历史，可拉起提示词/参考图/片段面板，参数整页展开', (tester) async {
    await pumpPage(tester, const Size(400, 800));
    expect(find.text('生成 1 张图'), findsOneWidget);
    expect(find.text('点击输入提示词…'), findsOneWidget);
    expect(find.text('参数'), findsOneWidget);
    expect(find.byTooltip('重置输入'), findsOneWidget);
    expect(find.byTooltip('导演工具'), findsOneWidget);
    expect(find.byTooltip('取消选中图片'), findsNothing);
    expect(find.text('历史'), findsOneWidget);
    expect(find.text('提示词'), findsNothing);

    // 拉起底部面板，切换提示词 / 参考图 / 片段标签页。
    await tester.tap(find.byKey(const ValueKey('mobile-prompt-bar')));
    await tester.pumpAndSettle();
    expect(find.text('提示词'), findsWidgets);
    expect(find.text('参考图'), findsOneWidget);
    expect(find.text('片段'), findsOneWidget);

    await tester.tap(find.text('参考图'));
    await tester.pumpAndSettle();
    expect(find.text('图生图'), findsOneWidget);
    expect(find.byTooltip('上传图片'), findsOneWidget);

    await tester.tap(find.text('片段'));
    await tester.pumpAndSettle();
    expect(find.text('新建片段'), findsOneWidget);

    // 点底部「参数」打开整页参数，再关掉。
    await tester.tap(find.text('参数'));
    await tester.pumpAndSettle();
    expect(find.text('生成参数'), findsOneWidget);
    expect(find.text('图片设置'), findsOneWidget);
    expect(find.text('AI 设置'), findsOneWidget);
    expect(find.text('采样器'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭生成参数'));
    await tester.pumpAndSettle();
    expect(find.text('AI 设置'), findsNothing);

    // 点底部「历史」打开历史整页，再关掉。
    await tester.tap(find.text('历史'));
    await tester.pumpAndSettle();
    expect(find.byType(HistoryPanel), findsOneWidget);
    await tester.tap(find.text('历史').last);
    await tester.pumpAndSettle();
    expect(find.byType(HistoryPanel), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('连上后显示余额和预计消耗', (tester) async {
    await pumpPage(tester, const Size(1400, 900), connected: true);
    expect(find.text('500'), findsOneWidget);
    // 单张免费时提示额度来源，不显示图片序号。
    expect(find.text('0'), findsOneWidget);
    expect(find.byTooltip('使用 Opus 免费额度'), findsOneWidget);
    expect(find.byType(StaminaBar), findsNothing);
    final c = tester.widget<GenerateButton>(find.byType(GenerateButton)).controller;
    c.settings.alwaysShowOpusUsageBar = true;
    c.settingsChanged();
    await tester.pumpAndSettle();
    expect(find.text('Opus 免费额度 73%'), findsOneWidget);
    expect(find.text('额外额度 300%'), findsOneWidget);

    c.update((p) => p.nSamples = 2);
    await tester.pumpAndSettle();
    expect(c.cost!.anlas, greaterThan(0));
    expect(find.byTooltip('预计消耗点数'), findsOneWidget);
    expect(find.byTooltip('使用 Opus 免费额度'), findsNothing);

    c.settings.batchCount = 3;
    c.update((p) => p.nSamples = 1);
    await tester.pumpAndSettle();
    expect(find.byTooltip('每批预计消耗点数，共 3 批'), findsOneWidget);

    c.switchModel(ImageModel.v45Full);
    await tester.pumpAndSettle();
    expect(find.byType(StaminaBar), findsNothing);
    c.switchModel(ImageModel.v5Full);
    await tester.pumpAndSettle();
    expect(find.byType(StaminaBar), findsOneWidget);
  });

  testWidgets('预设悬浮提示按标签折行，宽屏限宽，窄屏不超出窗口', (tester) async {
    final c = GenerateController(
      settings: AppSettings(
        params: GenerationParams(model: ImageModel.v5Full, effort: Effort.high),
      ),
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    final tags = ucPresetText(c.params.model, UcPreset.heavy);
    for (final width in [1920.0, 320.0]) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: Center(
              child: SizedBox(width: 400, child: PromptBox(controller: c)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await mouse.moveTo(tester.getCenter(find.byType(ChipDropdown<UcPreset>)));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      final tip = find.textContaining('lowres,', findRichText: true);
      final text = tester.widget<RichText>(tip).text.toPlainText();
      expect(text.replaceAll('\u00a0', ' '), tags);
      expect(text, contains('too\u00a0many\u00a0watermarks'));
      final rect = tester.getRect(tip);
      expect(rect.width, lessThanOrEqualTo(360));
      expect(rect.height, greaterThan(36));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(width));
      await mouse.moveTo(Offset.zero);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
    }
    await mouse.removePointer();
    await finish(tester, c);
  });

  testWidgets('没连接就生成：提示并打开设置', (tester) async {
    await pumpPage(tester, const Size(1400, 900));
    await tester.tap(find.text('生成 1 张图'));
    await tester.pumpAndSettle();
    expect(find.text('请先连接绘图服务'), findsOneWidget);
    expect(find.widgetWithText(AppBar, '设置'), findsOneWidget);
  });

  testWidgets('添加角色后出现角色卡片和位置选项', (tester) async {
    await pumpPage(tester, const Size(1400, 900));
    await tester.tap(find.byTooltip('添加角色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('女'));
    await tester.pumpAndSettle();
    expect(find.text('角色 1'), findsOneWidget);
    expect(find.text('基础提示词'), findsOneWidget);
    expect(find.text('AI 选择'), findsOneWidget);
    expect(find.text('girl, '), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('顶栏：Esora 字样换成白色图标，点了取消选中；重置一键清空提示词和角色，提示条上能撤销，过几秒自己消失', (tester) async {
    final settings = await pumpPage(tester, const Size(1400, 900));
    expect(find.text('Esora'), findsNothing);
    expect(
      find.descendant(of: find.byTooltip('取消选中图片'), matching: find.byType(EsoraLogo)),
      findsOneWidget,
    );
    settings.params
      ..prompt = '1girl'
      ..negativePrompt = 'lowres';
    await tester.tap(find.byTooltip('添加角色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('女'));
    await tester.pumpAndSettle();
    expect(find.text('角色 1'), findsOneWidget);

    const reset = '重置：清空提示词、角色、基础图、Vibe 和精准参考';
    const done = '已清空提示词、角色、基础图、Vibe 和精准参考';
    await tester.tap(find.byTooltip(reset));
    await tester.pumpAndSettle();
    expect(settings.params.prompt, '');
    expect(settings.params.negativePrompt, '');
    expect(find.text('角色 1'), findsNothing);
    expect(find.text(done), findsOneWidget);

    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(settings.params.prompt, '1girl');
    expect(settings.params.negativePrompt, 'lowres');
    expect(find.text('角色 1'), findsOneWidget);
    expect(find.text(done), findsNothing);

    await tester.tap(find.byTooltip('取消选中图片'));
    await tester.pumpAndSettle();

    // 带「撤销」的提示条不会一直挂着。
    await tester.tap(find.byTooltip(reset));
    await tester.pumpAndSettle();
    expect(find.text(done), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.text(done), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('生成张数点标题换成生成批次：批次数和冷却能改，和张数互不影响', (tester) async {
    final settings = await pumpPage(tester, const Size(1400, 900));
    expect(find.text('生成 1 张图'), findsOneWidget);
    // 张数在左栏滚动区的下面，先滚过去。
    await tester.ensureVisible(find.byType(ImageCountSetting));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(ImageCountSetting), matching: find.text('4')));
    await tester.pumpAndSettle();
    expect(settings.params.nSamples, 4);

    await tester.tap(find.byTooltip('换成生成批次'));
    await tester.pumpAndSettle();
    expect(settings.showBatchCount, true);
    expect(find.text('生成批次'), findsOneWidget);
    expect(find.text('每批 4 张'), findsOneWidget);
    expect(find.byTooltip('少一批'), findsOneWidget);
    await tester.tap(find.byTooltip('多一批'));
    await tester.tap(find.byTooltip('多一批'));
    await tester.pumpAndSettle();
    expect(settings.batchCount, 3);
    expect(find.text('生成 4 张 × 3 批'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('batch-count')), '12');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.enterText(find.byKey(const ValueKey('batch-cooldown')), '2.5');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect((settings.batchCount, settings.batchCooldown), (12, 2.5));
    expect(settings.params.nSamples, 4);

    await tester.tap(find.byTooltip('换成生成张数'));
    await tester.pumpAndSettle();
    expect(find.text('生成张数'), findsOneWidget);
    expect(find.text('共 12 批'), findsOneWidget);
    expect(find.text('生成 4 张 × 12 批'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('旧设置和输入的批次数最多 20，到上限禁用加号，冷却上限仍为 3600 秒', (tester) async {
    final old = AppSettings.fromJson({'batchCount': 999, 'batchCooldown': 9999});
    expect((old.batchCount, old.batchCooldown), (20, 3600));
    expect(AppSettings.fromJson({'batchCount': 3.8}).batchCount, 3);
    expect(AppSettings.fromJson({'batchCount': 1e20}).batchCount, 20);

    final settings = await pumpPage(tester, const Size(1400, 900));
    await tester.ensureVisible(find.byType(ImageCountSetting));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('换成生成批次'));
    await tester.pumpAndSettle();
    final count = find.byKey(const ValueKey('batch-count'));
    final plus = find.byTooltip('多一批');
    final button = find.ancestor(of: plus, matching: find.byType(FlatIconButton));
    Future<void> enter(String value) async {
      await tester.enterText(count, value);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    await enter('19');
    expect(tester.widget<FlatIconButton>(button).onPressed, isNotNull);
    await tester.tap(plus);
    await tester.pumpAndSettle();
    expect(settings.batchCount, 20);
    expect(tester.widget<FlatIconButton>(button).onPressed, isNull);
    await tester.tap(find.byTooltip('少一批'));
    await tester.pumpAndSettle();
    expect(settings.batchCount, 19);
    await enter('99999999999999999999');
    expect(settings.batchCount, 20);
    expect(find.descendant(of: count, matching: find.text('20')), findsOneWidget);
    expect(tester.widget<FlatIconButton>(button).onPressed, isNull);
  });

  testWidgets('在图上摆角色位置：点哪放哪，V4.5 吸附到 5×5 格子', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = AppSettings(params: GenerationParams(model: ImageModel.v45Full));
    final controller = GenerateController(
      settings: settings,
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    controller.addCharacter(CharacterGender.female);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: GeneratePage(
          settings: settings,
          settingsStore: controller.settingsStore,
          imageStore: controller.imageStore,
          controller: controller,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('在图上摆放角色位置'));
    await tester.pumpAndSettle();
    expect(controller.params.customPositions, true);
    expect(find.byType(PositionEditor), findsOneWidget);

    final area = tester.getRect(find.byKey(const ValueKey('position-canvas')));
    await tester.tapAt(area.topLeft + Offset(area.width * 0.12, area.height * 0.85));
    await tester.pumpAndSettle();
    final c = controller.params.characters.single;
    expect((c.x, c.y), (0.1, 0.9));

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.byType(PositionEditor), findsNothing);
    expect(tester.takeException(), isNull);

    await finish(tester, controller);
    final saved = (await controller.settingsStore.load()).params.characters.single;
    expect((saved.x, saved.y), (0.1, 0.9));
  });

  testWidgets('默认 V5 Curated；模型菜单分新旧两组；V5 Full 默认节省档，负面提示词整块隐藏', (tester) async {
    final settings = await pumpPage(tester, const Size(1400, 900));
    expect(find.text('V5 Curated'), findsOneWidget);
    expect(find.text('档位'), findsNothing);
    await tester.tap(find.text('V5 Curated'));
    await tester.pumpAndSettle();
    expect(find.text('新'), findsOneWidget);
    expect(find.text('旧版'), findsOneWidget);
    expect(find.text(ImageModel.v45Full.fullName), findsOneWidget);
    await tester.tap(find.text('NAI Diffusion V5 Full'));
    await tester.pumpAndSettle();
    expect(settings.params.model, ImageModel.v5Full);
    expect(find.text('档位'), findsOneWidget);
    expect(find.text('透明背景'), findsOneWidget);

    // 节省档：摘要里步数固定 14，采样器是 Euler Ancestral，没有负面提示词。
    expect(settings.params.isMedium, true);
    expect(find.text('14'), findsOneWidget);
    expect(find.text('Euler Ancestral'), findsOneWidget);
    expect(find.text('负面提示词'), findsNothing);
    await tester.tap(find.text('标准'));
    await tester.pumpAndSettle();
    expect(settings.params.effort, Effort.high);
    expect(find.text('负面提示词'), findsOneWidget);
    await tester.tap(find.text('节省'));
    await tester.pumpAndSettle();
    expect(settings.params.effort, Effort.medium);
    expect(tester.takeException(), isNull);
  });

  testWidgets('旧版模型：V3 没有模式和角色，多了 Decrisp、自动和 SMEA；V4 有旧版调节开关', (tester) async {
    final settings = await pumpPage(tester, const Size(1400, 900));
    await tester.tap(find.text('V5 Curated'));
    await tester.pumpAndSettle();
    expect(find.text(ImageModel.v4Full.fullName), findsOneWidget);
    await tester.tap(find.text('NAI Diffusion Anime V3'));
    await tester.pumpAndSettle();
    expect(settings.params.model, ImageModel.animeV3);
    expect(find.text('模式'), findsNothing);
    expect(find.text('角色提示词'), findsNothing);
    expect(find.text('精准参考'), findsNothing);
    expect(find.text('Vibe 迁移'), findsOneWidget);

    await tester.tap(find.byTooltip('展开'));
    await tester.pumpAndSettle();
    expect(find.text('Decrisp'), findsOneWidget);
    expect(find.text('自动'), findsOneWidget);
    expect(find.text('DYN'), findsNothing);
    // 点 SMEA 会关掉自动，然后能选 DYN。
    await tester.tap(find.text('SMEA'));
    await tester.pumpAndSettle();
    expect((settings.params.autoSmea, settings.params.smea), (false, true));
    expect(find.text('DYN'), findsOneWidget);
    await tester.tap(find.text('Decrisp'));
    await tester.pumpAndSettle();
    expect(settings.params.decrisper, true);

    settings.params
      ..switchModel(ImageModel.v4Full)
      ..scale = 7;
    await tester.tap(find.text('高级设置'));
    await tester.pumpAndSettle();
    // V4 推荐引导 2–6，超出时和官网一样提醒。
    expect(find.textContaining('提示词引导太高'), findsOneWidget);
    expect(find.text('Decrisp'), findsNothing);
    expect(find.text('噪声调度'), findsOneWidget);
    await tester.tap(find.text('旧版提示词调节模式（不推荐）'));
    await tester.pumpAndSettle();
    expect(settings.params.legacyUc, true);
    expect(tester.takeException(), isNull);
  });

  testWidgets('模式点一下就在动漫和 Furry 之间切换', (tester) async {
    final settings = await pumpPage(tester, const Size(1400, 900));
    await tester.tap(find.text('动漫'));
    await tester.pumpAndSettle();
    expect(settings.params.mode, PromptMode.furry);
    await tester.tap(find.text('Furry'));
    await tester.pumpAndSettle();
    expect(settings.params.mode, PromptMode.anime);
  });

  testWidgets('负面提示词可以合进标签页，也能再拆开', (tester) async {
    final settings = await pumpPage(tester, const Size(1400, 900));
    expect(find.textContaining('质量词'), findsOneWidget);
    expect(find.textContaining('负面预设'), findsOneWidget);

    await tester.tap(find.byTooltip('合并负面提示词'));
    await tester.pumpAndSettle();
    expect(settings.negativeDetached, false);
    expect(find.text('负面提示词'), findsOneWidget);
    expect(find.textContaining('质量词'), findsOneWidget);
    expect(find.textContaining('负面预设'), findsNothing);

    await tester.tap(find.text('负面提示词'));
    await tester.pumpAndSettle();
    expect(find.textContaining('质量词'), findsNothing);
    expect(find.textContaining('负面预设'), findsOneWidget);

    await tester.tap(find.byTooltip('拆开负面提示词'));
    await tester.pumpAndSettle();
    expect(settings.negativeDetached, true);
    expect(find.textContaining('质量词'), findsOneWidget);
    expect(find.textContaining('负面预设'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Ctrl+Enter 生成：尺寸太大时报错', (tester) async {
    final settings = await pumpPage(tester, const Size(1400, 900), connected: true);
    settings.params
      ..width = 2048
      ..height = 2048;
    await tester.tap(find.byType(TextField).first);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.textContaining('图片太大了'), findsOneWidget);
  });

  testWidgets('输入框里 Ctrl+Z 撤销、Ctrl+Y 重做', (tester) async {
    final text = TextEditingController();
    addTearDown(text.dispose);
    await tester.pumpWidget(
      MaterialApp(
        shortcuts: appShortcuts,
        home: Material(child: TextField(controller: text)),
      ),
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    // 撤销记录半秒记一次，每步之间等一下。
    for (final s in ['girl', 'girl, solo']) {
      await tester.enterText(find.byType(TextField), s);
      await tester.pump(const Duration(seconds: 1));
    }
    Future<void> ctrl(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    await ctrl(LogicalKeyboardKey.keyZ);
    expect(text.text, 'girl');
    await ctrl(LogicalKeyboardKey.keyY);
    expect(text.text, 'girl, solo');
  });

  testWidgets('图生图：有基础图才出现强度和噪声，画了蒙版换成重绘强度', (tester) async {
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = AppSettings(baseUrl: '', apiKey: '');
    final controller = GenerateController(
      settings: settings,
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: GeneratePage(
          settings: settings,
          settingsStore: controller.settingsStore,
          imageStore: controller.imageStore,
          controller: controller,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('上传图片'), findsOneWidget);
    expect(find.text('强度'), findsNothing);

    await tester.runAsync(() async => controller.setBaseImage(await solidPng(832, 1216)));
    await tester.pumpAndSettle();
    expect(find.byTooltip('上传图片'), findsNothing);
    expect(find.text('强度'), findsOneWidget);
    expect(find.text('噪声'), findsOneWidget);

    await tester.tap(find.byTooltip('局部重绘'));
    await tester.pumpAndSettle();
    expect(find.text('保存并关闭'), findsOneWidget);
    await tester.dragFrom(tester.getCenter(find.byType(CanvasEditor)), const Offset(40, 40));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存并关闭'));
    await tester.pumpAndSettle();

    expect(controller.baseImage!.hasMask, true);
    expect(controller.action, GenerateAction.infill);
    expect(find.text('局部重绘'), findsOneWidget);
    expect(find.text('强度'), findsOneWidget);
    expect(find.text('噪声'), findsNothing);
    expect(find.byTooltip('编辑蒙版'), findsOneWidget);

    // 聚焦区域：按 S 换工具，框一块，保存后卡片上显示「聚焦重绘」。
    await tester.tap(find.byTooltip('编辑蒙版'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.pumpAndSettle();
    expect(find.text('最小上下文范围'), findsOneWidget);
    final center = tester.getCenter(find.byType(CanvasEditor));
    await tester.dragFrom(center - const Offset(150, 150), const Offset(300, 300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存并关闭'));
    await tester.pumpAndSettle();
    expect(controller.baseImage!.focused, true);
    expect(find.text('聚焦重绘'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await finish(tester, controller);
  });
}

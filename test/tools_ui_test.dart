import 'dart:convert';
import 'dart:io';

import 'package:esora/api/generation.dart';
import 'package:esora/api/nai_client.dart';
import 'package:esora/app/app.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/png_metadata.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/generate_page.dart';
import 'package:esora/features/generate/import_flow.dart';
import 'package:esora/features/generate/prompt_field.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'image_ops_test.dart' show solidPng;

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('esora_tools_'));
  tearDown(() => temp.deleteSync(recursive: true));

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
      settingsStore: SettingsStore(File('${temp.path}/settings.json')),
      imageStore: ImageStore(Directory('${temp.path}/images')),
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

  /// 拆掉界面、等保存的计时器走完，再释放控制器。
  Future<void> finish(WidgetTester tester, GenerateController c) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
    c.dispose();
  }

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
    expect(tester.takeException(), isNull);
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
    await finish(tester, c);
  });
}

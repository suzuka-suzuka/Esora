import 'dart:convert';
import 'dart:io';

import 'package:esora/api/generation.dart';
import 'package:esora/app/app.dart';
import 'package:esora/app/shell.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/png_metadata.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/touch.dart';
import 'package:esora/features/gallery/gallery_index.dart';
import 'package:esora/features/gallery/gallery_page.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/generate_page.dart';
import 'package:esora/features/generate/history_store.dart';
import 'package:esora/features/generate/image_tools.dart';
import 'package:esora/features/generate/import_flow.dart';
import 'package:esora/features/generate/layout/layout_editor.dart';
import 'package:esora/features/generate/layout/page_layout.dart';
import 'package:esora/features/settings/settings_page.dart';
import 'package:esora/l10n/generated/app_localizations.dart';
import 'package:esora/l10n/language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'image_ops_test.dart' show solidPng;
import 'support/test_stores.dart';
import 'support/widget_io.dart';

void main() {
  late Directory root;
  late MemorySettingsStore store;
  final languages = AppLanguage.values.where((language) => language != AppLanguage.system);
  const prompt = '夏の空, 雲, a blue sky, 1.2::light::';

  setUp(() {
    root = Directory.systemTemp.createTempSync('esora_language_');
    store = MemorySettingsStore();
  });

  tearDown(() {
    debugTouchOnly = null;
    setAppLocale(const Locale('zh'));
    root.deleteSync(recursive: true);
  });

  test('按系统首选语言、文字和地区匹配简繁中文，未知语言回退英语', () {
    final resolve = AppLanguage.system.resolve;
    for (final region in ['TW', 'HK', 'MO']) {
      expect(resolve([Locale('zh', region)]), AppLanguage.traditional);
    }
    for (final region in ['CN', 'SG', null]) {
      expect(resolve([Locale('zh', region)]), AppLanguage.simplified);
    }
    expect(
      resolve(const [
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant', countryCode: 'CN'),
      ]),
      AppLanguage.traditional,
    );
    expect(
      resolve(const [
        Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans', countryCode: 'HK'),
      ]),
      AppLanguage.simplified,
    );
    expect(resolve(const [Locale('fr'), Locale('ja', 'JP'), Locale('en')]), AppLanguage.japanese);
    expect(resolve(const [Locale('en', 'GB'), Locale('zh')]), AppLanguage.english);
    expect(resolve(const [Locale('de')]), AppLanguage.english);
    expect(resolve(const []), AppLanguage.english);
    expect(AppLanguage.simplified.resolve(const [Locale('ja')]), AppLanguage.simplified);
  });

  test('旧设置和无效语言跟随系统，四种语言持久化后可读回', () async {
    expect(AppSettings.fromJson({}).language, AppLanguage.system);
    expect(AppSettings.fromJson({'language': 'xx'}).language, AppLanguage.system);
    expect(AppSettings.fromJson({'language': 1}).language, AppLanguage.system);
    for (final language in AppLanguage.values) {
      final storage = SettingsStore(File.fromUri(root.uri.resolve('settings.json')));
      await storage.save(
        AppSettings(
          language: language,
          params: GenerationParams(prompt: prompt),
        ),
      );
      final saved = await storage.load();
      expect(saved.language, language);
      expect(saved.params.prompt, prompt);
    }
  });

  test('四套资源都包含全部键，格式示例原样保留，英文能区分单复数', () {
    expect(
      AppLocalizations.supportedLocales,
      unorderedEquals(languages.map((lang) => lang.locale)),
    );
    Map<String, dynamic> readMessages(String locale) =>
        jsonDecode(File('lib/l10n/app_$locale.arb').readAsStringSync()) as Map<String, dynamic>;
    final template = readMessages('zh');
    final expected = template.keys.where((key) => !key.startsWith('@')).toSet();
    for (final lang in languages) {
      final s = lookupAppLocalizations(lang.locale!);
      final messages = readMessages(s.localeName);
      final keys = messages.keys.where((key) => !key.startsWith('@')).toSet();
      expect(keys, expected, reason: s.localeName);
      for (final key in keys) {
        final reason = '${s.localeName}.$key';
        expect(messages[key], isNotEmpty, reason: reason);
        expect(messages[key], isNot(matches(RegExp(r'(?:。|[^.]\.)\}*\s*$'))), reason: reason);
        // 英文复数采用 ICU 的 {count, plural, …}，其他语言可能直接写 {count}。
        final placeholders = template['@$key']?['placeholders'] as Map<String, dynamic>?;
        if (placeholders == null) continue;
        for (final name in placeholders.keys) {
          expect(messages[key], contains(RegExp('[{]$name[,}]')), reason: reason);
        }
      }
      expect(s.templateHelp, contains('{prompt|first:40|pre:-}'));
      expect(s.templateHelp, contains('{characters}'));
      expect(s.unknownToken('foo'), contains('{foo}'));
      expect(s.templateHelp, isNot(contains("'{")));
      expect(s.cleanImportHint, contains('{}'));
    }
    final en = lookupAppLocalizations(const Locale('en'));
    expect(en.generateImages(1), 'Generate 1 image');
    expect(en.generateImages(2), 'Generate 2 images');
    expect(en.packingImages(2, 1), 'Packing 2 images into 1 archive…');
  });

  test('历史、图库、布局和生成请求使用稳定标识，切换语言只改变显示', () {
    final params = GenerationParams(prompt: prompt, negativePrompt: '低品質, blurry');
    final request = buildGenerateRequest(params, seed: 42);
    final controller = GenerateController(
      settings: AppSettings(params: params),
      settingsStore: store,
      imageStore: ImageStore(root),
    );
    addTearDown(controller.dispose);
    final old = encodeHistory([
      HistoryEntry(params: params, seed: 42, batchSize: 1, file: File('test.png')),
    ]);
    final item = (old['entries'] as List).single as Map;
    item['tool'] = '移除背景';
    item['variant'] = '蒙版';
    final restored = decodeHistory(old, exists: (_) => true).single;
    final enhanced = HistoryEntry(params: params, seed: 42, batchSize: 1, tool: '增强');
    final gallery = GalleryItem.fromJson({
      'path': 'test.png',
      'size': 1,
      'modified': 2,
      'kind': 'director',
      'tool': '线稿',
    })!;
    final layout = builtInLayout('layout-a');
    final json = layout.toJson();
    controller.task = GenerationTask.encodeVibe;
    for (final language in languages) {
      setAppLocale(language.locale!);
      expect(controller.busy, isTrue);
      expect(controller.busyLabel, tr.encodingVibe);
      expect(controller.filenameMeta(restored).type, 'bg-removal');
      expect(controller.filenameMeta(enhanced).type, 'enhanced');
      expect(restored.tool, tr.removeBackground);
      expect(restored.variant, tr.mask);
      expect(gallery.kindLabel, tr.lineArt);
      expect(gallery.toJson()['tool'], 'lineart');
      final encoded = (encodeHistory([restored])['entries'] as List).single;
      expect(encoded['tool'], 'bg-removal');
      expect(encoded['variant'], 'mask');
      expect(buildGenerateRequest(params, seed: 42), request);
      expect(elementInfo('prompt')!.name, tr.prompt);
      expect(layoutText('image.settings'), tr.settings);
      expect(layoutText('我的設定 - prompt'), '我的設定 - prompt');
      expect(layout.toJson(), json);
      expect(sizePresetFor(832, 1216)!.shape.label, tr.portrait);
      expect(
        ReferenceType.characterAndStyle.wireName(sameOutfit: false),
        'character&style_anyoutfit',
      );
    }
  });

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<GenerateController> start(
    WidgetTester tester,
    AppSettings settings, {
    bool mobile = false,
  }) async {
    debugTouchOnly = mobile;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = mobile ? const Size(360, 740) : const Size(1400, 900);
    addTearDown(tester.view.reset);
    // 用浅色跑一轮所有布局、手机面板、画布和各类对话框。
    if (settings.language == AppLanguage.traditional) settings.theme = 'light';
    settings.welcomeCompleted = true;
    await tester.pumpWidget(
      EsoraApp(settings: settings, settingsStore: store, imageStore: ImageStore(root)),
    );
    await tester.pumpAndSettle();
    if (settings.theme == 'light') {
      expect(Theme.of(tester.element(find.byType(GeneratePage))).brightness, Brightness.light);
    }
    return tester.widget<GeneratePage>(find.byType(GeneratePage)).controller!;
  }

  Future<void> finish(WidgetTester tester) async {
    await unmountImageUi(tester);
    await tester.pumpAndSettle();
  }

  testWidgets('设置页四语即时切换，不重建生成控制器，输入和选择保留', (tester) async {
    final settings = AppSettings(
      language: AppLanguage.simplified,
      params: GenerationParams(prompt: prompt),
    );
    final controller = await start(tester, settings);
    final rail = find.byType(NavRail);
    Finder nav(String text) => find.descendant(of: rail, matching: find.text(text));
    await tap(tester, nav('设置'));
    await tap(tester, find.text('界面'));
    for (final language in [
      AppLanguage.english,
      AppLanguage.japanese,
      AppLanguage.traditional,
      AppLanguage.simplified,
    ]) {
      await tap(tester, find.byKey(const ValueKey('app-language')));
      await tap(tester, find.text(language.nativeName!).last);
      final s = lookupAppLocalizations(language.locale!);
      expect(find.text(s.appLanguage), findsOneWidget);
      expect(find.text(s.pageLayout), findsOneWidget);
      expect(nav(s.gallery), findsOneWidget);
      expect(settings.language, language);
      expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).locale, language.locale);
      final material = MaterialLocalizations.of(tester.element(find.byType(SettingsPage)));
      expect(material.cancelButtonLabel.toLowerCase(), s.cancel.toLowerCase());
      await tester.pump(const Duration(seconds: 1));
      expect((await store.load()).language, language);
      await tap(tester, nav(s.generate));
      expect(tester.widget<GeneratePage>(find.byType(GeneratePage)).controller, same(controller));
      expect(find.text(s.generateImages(1)), findsOneWidget);
      expect(find.text(s.negativePrompt), findsWidgets);
      expect(find.text(prompt), findsWidgets);
      expect(settings.params.prompt, prompt);
      await tap(tester, nav(s.settings));
    }
    await finish(tester);
  });

  testWidgets('系统语言变化时自动跟随，手动指定后保持语言', (tester) async {
    final platform = tester.binding.platformDispatcher;
    platform.localesTestValue = const [Locale('zh', 'HK')];
    addTearDown(platform.clearLocalesTestValue);
    final settings = AppSettings();
    await start(tester, settings);
    expect(find.text('圖庫'), findsOneWidget);
    platform.localesTestValue = const [Locale('ja', 'JP')];
    await tester.pumpAndSettle();
    expect(find.text('ギャラリー'), findsOneWidget);
    await tap(tester, find.descendant(of: find.byType(NavRail), matching: find.text('設定')));
    await tap(tester, find.text(tr.interface));
    await tap(tester, find.byKey(const ValueKey('app-language')));
    await tap(tester, find.text('English'));
    platform.localesTestValue = const [Locale('zh', 'CN')];
    await tester.pumpAndSettle();
    expect(find.text('App language'), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey('app-language')));
    await tap(tester, find.text('System default').last);
    expect(find.text('界面语言'), findsOneWidget);
    expect(settings.language, AppLanguage.system);
    await finish(tester);
  });

  for (final language in languages) {
    testWidgets('手机抽屉、设置和图库 · ${language.tag}', (tester) async {
      final s = lookupAppLocalizations(language.locale!);
      final settings = AppSettings(language: language);
      await start(tester, settings, mobile: true);
      Future<void> go(String title) async {
        await tap(tester, find.byTooltip(s.menu).hitTestable());
        await tester.tap(find.descendant(of: find.byType(Drawer), matching: find.text(title)));
        if (title == s.gallery) {
          await tester.pump();
          final gallery = tester.widget<GalleryPage>(find.byType(GalleryPage)).gallery;
          await pumpUntilIo(tester, () => gallery.loaded && !gallery.loading);
        }
        await tester.pumpAndSettle();
      }

      expect(find.text(s.tapToPrompt).hitTestable(), findsOneWidget);
      expect(find.text(s.newCanvas), findsNothing);
      await go(s.appSettings);
      for (final section in SettingsSection.values) {
        if (section == SettingsSection.shortcuts) {
          expect(find.text(s.shortcuts), findsNothing);
          continue;
        }
        await tap(tester, find.text(section.label).first);
        if (section == SettingsSection.ui) expect(find.text(s.appLanguage), findsOneWidget);
        await tap(tester, find.byTooltip(s.back).first);
      }
      await go(s.gallery);
      expect(find.byTooltip(s.menu), findsWidgets);
      await tap(tester, find.byTooltip(s.filterGallery));
      expect(find.text(s.thumbnailSize), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await go(s.generate);
      expect(find.text(s.tapToPrompt).hitTestable(), findsOneWidget);
      expect(find.text(s.newCanvas), findsNothing);
      await finish(tester);
    });

    testWidgets('窄屏提示词、参考图、参数、画布和导演工具 · ${language.tag}', (tester) async {
      final s = lookupAppLocalizations(language.locale!);
      final settings = AppSettings(
        language: language,
        params: GenerationParams(model: ImageModel.v5Full),
      );
      await start(tester, settings, mobile: true);
      tester.view.physicalSize = const Size(320, 640);
      await tester.pumpAndSettle();
      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      await tap(tester, find.byKey(const ValueKey('mobile-prompt-bar')));
      await tap(tester, find.text(s.references).hitTestable().first);
      await tap(tester, find.text(s.snippets).hitTestable().first);
      expect(find.text(s.newSnippet), findsOneWidget);
      await tap(tester, find.byTooltip(s.parameters));
      await tester.scrollUntilVisible(
        find.text(s.advancedSettings),
        220,
        scrollable: find
            .ancestor(of: find.text(s.imageSettings), matching: find.byType(Scrollable))
            .first,
      );
      await tester.pumpAndSettle();
      await tap(tester, find.text(s.advancedSettings));
      await tap(tester, find.byTooltip(s.closeParameters));
      await back();
      await tap(tester, find.byTooltip(s.directorTools));
      expect(find.text(s.directorTools), findsOneWidget);
      await back();
      await tap(tester, find.byKey(const ValueKey('mobile-prompt-bar')));
      await tap(tester, find.text(s.references).hitTestable().first);
      expect(find.text(s.importImage).hitTestable(), findsOneWidget);
      await tap(tester, find.text(s.newCanvas));
      expect(find.byKey(const ValueKey('canvas-workspace')), findsOneWidget);
      await tap(tester, find.byTooltip(s.layers));
      await finish(tester);
    });

    testWidgets('手机图片导入和增强对话框可以取消，不更改已输入的提示词 · ${language.tag}', (tester) async {
      final s = lookupAppLocalizations(language.locale!);
      final settings = AppSettings(
        language: language,
        params: GenerationParams(prompt: prompt),
      );
      final c = await start(tester, settings, mobile: true);
      tester.view.physicalSize = const Size(320, 640);
      await tester.pumpAndSettle();
      BuildContext dialogContext() => tester.element(find.byType(GeneratePage));
      final png = writePngText((await tester.runAsync(() => solidPng(64, 64)))!, {
        'Software': 'NovelAI',
        'Source': 'NovelAI Diffusion V4.5 1229B44F',
        'Comment': jsonEncode({'prompt': 'a tree', 'uc': 'rain', 'request_type': 'Img2ImgRequest'}),
      });
      final imported = showImageImportDialog(dialogContext(), c, png);
      await tester.pumpAndSettle();
      expect(find.text(s.useImage), findsOneWidget);
      expect(find.text(s.importParameters), findsWidgets);
      await tap(tester, find.byTooltip(s.close).hitTestable().last);
      expect(await imported, isFalse);
      final entry = HistoryEntry(
        params: GenerationParams(width: 64, height: 64),
        seed: 9,
        batchSize: 1,
        bytes: png,
      );
      final dialog = showEnhanceDialog(dialogContext(), c, entry);
      await tester.pumpAndSettle();
      expect(find.text(s.magnitude), findsOneWidget);
      await tap(tester, find.text(s.separateStrengthNoise));
      expect(find.text(s.noise), findsWidgets);
      await tap(tester, find.text(s.cancel));
      await dialog;
      expect(settings.params.prompt, prompt);
      expect(c.history, isEmpty);
      await finish(tester);
    });

    testWidgets('V3 参数、批次、角色和两种参考图 · ${language.tag}', (tester) async {
      final s = lookupAppLocalizations(language.locale!);
      final settings = AppSettings(
        language: language,
        showBatchCount: true,
        params: GenerationParams(model: ImageModel.animeV3),
      );
      final c = await start(tester, settings);
      expect(find.text(s.batchCount), findsWidgets);
      await tap(tester, find.byTooltip(s.expand).first);
      expect(find.text(s.automatic), findsOneWidget);
      await tap(tester, find.text(s.advancedSettings));
      expect(find.text(s.noiseSchedule), findsOneWidget);
      await tap(tester, find.byTooltip(s.collapse).first);
      c.switchModel(ImageModel.v45Full);
      c.addCharacter(CharacterGender.female);
      await tester.runAsync(() async {
        final png = await solidPng(64, 64);
        expect(await c.addVibeImage(png), isTrue);
        expect(await c.addPreciseImage(png), isTrue);
      });
      await tester.pumpAndSettle();
      expect(find.text(s.characterNumber(1)), findsOneWidget);
      expect(find.text(s.informationExtracted), findsOneWidget);
      expect(find.text(s.fidelity), findsOneWidget);
      expect(find.text(s.vibeConflict), findsOneWidget);
      await finish(tester);
    });

    testWidgets('宽屏五套布局和布局编辑器 · ${language.tag}', (tester) async {
      final settings = AppSettings(language: language);
      final controller = await start(tester, settings);
      for (final layout in builtInLayouts) {
        settings.imageLayoutPresetId = layout.id;
        controller.settingsChanged();
        await tester.pumpAndSettle();
        expect(find.text(tr.generateImages(1)), findsOneWidget);
      }
      await unmountImageUi(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(language),
          locale: language.locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          home: LayoutEditorPage(start: builtInLayouts.first),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(tr.layoutEditor), findsOneWidget);
      await tap(tester, find.text(tr.splitPreview));
      await finish(tester);
    });
  }
}

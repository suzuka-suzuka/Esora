import 'dart:io';

import 'package:esora/app/app.dart';
import 'package:esora/app/palette.dart';
import 'package:esora/app/shell.dart';
import 'package:esora/app/theme.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/touch.dart';
import 'package:esora/features/gallery/gallery_page.dart';
import 'package:esora/features/generate/canvas_editor.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/generate_page.dart';
import 'package:esora/features/generate/generation_progress.dart';
import 'package:esora/features/generate/prompt_field.dart';
import 'package:esora/features/generate/widgets.dart';
import 'package:esora/features/settings/settings_page.dart';
import 'package:esora/features/settings/welcome_page.dart';
import 'package:esora/l10n/language.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_stores.dart';
import 'support/widget_io.dart';

void main() {
  late Directory root;
  late MemorySettingsStore store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('esora_theme_');
    store = MemorySettingsStore();
  });
  tearDown(() {
    debugTouchOnly = null;
    Palette.current = ThemeStyle('dark');
    root.deleteSync(recursive: true);
  });

  test('旧设置和损坏的主题都回到默认配色，预设之间保留自定义颜色', () {
    for (final json in <Map<String, Object?>>[
      {},
      {'theme': 'missing'},
      {'theme': 7},
      {'theme': 'custom'},
      {'theme': 'custom', 'customColors': true},
      {
        'theme': 'custom',
        'customColors': {'background': '#123456', 'text': '#abc', 'accent': 'oops'},
      },
    ]) {
      expect(AppSettings.fromJson(json).theme, 'dark');
    }
    final s = AppSettings(theme: 'light', customColors: themes['ink']!.colors.readable());
    final restored = AppSettings.fromJson(s.toJson());
    expect(restored.theme, 'light');
    expect(restored.customColors!.toJson(), s.customColors!.toJson());
    expect(Palette.faint, const Color(0x80ffffff));
    expect(Palette.border, const Color(0xff22253f));
    expect(Palette.onGold, const Color(0xff13152c));
    for (final id in themes.keys) {
      Palette.current = ThemeStyle(id);
      final theme = buildTheme();
      expect(theme.brightness, Palette.current.light ? Brightness.light : Brightness.dark);
      expect(theme.colorScheme.onPrimary, Palette.onGold);
      expect(theme.colorScheme.onSurface, Palette.text);
      expect(theme.colorScheme.onError, Palette.onDanger);
      expect(theme.textTheme.bodyMedium!.color, Palette.text);
      expect(
        systemUiStyle.statusBarIconBrightness,
        Palette.current.light ? Brightness.dark : Brightness.light,
      );
      expect(
        systemUiStyle.systemNavigationBarIconBrightness,
        systemUiStyle.statusBarIconBrightness,
      );
    }
  });

  Future<void> start(
    WidgetTester t,
    AppSettings settings, {
    Size size = const Size(1400, 900),
  }) async {
    debugTouchOnly = size.width < 600;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      EsoraApp(settings: settings, settingsStore: store, imageStore: ImageStore(root)),
    );
    expect(Palette.current.id, settings.theme);
    expect(
      t.widget<MaterialApp>(find.byType(MaterialApp)).theme!.scaffoldBackgroundColor,
      themes[settings.theme]!.colors.background,
    );
    final bars = t.widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
      find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
    );
    expect(bars.first.value.statusBarIconBrightness, systemUiStyle.statusBarIconBrightness);
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder finder) async {
    await t.ensureVisible(finder);
    await t.pumpAndSettle();
    await t.tap(finder);
    await t.pumpAndSettle();
  }

  Finder nav(String label) => find.descendant(of: find.byType(NavRail), matching: find.text(label));
  Finder card(String id) => find.byKey(ValueKey('theme-$id'));

  testWidgets('切换主题保留提示词、编辑状态、滚动位置和正在生成的批次，更新常量子树和权重色', (t) async {
    final s = AppSettings(language: AppLanguage.simplified, welcomeCompleted: true);
    await start(t, s);
    final c = t.widget<GeneratePage>(find.byType(GeneratePage)).controller!;
    final prompt = find.descendant(
      of: find.byType(PromptField).first,
      matching: find.byType(EditableText),
    );
    const text = '2.0::sky:: ||red|blue|| !macro:test!';
    await t.enterText(prompt, text);
    await t.pumpAndSettle();
    final editor = t.state<EditableTextState>(prompt);
    final scroll = t
        .stateList<ScrollableState>(find.ancestor(of: prompt, matching: find.byType(Scrollable)))
        .firstWhere((e) => e.position.maxScrollExtent > 0);
    scroll.position.jumpTo(45);
    await t.pumpAndSettle();
    final offset = scroll.position.pixels;
    expect(offset, greaterThan(0));
    await tap(t, nav(tr.settings));
    await tap(t, find.text(tr.interface));
    final page = t.state(find.byType(SettingsPage));
    c
      ..task = GenerationTask.generate
      ..batchTotal = 9
      ..batchIndex = 4
      ..generationProgress = const StreamingProgress(.45);
    await t.tap(card('light'));
    await t.pump();
    expect(Palette.current.id, 'light');
    expect(t.state(find.byType(SettingsPage)), same(page));
    expect(c.task, GenerationTask.generate);
    expect(c.batchIndex, 4);
    expect(c.batchTotal, 9);
    expect((c.generationProgress as StreamingProgress).value, .45);
    expect(scroll.position.pixels, offset);
    expect(editor.mounted, isTrue);
    final spans = (editor.renderEditable.text! as TextSpan).children!.cast<TextSpan>();
    expect(
      spans.firstWhere((span) => span.text == 'sky').style!.color!.toARGB32(),
      Palette.current.weightHigh.toARGB32(),
    );
    expect(
      spans.firstWhere((span) => span.text == '||red|blue||').style!.color,
      Palette.current.choice,
    );
    expect(
      spans.firstWhere((span) => span.text == '!macro:test!').style!.color,
      Palette.current.macro,
    );
    c
      ..task = null
      ..batchIndex = null
      ..generationProgress = null;
    await t.pumpAndSettle();
    await tap(t, nav(tr.generate));
    expect(t.widget<GeneratePage>(find.byType(GeneratePage)).controller, same(c));
    expect(t.state(prompt), same(editor));
    expect(s.params.prompt, text);
    expect(scroll.position.pixels, offset);
    final box = find.descendant(of: find.byType(NaiCard), matching: find.byType(DecoratedBox));
    expect(
      t
          .widgetList<DecoratedBox>(box)
          .any((w) => (w.decoration as BoxDecoration?)?.color == Palette.panel),
      isTrue,
    );
    await t.tap(nav(tr.gallery));
    await t.pump();
    final gallery = t.widget<GalleryPage>(find.byType(GalleryPage)).gallery;
    await pumpUntilIo(t, () => gallery.loaded && !gallery.loading);
    await t.pumpAndSettle();
    expect(Theme.of(t.element(find.byType(GalleryPage))).brightness, Brightness.light);
    await t.pump(const Duration(seconds: 1));
    expect((await store.load()).theme, 'light');
    await unmountImageUi(t);
  });

  testWidgets('自定义从当前预设开始，取色器常开并自动校正，来回选择不丢失', (t) async {
    final s = AppSettings(language: AppLanguage.simplified, welcomeCompleted: true, theme: 'ink');
    await start(t, s);
    await tap(t, nav(tr.settings));
    await tap(t, find.text(tr.interface));
    expect(t.getTopLeft(card('terminal')).dy, t.getTopLeft(card('dark')).dy);
    expect(t.getSize(card('legacy')).height, t.getSize(card('custom')).height);
    await tap(t, card('custom'));
    expect(s.customColors!.toJson(), themes['ink']!.colors.readable().toJson());
    await tap(t, find.text(tr.themeText));
    final picker = find.byType(ColorPickerPanel);
    expect(t.widget<ColorPickerPanel>(picker).opaque, isTrue);
    await t.enterText(find.descendant(of: picker, matching: find.byType(TextField)), 'ffffff');
    await t.pumpAndSettle();
    expect(picker, findsOneWidget);
    expect(s.customColors!.text, isNot(Colors.white));
    expect(Palette.text, s.customColors!.text);
    expect(t.widget<ColorPickerPanel>(picker).color, Palette.text);
    final field = t.widget<TextField>(
      find.descendant(of: picker, matching: find.byType(TextField)),
    );
    field.focusNode!.unfocus();
    await t.pumpAndSettle();
    expect(field.controller!.text, s.customColors!.toJson()['text']!.substring(1));
    final saved = s.customColors!.toJson();
    await t.tapAt(const Offset(40, 40));
    await t.pumpAndSettle();
    await tap(t, card('midnight'));
    expect(Palette.current.id, 'midnight');
    await tap(t, card('custom'));
    expect(Palette.current.colors.toJson(), saved);
    await t.pump(const Duration(seconds: 1));
    expect((await store.load()).customColors!.toJson(), saved);
    await unmountImageUi(t);
  });

  testWidgets('中等窗口四列，打开的下拉菜单跟随主题更新', (t) async {
    final settings = AppSettings(language: AppLanguage.simplified, welcomeCompleted: true);
    await start(t, settings, size: const Size(870, 750));
    await tap(t, nav(tr.settings));
    await tap(t, find.text(tr.interface));
    expect(t.getTopLeft(card('dark')).dy, t.getTopLeft(card('midnight')).dy);
    expect(t.getTopLeft(card('terminal')).dy, greaterThan(t.getTopLeft(card('dark')).dy));
    await tap(t, find.byKey(const ValueKey('app-language')));
    final menu = find.byType(PopupMenuItem<AppLanguage>);
    final label = find.descendant(of: menu, matching: find.text(AppLanguage.english.nativeName!));
    expect(t.widget<Text>(label).style!.color, Palette.text);
    settings.theme = 'light';
    t.widget<SettingsPage>(find.byType(SettingsPage)).onThemeChanged!();
    await t.pumpAndSettle();
    expect(t.widget<Text>(label).style!.color, themes['light']!.colors.text);
    expect(Theme.of(t.element(label)).brightness, Brightness.light);
    await unmountImageUi(t);
  });

  testWidgets('浅色欢迎页首帧及手机三列主题卡片', (t) async {
    final s = AppSettings(language: AppLanguage.simplified, theme: 'sand');
    await start(t, s, size: const Size(360, 740));
    expect(Theme.of(t.element(find.byType(WelcomePage))).brightness, Brightness.light);
    await unmountImageUi(t);
    s.welcomeCompleted = true;
    await start(t, s, size: const Size(360, 740));
    await tap(t, find.byTooltip(tr.menu).first);
    await tap(t, find.text(tr.appSettings).first);
    await tap(t, find.text(tr.interface));
    expect(t.getTopLeft(card('dark')).dy, t.getTopLeft(card('slate')).dy);
    expect(t.getTopLeft(card('midnight')).dy, greaterThan(t.getTopLeft(card('slate')).dy));
    await tap(t, card('custom'));
    expect(find.text(tr.themeAccent), findsOneWidget);
    await unmountImageUi(t);
  });
}

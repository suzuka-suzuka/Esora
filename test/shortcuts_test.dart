import 'dart:convert';

import 'package:esora/api/generation.dart';
import 'package:esora/api/nai_client.dart';
import 'package:esora/app/app.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/canvas_editor.dart';
import 'package:esora/features/generate/compare_view.dart';
import 'package:esora/features/generate/director_page.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/generate_page.dart';
import 'package:esora/features/generate/prompt_field.dart';
import 'package:esora/features/settings/settings_page.dart';
import 'package:esora/features/settings/shortcuts.dart';
import 'package:esora/l10n/language.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'image_ops_test.dart' show solidPng;
import 'support/test_stores.dart';
import 'support/widget_io.dart';

void main() {
  const left = LogicalKeyboardKey.arrowLeft;
  const right = LogicalKeyboardKey.arrowRight;
  const up = LogicalKeyboardKey.arrowUp;
  const down = LogicalKeyboardKey.arrowDown;
  const ctrl = LogicalKeyboardKey.controlLeft;
  const enter = LogicalKeyboardKey.enter;

  final requests = <Map<String, dynamic>>[];

  Future<GenerateController> start(WidgetTester t) async {
    t.view.physicalSize = const Size(1600, 1150);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    requests.clear();
    final c = GenerateController(
      settings: AppSettings(
        baseUrl: 'example.org',
        apiKey: 'test',
        tagSuggestions: false,
        simpleOutputViewer: true,
      ),
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
      clientFactory: (s) => NaiClient(
        baseUrl: s.baseUrl,
        apiKey: s.apiKey,
        httpClient: MockClient((request) async {
          if (request.url.path == '/ai/augment-image') {
            requests.add(jsonDecode(request.body) as Map<String, dynamic>);
          }
          return http.Response('{}', 400);
        }),
      ),
    );
    addTearDown(c.dispose);
    final bytes = (await t.runAsync(() => solidPng(64, 96)))!;
    for (var i = 0; i < 3; i++) {
      c.history.add(HistoryEntry(params: GenerationParams(), seed: i, batchSize: 1, bytes: bytes));
    }
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: GeneratePage(
          settings: c.settings,
          settingsStore: c.settingsStore,
          imageStore: c.imageStore,
          controller: c,
        ),
      ),
    );
    await t.pumpAndSettle();
    return c;
  }

  final prompt = find
      .descendant(of: find.byType(PromptField), matching: find.byType(TextField))
      .first;

  testWidgets('生成页按历史顺序换图，输入框、滑块、菜单、位置编辑和钉图板不抢键，对比只走一步', (t) async {
    final c = await start(t);
    final [a, b, d] = c.history;
    Future<void> arrow(LogicalKeyboardKey key, HistoryEntry? expected) async {
      await t.sendKeyEvent(key);
      await t.pump();
      expect(
        c.selected,
        expected,
        reason: '$key → ${c.selected?.seed} (焦点 ${FocusManager.instance.primaryFocus})',
      );
    }

    await arrow(left, null);
    await arrow(right, a);
    await arrow(down, b);
    await arrow(right, d);
    await arrow(down, d);
    await arrow(up, b);
    await arrow(left, a);
    await t.sendKeyDownEvent(ctrl);
    await arrow(right, a);
    await t.sendKeyUpEvent(ctrl);
    await t.enterText(prompt, 'blue');
    await arrow(left, a);
    await arrow(down, a);
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    await t.tap(find.byTooltip(tr.expand));
    await t.pumpAndSettle();
    final slider = find.byType(Slider).first;
    t
        .widget<FocusableActionDetector>(
          find.descendant(of: slider, matching: find.byType(FocusableActionDetector)).first,
        )
        .focusNode!
        .requestFocus();
    await t.pump();
    await arrow(right, a);
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();

    await t.tap(find.byTooltip(tr.displaySettings));
    await t.pumpAndSettle();
    expect(find.text(tr.enlargeSmallImages), findsOneWidget);
    await arrow(down, a);
    await t.tapAt(const Offset(10, 10));
    await t.pumpAndSettle();
    await arrow(down, b);
    c.addCharacter(CharacterGender.female);
    c.setEditingPositions(true);
    await t.pump();
    await arrow(right, b);
    c.setEditingPositions(false);
    c.togglePin(a);
    c.showPinBoard(true);
    await t.pumpAndSettle();
    await arrow(right, b);
    expect(c.viewingPins, isTrue);
    c.select(a);
    c.toggleCompare();
    await t.pumpAndSettle();
    await arrow(right, b);
    final compare = t
        .widget<Focus>(
          find.descendant(of: find.byType(CompareView), matching: find.byType(Focus)).first,
        )
        .focusNode!;
    compare.requestFocus();
    await t.pump();
    expect(compare.hasPrimaryFocus, isTrue);
    await arrow(left, a);
    await t.pumpWidget(const SizedBox.shrink());
    await c.flush();
  });

  testWidgets('导演页换图，提示词内 Ctrl+Enter 只执行一次，忙碌、菜单和对话框内不执行', (t) async {
    final c = await start(t);
    final [a, b, _] = c.history;
    c.select(a);
    c.setDirectorTool(DirectorTool.emotion);
    await t.runAsync(() => c.addDirectorInput(a.bytes!, name: 'input.png'));
    openDirectorPage(t.element(find.byType(GeneratePage)), c);
    await t.pumpAndSettle();
    await t.sendKeyEvent(right);
    await t.pump();
    expect(c.selected, b);
    await t.sendKeyEvent(up);
    await t.pump();
    expect(c.selected, a);

    Future<void> blocked() async {
      await t.sendKeyDownEvent(ctrl);
      await t.sendKeyEvent(enter);
      await t.sendKeyUpEvent(ctrl);
      await t.sendKeyEvent(right);
      await t.pump();
      expect(c.selected, a);
      expect(c.busy, isFalse);
      expect(requests, isEmpty);
    }

    BuildContext director() => t.element(find.byType(DirectorPage));
    showDialog<void>(context: director(), builder: (_) => const AlertDialog());
    await t.pumpAndSettle();
    await blocked();
    Navigator.pop(director());
    await t.pumpAndSettle();
    await t.tap(find.byType(PopupMenuButton<Emotion>));
    await t.pumpAndSettle();
    await blocked();
    Navigator.pop(director());
    await t.pumpAndSettle();

    await t.enterText(prompt, 'blue sky');
    final editor = t.state<EditableTextState>(
      find.descendant(of: prompt, matching: find.byType(EditableText)),
    );
    expect(editor.showToolbar(), isTrue);
    await t.pumpAndSettle();
    await blocked();
    editor.hideToolbar();
    await t.pumpAndSettle();
    await t.sendKeyEvent(down);
    expect(c.selected, a);
    c.task = GenerationTask.generate;
    await t.sendKeyDownEvent(ctrl);
    await t.sendKeyEvent(enter);
    expect(c.task, GenerationTask.generate);
    expect(requests, isEmpty);
    c.task = null;
    c.batchIndex = 2;
    await t.sendKeyEvent(enter);
    expect(requests, isEmpty);
    c.batchIndex = null;
    await t.sendKeyDownEvent(enter);
    await pumpUntilIo(t, () => !c.busy);
    expect(requests, hasLength(1));
    expect(requests.single['req_type'], 'emotion');
    expect(requests.single['prompt'], endsWith(';;blue sky'));
    await t.sendKeyRepeatEvent(enter);
    await t.sendKeyUpEvent(enter);
    await t.sendKeyUpEvent(ctrl);
    await t.pump();
    expect(c.busy, isFalse);
    expect(requests, hasLength(1));
    expect(c.directorParams.emotionPrompt, 'blue sky');
    await t.pumpWidget(const SizedBox.shrink());
    await c.flush();
  });

  testWidgets('快捷键在关于之前，宽窗两列、窄窗一列，使用画布工具自己的键名', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1200, 750);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: SettingsPage(
            settings: AppSettings(),
            imageStore: UnusedImageStore(),
            onChanged: () => fail('快捷键页只读'),
          ),
        ),
      ),
    );
    expect(
      t.getTopLeft(find.text(tr.shortcuts)).dy,
      lessThan(t.getTopLeft(find.text(tr.about)).dy),
    );
    await t.tap(find.text(tr.shortcuts));
    await t.pumpAndSettle();
    Finder row(String text) =>
        find.descendant(of: find.byType(ShortcutList), matching: find.text(text));
    for (final title in [tr.general, tr.generate, tr.history, tr.gallery, tr.canvas, tr.pinboard]) {
      expect(row(title), findsWidgets);
    }
    expect(row(tr.runDirectorTool), findsOneWidget);
    expect(row('Enter'), findsNWidgets(3));
    expect(row('选区 / 聚焦区域'), findsOneWidget);
    for (final tool in CanvasTool.values) {
      expect(row(tool.shortcutLabel), findsOneWidget);
      expect(row(tool.key), findsWidgets);
    }
    expect(row('移动选中项'), findsNothing);
    expect(row('平移'), findsNothing);
    final first = row(tr.switchImages);
    final second = row(tr.saveImage);
    expect(t.getTopLeft(first).dy, t.getTopLeft(second).dy);
    t.view.physicalSize = const Size(800, 750);
    await t.pumpAndSettle();
    expect(t.getTopLeft(first).dx, t.getTopLeft(second).dx);
    expect(t.getTopLeft(first).dy, lessThan(t.getTopLeft(second).dy));
  });
}

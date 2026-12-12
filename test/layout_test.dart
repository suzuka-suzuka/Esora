import 'dart:convert';
import 'dart:io';

import 'package:esora/app/app.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/generate_page.dart';
import 'package:esora/features/generate/layout/layout_editor.dart';
import 'package:esora/features/generate/layout/page_layout.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('官网五套布局：能解析、通过校验、导出的 JSON 和原来一样', () {
    expect(builtInLayouts.map((l) => l.id), [
      'layout-a',
      'layout-b',
      'layout-c',
      'layout-d',
      'layout-e',
    ]);
    for (final l in builtInLayouts) {
      expect(validateLayout(l), isEmpty, reason: l.id);
      final again = PageLayout.fromJson(jsonDecode(jsonEncode(l.toJson())) as Map<String, Object?>);
      expect(jsonEncode(again.toJson()), jsonEncode(l.toJson()), reason: l.id);
    }
    final a = builtInLayout('layout-a');
    expect(a.columns.map((c) => c.runtimeType.toString()), [
      'LayoutPanel',
      'LayoutStage',
      'LayoutPanel',
    ]);
    expect(a.placedElements, containsAll(['prompt', 'generate', 'results-viewer', 'nav-menu']));
    // 布局 B 的图片区工具条：动作在右边竖着排。
    final b = barsOf(builtInLayout('layout-b'));
    expect(b['right']!.zones['center']!.first.first, 'actions.enhance');
    // 没写工具条的用官网默认。
    expect(barsOf(a)['top']!.zones['center']!.first, contains('actions.send-to-tools'));
  });

  test('顶栏：每套内置布局都有图标（取消选中）和重置按钮，布局 A 是图标、点数 … 重置、工具', () {
    for (final l in builtInLayouts) {
      expect(l.placedElements, containsAll(['nav-back', 'reset-inputs']), reason: l.id);
    }
    final bar = (builtInLayout('layout-a').columns.first as LayoutPanel).items.first as LayoutRow;
    expect(
      [for (final e in bar.items) (e as LayoutElement).id],
      ['nav-back', 'anlas-balance', 'spacer', 'reset-inputs', 'nav-menu'],
    );
  });

  test('校验：照官网的规则挑出问题', () {
    List<String> codes(PageLayout l) => validateLayout(l).map((p) => p.code).toList();

    // 图片区放进面板。
    var l = builtInLayout('layout-a');
    final stage = l.columns.whereType<LayoutStage>().first;
    final viewer = stage.items.removeAt(0);
    (l.columns.first as LayoutPanel).items.add(viewer);
    expect(codes(l), containsAll(['stage-placement', 'viewer-outside-stage']));

    // 拿掉必需的提示词。
    l = builtInLayout('layout-c');
    final json = jsonEncode(
      l.toJson(),
    ).replaceAll('{"kind":"element","id":"prompt","options":{"minLines":10,"maxLines":18}},', '');
    expect(
      codes(PageLayout.fromJson(jsonDecode(json) as Map<String, Object?>)),
      contains('required-missing'),
    );

    // 可折叠的分组没标题、滚动分组不在顶层、标签页套标签页、行里放容器。
    l = builtInLayout('layout-a');
    final panel = l.columns.first as LayoutPanel;
    panel.items.add(LayoutGroup(collapsible: true));
    expect(codes(l), contains('collapsible-needs-title'));
    l = builtInLayout('layout-a');
    (l.columns.first as LayoutPanel).items.add(LayoutGroup(items: [LayoutGroup(scroll: true)]));
    expect(codes(l), contains('scroll-top-level'));
    l = builtInLayout('layout-a');
    (l.columns.first as LayoutPanel).items.add(
      LayoutTabs(
        id: 'x',
        tabs: [
          LayoutTab(
            title: 'a',
            items: [
              LayoutTabs(
                id: 'y',
                tabs: [LayoutTab(title: 'b')],
              ),
            ],
          ),
        ],
      ),
    );
    expect(codes(l), contains('tabs-nested'));
    l = builtInLayout('layout-a');
    (l.columns.first as LayoutPanel).items.add(LayoutRow(items: [LayoutGroup()]));
    expect(codes(l), contains('row-elements-only'));
    expect(const LayoutProblem('required-missing', 'prompt').message, contains('提示词'));
  });

  testWidgets('布局编辑器：加元素、拿不掉必需的、保存成自定义布局', (tester) async {
    tester.view.physicalSize = const Size(1500, 950);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    PageLayout? saved;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () async =>
                    saved = await openLayoutEditor(context, builtInLayout('layout-a')),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('布局编辑器'), findsOneWidget);

    // 左边选「导入图片」，加到布局（布局 A 里没有它）。
    await tester.tap(find.text('导入图片').first);
    await tester.pump();
    await tester.tap(find.text('加到布局'));
    await tester.pumpAndSettle();
    expect(find.text('已放置'), findsWidgets);

    // 选中提示词：必需的，不能拿掉。
    await tester.tap(find.text('提示词').last);
    await tester.pumpAndSettle();
    expect(find.text('必需的不能拿掉'), findsOneWidget);

    await tester.tap(find.text('保存布局'));
    await tester.pumpAndSettle();
    expect(saved, isNotNull);
    expect(saved!.id, 'custom');
    expect(saved!.placedElements, contains('import-image'));
    expect(validateLayout(saved!), isEmpty);
  });

  testWidgets('布局编辑器：分屏实时预览和整页实时预览都能渲染并同步修改', (tester) async {
    tester.view.physicalSize = const Size(1500, 950);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: LayoutEditorPage(start: builtInLayout('layout-a')),
      ),
    );
    await tester.pumpAndSettle();

    // 切到分屏预览：同时看到结构编辑器和实时预览。
    await tester.tap(find.text('分屏预览'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('layout-live-preview')), findsOneWidget);
    expect(find.text('图片区预览'), findsOneWidget);

    // 加一个「导入图片」元素，实时预览里马上出现。
    await tester.tap(find.text('导入图片').first);
    await tester.pump();
    await tester.tap(find.text('加到布局'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('layout-live-preview')),
        matching: find.text('导入图片'),
      ),
      findsOneWidget,
    );

    // 切到整页预览：可以交互、点元素在属性栏选中，无异常。
    await tester.tap(find.text('整页预览'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('layout-live-preview')), findsOneWidget);
    expect(find.text('图片区预览'), findsOneWidget);
    await tester.tap(find.text('图片区预览'));
    await tester.pumpAndSettle();
    expect(find.text('编辑图片区工具条'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('生图页按设置里的布局画：布局 C 有提示词、图片、设置三个标签页', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final temp = Directory.systemTemp.createTempSync('esora_layout_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final settings = AppSettings()..imageLayoutPresetId = 'layout-c';
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: GeneratePage(
          settings: settings,
          settingsStore: SettingsStore(File('${temp.path}/s.json')),
          imageStore: ImageStore(Directory('${temp.path}/i')),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('图片'), findsOneWidget);
    // 点「设置」标签页，能看到步数；选中的标签页记在设置里。
    await tester.tap(find.text('设置'));
    await tester.pump();
    expect(find.text('步数'), findsOneWidget);
    expect(((settings.layoutOverlay['layout-c'] as Map)['tabs'] as Map)['focus-tabs'], 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:esora/app/app.dart';
import 'package:esora/app/palette.dart';
import 'package:esora/app/status_bar.dart';
import 'package:esora/app/theme.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/png_metadata.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/touch.dart';
import 'package:esora/features/gallery/gallery_controller.dart';
import 'package:esora/features/gallery/gallery_detail.dart';
import 'package:esora/features/gallery/gallery_index.dart';
import 'package:esora/features/gallery/gallery_page.dart';
import 'package:esora/features/gallery/gallery_viewer.dart';
import 'package:esora/features/gallery/thumbnails.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/photo_pager.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, PointerScrollEvent;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'image_ops_test.dart' show solidPng;
import 'support/status_bar.dart';
import 'support/test_stores.dart';
import 'support/widget_io.dart';

/// 图库的大图、几种用途和 Ctrl+C。
void main() {
  late Directory temp;
  late GenerateController c;
  late GalleryController g;
  late int generate, director, copied;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('esora_viewer_');
    generate = director = copied = 0;
  });
  tearDown(() {
    debugTouchOnly = null;
    debugAndroidFiles = null;
    temp.deleteSync(recursive: true);
  });

  /// 打开图库页，里面有 [count] 张大小不同的图，1.png 最新、排最前。
  Future<void> start(
    WidgetTester t, {
    bool touch = false,
    int count = 3,
    List<(int, int)> sizes = const [],
    bool withParams = false,
    bool jpeg = false,
    double top = 0,
    double statusBar = 0,
  }) async {
    debugTouchOnly = debugAndroidFiles = touch;
    t.view
      ..physicalSize = touch ? const Size(360, 740) : const Size(1400, 900)
      ..padding = FakeViewPadding(top: statusBar)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    const channel = MethodChannel('pasteboard');
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'writeImage') copied++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final root = Directory('${temp.path}/images')..createSync();
    await t.runAsync(() async {
      for (var i = 1; i <= count; i++) {
        final (width, height) = i <= sizes.length ? sizes[i - 1] : (60 + i, 90);
        var bytes = jpeg
            ? img.encodeJpg(img.Image(width: 100, height: 52))
            : await solidPng(width, height);
        if (withParams) {
          bytes = writePngText(bytes, {
            'Software': 'NovelAI',
            'Source': 'NovelAI Diffusion V5 81E2A1BD',
            'Comment': jsonEncode({'prompt': 'stars, ' * 60, 'seed': i, 'steps': 23}),
          });
        }
        File('${root.path}/$i.${jpeg ? 'jpg' : 'png'}')
          ..writeAsBytesSync(bytes)
          ..setLastModifiedSync(DateTime(2026, 12, 1, 8, 30 - i));
      }
    });
    final settings = AppSettings();
    final images = ImageStore(root);
    c = GenerateController(
      settings: settings,
      settingsStore: MemorySettingsStore(),
      imageStore: images,
    );
    g = GalleryController(
      settings: settings,
      imageStore: images,
      recycle: (paths) async {
        for (final p in paths) {
          File(p).deleteSync();
        }
        return const [];
      },
    );
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (_, child) => Padding(
          padding: EdgeInsets.only(top: top),
          child: StatusBarSpace(child: child!),
        ),
        home: StatusBarSpace.page(
          color: Palette.panel,
          child: Scaffold(
            body: GalleryPage(
              gallery: g,
              controller: c,
              onOpenGenerate: () => generate++,
              onOpenDirector: () => director++,
            ),
          ),
        ),
      ),
    );
    await pumpUntilIo(t, () => g.loaded);
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 12; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Finder thumb(int i) => find.byKey(ValueKey(g.visible[i].path));
  final viewer = find.byType(GalleryViewer);
  final pager = find.byType(PhotoPager);

  Future<void> open(WidgetTester t, int i) async {
    await t.tap(thumb(i));
    if (!touchOnly) {
      await t.pump(const Duration(milliseconds: 60));
      await t.tap(thumb(i));
    }
    await settle(t);
    expect(viewer, findsOneWidget);
  }

  Future<void> swipe(WidgetTester t, Offset by) async {
    await t.timedDrag(pager, by, const Duration(milliseconds: 200));
    await settle(t);
  }

  Future<void> doubleTap(WidgetTester t, {Offset? at}) async {
    final point = at ?? t.getCenter(pager);
    await t.tapAt(point);
    await t.pump(const Duration(milliseconds: 60));
    await t.tapAt(point);
    await settle(t);
  }

  Future<void> delete(WidgetTester t) async {
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await settle(t);
    await t.tap(find.widgetWithText(FilledButton, '移到回收站'));
    await settle(t);
    await pumpUntilIo(t, () => !g.loading);
  }

  Future<void> copy(WidgetTester t) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyC);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
  }

  Future<void> finish(WidgetTester t) async {
    await t.pump(const Duration(seconds: 5));
    await unmountImageUi(t);
    g.dispose();
    c.dispose();
  }

  /// 按钮收起来以后还在原处，只是看不见、点不到。
  Finder inViewer(Finder f) => find.descendant(of: viewer, matching: f);
  final details = inViewer(find.byType(GalleryItemDetail));
  Finder photo(int i) =>
      inViewer(find.byWidgetPredicate((w) => w is Hero && w.tag == galleryHeroTag(g.visible[i])));
  bool seen(Finder f) => inViewer(f).hitTestable().evaluate().isNotEmpty;
  bool controls(WidgetTester t) => seen(find.byIcon(Icons.delete_outline));

  testWidgets('手机看大图：左右滑换图，点一下收起按钮，往下拖关掉', (t) async {
    await start(t, touch: true);
    await open(t, 1);
    expect(find.text('2 / 3'), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right), findsNothing, reason: '手机上滑动换图');

    // 图跟着手指走，旁边那张跟着进来。
    final gesture = await t.startGesture(t.getCenter(pager));
    await gesture.moveBy(const Offset(-30, 0));
    await gesture.moveBy(const Offset(-100, 0));
    await t.pump();
    expect(find.text('2 / 3'), findsOneWidget);
    await gesture.moveBy(const Offset(-60, 0));
    await gesture.up();
    await settle(t);
    expect(find.text('3 / 3'), findsOneWidget);
    expect(g.focused!.name, '3.png');

    await swipe(t, const Offset(-200, 0));
    expect(find.text('3 / 3'), findsOneWidget, reason: '最后一张再滑弹回来');
    await swipe(t, const Offset(200, 0));
    expect(find.text('2 / 3'), findsOneWidget);
    // 只滑一点点又停住，留在原来那张。
    final small = await t.startGesture(t.getCenter(pager));
    await small.moveBy(const Offset(-70, 0));
    await t.pump(const Duration(milliseconds: 300));
    await small.moveBy(const Offset(-1, 0), timeStamp: const Duration(seconds: 1));
    await small.up(timeStamp: const Duration(seconds: 2));
    await settle(t);
    expect(find.text('2 / 3'), findsOneWidget);

    expect(controls(t), isTrue);
    await t.tap(pager);
    await settle(t);
    expect(controls(t), isFalse);
    await t.tap(pager);
    await settle(t);
    expect(controls(t), isTrue);

    await swipe(t, const Offset(0, 60));
    await settle(t);
    expect(viewer, findsOneWidget, reason: '拖得不够远，弹回去');
    await swipe(t, const Offset(0, 300));
    expect(viewer, findsNothing);
    await finish(t);
  });

  testWidgets('手机看大图：往上拖看参数，点图或返回先收参数；双击放大后不翻页', (t) async {
    await start(t, touch: true, sizes: [(900, 1350)]);
    await open(t, 0);
    // 操作条只有图标：用图、收藏、分享、删除。复制图片在参数里。
    for (final name in ['用图', '收藏', '分享']) {
      expect(find.byTooltip(name).hitTestable(), findsOneWidget);
      expect(find.text(name), findsNothing);
    }
    expect(find.text('复制图片'), findsNothing);
    await swipe(t, const Offset(0, -120));
    expect(find.text('另存无参数副本'), findsOneWidget);
    expect(seen(find.byIcon(Icons.arrow_back)), isFalse);
    expect(controls(t), isFalse);
    expect(find.text('复制图片'), findsOneWidget);
    expect(find.text('用作基础图'), findsNothing, reason: '用途在操作条的「用图」里');
    await t.tapAt(const Offset(180, 200));
    await settle(t);
    expect(find.text('另存无参数副本'), findsNothing);
    expect(seen(find.byIcon(Icons.arrow_back)), isTrue);
    expect(controls(t), isTrue);
    await t.tap(find.byTooltip('显示参数'));
    await settle(t);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.text('另存无参数副本'), findsNothing);
    expect(viewer, findsOneWidget);

    // 开着参数时往下拖图，先收参数，图弹回原位。
    final before = t.getRect(photo(0));
    await t.tap(find.byTooltip('显示参数'));
    await settle(t);
    expect(inViewer(find.text('1.png')), findsOneWidget, reason: '文件名只出现在参数栏');
    expect(find.descendant(of: details, matching: find.text('1.png')), findsOneWidget);
    expect(find.byTooltip('收起参数').hitTestable(), findsOneWidget);
    expect(find.byTooltip('显示参数'), findsNothing);
    await t.timedDragFrom(
      const Offset(180, 120),
      const Offset(0, 200),
      const Duration(milliseconds: 200),
    );
    await settle(t);
    expect(find.text('另存无参数副本'), findsNothing);
    expect(viewer, findsOneWidget);
    expect(t.getRect(photo(0)), before);
    expect(c.settings.showGalleryInfo, isTrue, reason: '收起手机参数栏不会改动宽窗口偏好');

    double scale() => t.state<PhotoPagerState>(pager).scale;
    await doubleTap(t);
    expect(scale(), 2.5);
    expect(t.getSize(inViewer(find.byType(Hero)).first), const Size(900, 1350));
    expect(controls(t), isTrue, reason: '双击不算单击');
    await swipe(t, const Offset(-100, 0));
    await swipe(t, const Offset(0, 250));
    expect(find.text('1 / 3'), findsOneWidget);
    await doubleTap(t);
    expect(scale(), 1);

    // 两根手指是缩放，松开一根也不翻页。
    final center = t.getCenter(pager);
    final a = await t.startGesture(center - const Offset(40, 0), pointer: 7);
    final b = await t.startGesture(center + const Offset(40, 0), pointer: 8);
    await a.moveBy(const Offset(-30, 0));
    await b.moveBy(const Offset(30, 0));
    await a.moveBy(const Offset(-30, 0));
    await b.moveBy(const Offset(30, 0));
    expect(scale(), greaterThan(1.3));
    await b.up();
    await a.moveBy(const Offset(-120, 0));
    await a.up();
    await settle(t);
    expect(find.text('1 / 3'), findsOneWidget);
    // 「用图」点开是四种用途，选了就过去。
    await t.tap(find.byTooltip('用图'));
    await settle(t);
    for (final label in ['用作基础图', 'Vibe 迁移', '精准参考']) {
      expect(find.text(label), findsOneWidget);
    }
    await t.binding.handlePopRoute();
    await settle(t);
    expect(viewer, findsOneWidget);
    expect(controls(t), isTrue);
    await t.tap(find.byTooltip('用图'));
    await settle(t);
    await t.tap(find.text('导演工具'));
    await pumpUntilIo(t, () => director == 1);
    await settle(t);
    expect(viewer, findsNothing);
    await finish(t);
  });

  testWidgets('手机看大图：竖图、横图、长图、方图不缩小，切图时两张图都紧贴参数', (t) async {
    const sizes = [(60, 90), (100, 50), (10, 100), (60, 60)];
    const fitted = [Size(360, 540), Size(360, 180), Size(74, 740), Size(360, 360)];
    await start(t, touch: true, count: sizes.length, sizes: sizes);
    await open(t, 0);
    for (var i = 0; i < sizes.length; i++) {
      final before = t.getRect(photo(i));
      expect(before.size, fitted[i]);
      expect(before.center, const Offset(180, 370));
      await t.sendKeyEvent(LogicalKeyboardKey.keyI);
      await settle(t);
      expect(t.getRect(details), rectMoreOrLessEquals(const Rect.fromLTWH(0, 333, 360, 407)));
      expect(t.getSize(photo(i)), before.size);
      expect(t.getBottomLeft(photo(i)).dy, closeTo(333, 0.001));
      if (i + 1 < sizes.length) {
        final drag = await t.startGesture(const Offset(280, 210));
        await drag.moveBy(const Offset(-30, 0));
        await drag.moveBy(const Offset(-210, 0));
        await t.pump();
        expect(t.getBottomLeft(photo(i)).dy, closeTo(333, 0.001));
        final next = t.getRect(photo(i + 1));
        expect(next.left, inExclusiveRange(0, 360));
        expect(next.size, fitted[i + 1]);
        expect(next.bottom, closeTo(333, 0.001));
        await drag.up();
        await settle(t);
        expect(g.focused!.name, '${i + 2}.png');
        expect(find.descendant(of: details, matching: find.text(g.focused!.name)), findsOneWidget);
        expect(t.getBottomLeft(photo(i + 1)).dy, closeTo(t.getTopLeft(details).dy, 0.001));
      }
      await t.tap(find.byTooltip('收起参数'));
      await settle(t);
      expect(details, findsNothing);
    }
    await finish(t);
  });

  testWidgets('手机看大图：上面有状态栏时图片底边仍然紧贴参数', (t) async {
    await start(t, touch: true, top: 40);
    await open(t, 0);
    await swipe(t, const Offset(0, -120));
    // 状态栏下面高 700，参数从它的 45% 处开始。
    expect(t.getRect(details), rectMoreOrLessEquals(const Rect.fromLTWH(0, 355, 360, 385)));
    expect(t.getBottomLeft(photo(0)).dy, closeTo(355, 0.001));
    await finish(t);
  });

  testWidgets('手机看大图：全程藏起状态栏，图占满屏幕，关掉才放回来，后面的图库不动', (t) async {
    await start(t, touch: true, statusBar: 40, sizes: [(60, 200)]);
    final hidden = mockStatusBar(t);
    final page = find.byType(GalleryPage);
    const behind = Rect.fromLTWH(0, 40, 360, 700);
    expect(t.getRect(page), behind);
    final small = t.getRect(thumb(0));

    await t.tap(thumb(0));
    await t.pump();
    expect(hidden, [true]);
    // 刚打开和系统报告状态栏没了以后，后面的图库都在原处。
    expect(t.getRect(page), behind);
    await settle(t);
    expect(t.getRect(page), behind);
    expect(t.getRect(pager), const Rect.fromLTWH(0, 0, 360, 740));
    expect(t.getRect(photo(0)), rectMoreOrLessEquals(const Rect.fromLTWH(69, 0, 222, 740)));
    expect(
      t.getTopLeft(inViewer(find.byIcon(Icons.arrow_back))).dy,
      greaterThanOrEqualTo(46),
      reason: '按钮让开摄像头',
    );

    await swipe(t, const Offset(0, -120));
    expect(t.getTopLeft(details).dy, closeTo(333, 0.001));
    expect(t.getBottomLeft(photo(0)).dy, closeTo(333, 0.001));
    await t.tapAt(const Offset(180, 200));
    await settle(t);
    expect(details, findsNothing);
    expect(hidden, [true], reason: '开合参数不碰状态栏');

    // 横过来参数在右边，标题也让开上面。
    t.view.physicalSize = const Size(740, 360);
    t.view.padding = const FakeViewPadding(top: 24);
    await settle(t);
    await t.tap(find.byTooltip('显示参数'));
    await settle(t);
    expect(t.getRect(details), const Rect.fromLTWH(400, 24, 340, 336));
    t.view.physicalSize = const Size(360, 740);
    t.view.padding = FakeViewPadding.zero;
    await settle(t);
    await t.tapAt(const Offset(180, 200));
    await settle(t);
    expect(hidden, [true]);

    // 往下拖关掉，退场动画走的时候状态栏已经回来，图落回缩略图上。
    final drag = await t.startGesture(t.getCenter(pager));
    for (var i = 0; i < 10; i++) {
      await drag.moveBy(const Offset(0, 20));
    }
    await drag.up();
    await t.pump();
    await t.pump();
    expect(viewer, findsOneWidget);
    expect(hidden, [true, false]);
    await settle(t);
    expect(viewer, findsNothing);
    expect(t.getRect(page), behind);
    expect(t.getRect(thumb(0)), small);
    await finish(t);
  });

  testWidgets('手机看大图：上下拖动紧跟手指，短拖回弹，轻甩展开，动画中可以接着拖', (t) async {
    await start(t, touch: true, count: 1, sizes: [(60, 90)]);
    await open(t, 0);
    final image = find.descendant(of: photo(0), matching: find.byType(RawImage));
    final thumb = find.descendant(of: photo(0), matching: find.byType(ThumbImage));
    await pumpUntilIo(t, () => thumb.evaluate().isEmpty);
    final decoded = t.widget<RawImage>(image).image;
    expect(decoded, isNotNull);
    final original = t.widget<Hero>(photo(0));
    final before = t.getRect(photo(0));
    void check(double bottom) {
      expect(t.getSize(photo(0)), before.size);
      expect(t.getBottomLeft(photo(0)).dy, closeTo(bottom, 0.001));
      expect(t.getTopLeft(details).dy, closeTo(bottom, 0.001));
    }

    final small = await t.startGesture(const Offset(180, 600));
    await small.moveBy(const Offset(0, -10));
    await t.pump();
    check(before.bottom - 10);
    final list = find.descendant(of: details, matching: find.byType(ListView));
    final content = t.widget<ListView>(list);
    await small.moveBy(const Offset(0, -10));
    await small.moveBy(const Offset(0, -20));
    await t.pump();
    check(before.bottom - 40);
    expect(t.widget<ListView>(list), same(content));
    double opacity(Finder child) =>
        t.widget<Opacity>(find.ancestor(of: child, matching: find.byType(Opacity)).first).opacity;
    final fade = 3 * 40 / (before.bottom - 333);
    expect(opacity(details), closeTo(fade, 0.001));
    expect(opacity(inViewer(find.byIcon(Icons.arrow_back))), closeTo(1 - fade, 0.001));
    expect(opacity(inViewer(find.byIcon(Icons.delete_outline))), closeTo(1 - fade, 0.001));
    await small.moveBy(const Offset(0, 1), timeStamp: const Duration(milliseconds: 300));
    await small.up(timeStamp: const Duration(milliseconds: 320));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(t.getRect(photo(0)), before);
    expect(details, findsNothing);

    await t.timedDragFrom(
      const Offset(180, 600),
      const Offset(0, -40),
      const Duration(milliseconds: 60),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    final moving = t.getBottomLeft(photo(0)).dy;
    expect(moving, inExclusiveRange(333, before.bottom - 40));
    check(moving);
    expect(opacity(details), 1);
    expect(t.widget<Hero>(photo(0)), same(original));
    final caught = await t.startGesture(const Offset(180, 150));
    await caught.moveBy(const Offset(0, 35));
    await t.pump();
    check(moving + 35);
    await caught.up();
    await settle(t);
    check(333);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    final closing = t.getBottomLeft(photo(0)).dy;
    final reverse = await t.startGesture(const Offset(180, 150));
    await reverse.moveBy(const Offset(0, -25));
    await t.pump();
    check(closing - 25);
    await reverse.up();
    await settle(t);
    expect(details, findsNothing);
    expect(t.getRect(photo(0)), before);
    expect(t.widget<RawImage>(image).image, same(decoded));
    await finish(t);
  });

  testWidgets('手机看大图：参数滚回顶部的这次拖动不收起，再往下拖才跟着图一起收起', (t) async {
    await start(t, touch: true, count: 1, withParams: true);
    await open(t, 0);
    await swipe(t, const Offset(0, -120));
    final list = find.descendant(of: details, matching: find.byType(ListView));
    final scroll = t.widget<ListView>(list).controller!;
    await t.dragFrom(const Offset(8, 590), const Offset(0, -100));
    await settle(t);
    expect(scroll.offset, greaterThan(40));
    final back = await t.startGesture(const Offset(8, 450));
    await back.moveBy(const Offset(0, 30));
    await back.moveBy(Offset(0, scroll.offset + 80));
    await t.pump();
    expect(scroll.offset, 0);
    await back.moveBy(const Offset(0, 100));
    await back.up();
    await settle(t);
    expect(t.getTopLeft(details).dy, closeTo(333, 0.001));
    final down = await t.startGesture(const Offset(8, 450));
    await down.moveBy(const Offset(0, 30));
    await down.moveBy(const Offset(0, 60));
    await t.pump();
    expect(t.getTopLeft(details).dy, closeTo(423, 0.001));
    expect(t.getBottomLeft(photo(0)).dy, closeTo(423, 0.001));
    await down.up();
    await settle(t);
    expect(details, findsNothing);
    expect(viewer, findsOneWidget);
    await finish(t);
  });

  testWidgets('手机看大图：慢拖超过 50 才展开，甩动以松手方向为准', (t) async {
    await start(t, touch: true, count: 1);
    await open(t, 0);
    const startAt = Offset(180, 510);
    final reverse = await t.startGesture(startAt);
    await reverse.moveBy(const Offset(0, -120));
    for (var i = 1; i <= 4; i++) {
      await reverse.moveBy(const Offset(0, 10), timeStamp: Duration(milliseconds: 200 + i * 10));
    }
    await reverse.up(timeStamp: const Duration(milliseconds: 245));
    await settle(t);
    expect(details, findsNothing, reason: '总共向上 80，松手前快速往下甩');
    for (final distance in [50.0, 51.0]) {
      await t.timedDragFrom(startAt, Offset(0, -distance), const Duration(milliseconds: 400));
      await settle(t);
      expect(details, distance > 50 ? findsOneWidget : findsNothing);
    }
    const point = Offset(180, 180);
    await t.timedDragFrom(point, const Offset(0, 40), const Duration(milliseconds: 400));
    await settle(t);
    expect(t.getTopLeft(details).dy, closeTo(333, 0.001));
    await t.timedDragFrom(point, const Offset(0, 40), const Duration(milliseconds: 60));
    await settle(t);
    expect(details, findsNothing);
    expect(viewer, findsOneWidget);
    await finish(t);
  });

  testWidgets('手机看大图：放大的图打开参数后归位，双指、滚轮和双击都不能放大', (t) async {
    await start(t, touch: true, count: 1, sizes: [(900, 1350)]);
    await open(t, 0);
    double scale() => t.state<PhotoPagerState>(pager).scale;
    await doubleTap(t);
    expect(scale(), 2.5);
    await t.tap(find.byTooltip('显示参数'));
    await settle(t);
    expect(scale(), 1);
    expect(t.getRect(photo(0)), rectMoreOrLessEquals(const Rect.fromLTWH(0, -207, 360, 540)));
    const point = Offset(180, 180);
    await t.sendEventToBinding(
      const PointerScrollEvent(position: point, scrollDelta: Offset(0, -600)),
    );
    await t.pump();
    expect(scale(), 1);
    final a = await t.startGesture(const Offset(140, 180));
    final b = await t.startGesture(const Offset(220, 180));
    await a.moveBy(const Offset(-50, 0));
    await b.moveBy(const Offset(50, 0));
    await a.up();
    await b.up();
    await settle(t);
    expect(scale(), 1);
    expect(t.getTopLeft(details).dy, closeTo(333, 0.001));
    await doubleTap(t, at: point);
    expect(scale(), 1);
    expect(viewer, findsOneWidget);
    await finish(t);
  });

  testWidgets('减少动画时手机参数立即开合，宽度到 640 时参数在右边，图片留出位置', (t) async {
    await start(t, touch: true, count: 1, sizes: [(60, 90)]);
    c.settings.reducedMotion = true;
    await open(t, 0);
    await t.sendKeyEvent(LogicalKeyboardKey.keyI);
    await t.pump();
    expect(t.getBottomLeft(photo(0)).dy, closeTo(333, 0.001));
    expect(t.getTopLeft(details).dy, closeTo(333, 0.001));
    await t.sendKeyEvent(LogicalKeyboardKey.keyI);
    await t.pump();
    expect(details, findsNothing);
    expect(t.getCenter(photo(0)), const Offset(180, 370));
    t.view.physicalSize = const Size(640, 740);
    await settle(t);
    await swipe(t, const Offset(0, -150));
    expect(details, findsNothing);
    await t.tap(find.byTooltip('显示参数'));
    await settle(t);
    expect(t.getRect(details), const Rect.fromLTWH(300, 0, 340, 740));
    expect(t.getSize(photo(0)), const Size(300, 450));
    expect(t.getCenter(photo(0)), const Offset(150, 370));
    expect(controls(t), isTrue);
    expect(seen(find.byIcon(Icons.arrow_back)), isTrue);
    await t.sendEventToBinding(
      const PointerScrollEvent(position: Offset(150, 370), scrollDelta: Offset(0, -600)),
    );
    await t.pump();
    expect(t.state<PhotoPagerState>(pager).scale, greaterThan(1));
    t.view.physicalSize = const Size(639, 740);
    await settle(t);
    expect(t.state<PhotoPagerState>(pager).scale, 1);
    expect(t.getBottomLeft(photo(0)).dy, closeTo(333, 0.001));
    expect(t.getTopLeft(details).dy, closeTo(333, 0.001));
    t.view.physicalSize = const Size(640, 740);
    await settle(t);
    expect(t.getRect(details), const Rect.fromLTWH(300, 0, 340, 740));
    await t.tap(inViewer(find.byTooltip('收起参数')));
    await settle(t);
    expect(c.settings.showGalleryInfo, isFalse);
    await finish(t);
  });

  testWidgets('手机开着参数时删图后接着看下一张，复用参数后退出大图', (t) async {
    await start(t, touch: true, count: 2, withParams: true);
    await open(t, 0);
    await swipe(t, const Offset(0, -120));
    await delete(t);
    expect(g.focused!.name, '2.png');
    expect(t.getTopLeft(details).dy, closeTo(333, 0.001));
    expect(t.getBottomLeft(photo(0)).dy, closeTo(333, 0.001));
    await t.scrollUntilVisible(
      find.text('复用参数'),
      200,
      scrollable: find.descendant(of: details, matching: find.byType(Scrollable)).first,
    );
    await t.pump();
    await t.tap(find.text('复用参数'));
    final apply = find.text('导入参数');
    await pumpUntilIo(t, () => apply.evaluate().isNotEmpty);
    await settle(t);
    await t.ensureVisible(apply);
    await t.pump();
    await t.tap(apply);
    await settle(t);
    expect(generate, 1);
    expect(viewer, findsNothing);
    await finish(t);
  });

  testWidgets('电脑看大图：按键滑到下一张时始终适应窗口，删掉后接着看旁边那张', (t) async {
    await start(t);
    await open(t, 1);
    double scale() => t.state<PhotoPagerState>(pager).scale;
    expect(find.text('另存无参数副本'), findsWidgets, reason: '宽窗口参数栏默认开着');
    final panel = inViewer(find.text('另存无参数副本'));
    expect(inViewer(find.text('2.png')), findsOneWidget);
    // 关掉的途中参数栏已经拿走，不和图库右侧的叠在一起。
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(viewer, findsOneWidget);
    expect(panel, findsNothing);
    final pages = find.descendant(of: pager, matching: find.byType(Stack)).first;
    expect(t.getRect(pages), const Rect.fromLTWH(0, 0, 1400 - 340, 900), reason: '旁边那张不露出来');
    await settle(t);
    expect(viewer, findsNothing);
    await open(t, 1);
    expect(panel, findsOneWidget);

    // 旁边那张早就解好了，滑进来时就是清楚的，不退回缩略图。
    final next = find.descendant(
      of: pager,
      matching: find.byKey(ValueKey<Object>(galleryPathKey(g.visible[2].path))),
    );
    final blurry = find.descendant(of: next, matching: find.byType(ThumbImage));
    await pumpUntilIo(t, () => blurry.evaluate().isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    await t.pump(const Duration(milliseconds: 40));
    expect(next, findsOneWidget);
    expect(blurry, findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(t);
    expect(find.text('2 / 3'), findsOneWidget);

    // 连着按得跟上，不等上一张停下。
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 40));
    expect(find.text('3 / 3'), findsOneWidget);
    await settle(t);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse, pointer: 9);
    await mouse.addPointer(location: const Offset(500, 450));
    await mouse.moveTo(const Offset(40, 450));
    await settle(t);
    await t.tap(find.byTooltip('上一张（←）'));
    await settle(t);
    expect(find.text('2 / 3'), findsOneWidget);

    Future<void> zoomIn() async {
      await t.sendEventToBinding(
        PointerScrollEvent(position: t.getCenter(pager), scrollDelta: const Offset(0, -600)),
      );
      await t.pump();
    }

    // 当前这张是 62 × 90 的小图，先适应窗口，双击才看到原图。
    final second = inViewer(
      find.byWidgetPredicate((w) => w is Hero && w.tag == galleryHeroTag(g.visible[1])),
    );
    expect(t.getSize(second), const Size(620, 900));
    await doubleTap(t);
    expect(t.getSize(second), const Size(62, 90));
    expect(t.getCenter(second), const Offset(530, 450));
    await doubleTap(t);
    expect(t.getSize(second), const Size(620, 900));
    await zoomIn();
    expect(scale(), greaterThan(2));
    await doubleTap(t);
    expect(scale(), 1, reason: '任意缩放后双击回到适应窗口');
    await zoomIn();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t);
    expect(scale(), 1);
    await doubleTap(t);
    expect(scale(), 0.1);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(t);
    expect(scale(), 1);

    // 只隐藏上下栏，参数仍在。
    await mouse.moveTo(const Offset(500, 400));
    await mouse.down(const Offset(500, 400));
    await mouse.up();
    await settle(t);
    expect(controls(t), isFalse);
    expect(panel, findsOneWidget);
    await mouse.removePointer();

    expect(g.focused!.name, '2.png');
    await delete(t);
    expect(g.focused!.name, '3.png');
    expect(find.text('2 / 2'), findsOneWidget);
    await delete(t);
    expect(g.focused!.name, '1.png');
    expect(find.text('1 / 1'), findsOneWidget);
    await delete(t);
    expect(viewer, findsNothing, reason: '一张都不剩就关掉');
    expect(find.byType(GalleryPage), findsOneWidget);
    await finish(t);
  });

  testWidgets('电脑看大图：鼠标靠近左右边缘才出现切图按钮，触屏和鼠标点图都切换上下栏', (t) async {
    await start(t);
    await open(t, 1);
    final parts = {
      '上': find.byIcon(Icons.arrow_back),
      '下': find.byIcon(Icons.copy_outlined),
      '左': find.byIcon(Icons.chevron_left),
      '右': find.byIcon(Icons.chevron_right),
    };
    String shown() => [
      for (final MapEntry(:key, :value) in parts.entries)
        if (seen(value)) key,
    ].join();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse, pointer: 9);
    Future<void> hover(double x, double y) async {
      await mouse.moveTo(Offset(x, y));
      await settle(t);
    }

    await mouse.addPointer(location: const Offset(500, 450));
    await hover(501, 450);
    expect(shown(), '上下左右');
    await t.pump(const Duration(seconds: 2));
    await settle(t);
    expect(shown(), '上下');
    await hover(500, 20);
    expect(shown(), '上下');
    await hover(500, 860);
    expect(shown(), '上下');
    // 点底栏按钮不会收起上下栏。
    await mouse.down(t.getCenter(inViewer(find.byIcon(Icons.copy_outlined))));
    await mouse.up();
    await settle(t);
    expect(copied, 1);
    await hover(500, 450);
    expect(shown(), '上下');
    await hover(40, 450);
    expect(shown(), '上下左');
    await hover(1020, 450);
    expect(shown(), '上下右');
    // 鼠标在参数栏上面时，左右按钮不出现。
    await hover(1200, 450);
    expect(shown(), '上下');
    await hover(500, 450);
    await mouse.down(const Offset(500, 450));
    await mouse.up();
    await settle(t);
    expect(shown(), '');
    expect(inViewer(find.text('另存无参数副本')).hitTestable(), findsOneWidget);
    // 隐藏的返回按钮不能被点到。
    await hover(30, 26);
    expect(shown(), '左');
    await mouse.down(const Offset(30, 26));
    await mouse.up();
    await settle(t);
    expect(shown(), '上下左');
    await hover(500, 450);
    await mouse.down(const Offset(500, 450));
    await mouse.up();
    await settle(t);
    expect(shown(), '');
    // Tab 走到的按钮也露出来。
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await settle(t);
    expect(shown(), isNotEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);

    // 触摸屏的电脑：参数栏不跟上下栏一起收起。
    await open(t, 1);
    await t.pump(const Duration(seconds: 2));
    await hover(500, 450);
    expect(shown(), '上下');
    Future<void> tap() async {
      await t.tapAt(const Offset(500, 450));
      await settle(t);
    }

    await tap();
    expect(shown(), '');
    expect(inViewer(find.text('另存无参数副本')), findsOneWidget);
    await tap();
    expect(shown(), '上下');
    expect(inViewer(find.text('另存无参数副本')), findsOneWidget);
    await mouse.removePointer();
    await finish(t);
  });

  testWidgets('浅色大图的参数栏自己带关闭按钮，宽窗口记住开合，窄窗口从收起开始', (t) async {
    final previous = Palette.current;
    addTearDown(() => Palette.current = previous);
    Palette.current = ThemeStyle('light');
    await start(t);
    await open(t, 1);
    final name = inViewer(find.text('2.png'));
    final info = inViewer(find.byTooltip('显示参数（I）'));
    final close = inViewer(find.byTooltip('收起参数（I）'));
    final back = inViewer(find.byTooltip('返回图库（Esc）'));
    final arrow = inViewer(find.byIcon(Icons.arrow_back));
    expect(t.widget<Icon>(arrow).color, Palette.text);
    expect(IconTheme.of(t.element(arrow)).shadows?.first.color, Palette.background);
    expect(t.widget<Icon>(inViewer(find.byIcon(Icons.copy_outlined))).color, Palette.text);
    expect(t.getCenter(back).dx, lessThan(50));
    expect(t.getCenter(name).dx, greaterThan(1060));
    expect(info, findsNothing);
    await t.tap(close);
    await settle(t);
    expect(c.settings.showGalleryInfo, isFalse);
    expect(close, findsNothing);
    expect(t.getCenter(name).dx, lessThan(1060));
    expect(t.widget<Text>(name).style?.color, Palette.text);
    expect(t.widget<Text>(name).style?.shadows?.first.color, Palette.background);
    expect(info.hitTestable(), findsOneWidget);
    await t.tap(back);
    await settle(t);
    expect(viewer, findsNothing);

    await open(t, 1);
    expect(close, findsNothing);
    await t.tap(info);
    await settle(t);
    expect(info, findsNothing);
    expect(c.settings.showGalleryInfo, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.keyI);
    await settle(t);
    expect(info.hitTestable(), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.keyI);
    await settle(t);
    expect(close.hitTestable(), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(t);
    t.view.physicalSize = const Size(860, 670);
    await settle(t);
    await open(t, 1);
    expect(info.hitTestable(), findsOneWidget);
    expect(c.settings.showGalleryInfo, isTrue);
    await finish(t);
  });

  testWidgets('JPG 没有索引尺寸也能按实际宽高铺满、双击看原始大小', (t) async {
    await start(t, count: 1, jpeg: true);
    await open(t, 0);
    final photo = inViewer(find.byType(Hero));
    await pumpUntilIo(t, () => t.getSize(photo).height < 900);
    expect(t.getSize(photo).width, 1060);
    expect(t.getSize(photo).height, closeTo(551.2, 0.001));
    await doubleTap(t);
    expect(t.getSize(photo), const Size(100, 52));
    await doubleTap(t);
    expect(t.getSize(photo).width, 1060);
    await finish(t);
  });

  testWidgets('减少动画时大图立即切换，刚打开时多点一下不会收起按钮', (t) async {
    await start(t);
    c.settings.reducedMotion = true;
    await t.tap(thumb(0));
    await t.pump(const Duration(milliseconds: 60));
    await t.tap(thumb(0));
    await t.pump();
    await t.pump();
    expect(ModalRoute.of(t.element(viewer))!.animation!.isCompleted, isTrue);
    await t.tap(pager);
    await t.pump(const Duration(milliseconds: 400));
    expect(controls(t), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    final next = inViewer(
      find.byWidgetPredicate((w) => w is Hero && w.tag == galleryHeroTag(g.visible[1])),
    );
    expect(t.getCenter(next), const Offset(530, 450));
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(pager);
    await t.pump(const Duration(milliseconds: 400));
    expect(controls(t), isFalse);
    await finish(t);
  });

  testWidgets('Ctrl+S 和底栏另存为都用正在看的这一张', (t) async {
    await start(t);
    const channel = MethodChannel('plugins.flutter.io/file_selector');
    final messenger = t.binding.defaultBinaryMessenger;
    final saved = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getSavePath') {
        saved.add((call.arguments as Map)['suggestedName'] as String);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await open(t, 1);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyS);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpUntilIo(t, () => saved.isNotEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(t);
    await t.tap(inViewer(find.byTooltip('另存为（Ctrl+S）')));
    await pumpUntilIo(t, () => saved.length == 2);
    expect(saved, ['2.png', '3.png']);
    await finish(t);
  });

  testWidgets('Ctrl+C 复制选中的那一张；选了几张、焦点在搜索框里时不接', (t) async {
    await start(t);
    await copy(t);
    expect(copied, 0, reason: '还没选');
    await t.tap(thumb(0));
    await settle(t);
    await copy(t);
    expect(copied, 1);
    expect(find.text('已复制图片'), findsOneWidget);

    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tap(thumb(1));
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
    expect(g.selection, hasLength(2));
    await copy(t);
    expect(copied, 1);

    await t.tap(thumb(2));
    await t.tap(find.byType(TextField));
    await settle(t);
    await copy(t);
    expect(copied, 1);

    // 在搜索框里用完 Ctrl+C，双击另一张图，复制的是现在看的图。
    await open(t, 1);
    expect(g.focused?.name, '2.png');
    await copy(t);
    expect(copied, 2);
    await t.tap(inViewer(find.byTooltip('复制图片（Ctrl+C）')));
    await settle(t);
    expect(copied, 3);
    await finish(t);
  });

  testWidgets('四种用途：图库详情和大图的参数栏都能用，同一张送两次导演工具只有一份', (t) async {
    await start(t);
    await t.tap(thumb(0));
    await settle(t);
    expect(find.text('局部重绘'), findsNothing);
    for (final label in ['Vibe 迁移', '精准参考', '用作基础图']) {
      final before = generate;
      await t.tap(find.text(label));
      await pumpUntilIo(t, () => generate == before + 1);
    }
    expect((c.vibes.length, c.preciseRefs.length), (1, 1));
    expect(c.baseImage!.width, 61);

    await t.tap(find.text('导演工具'));
    await pumpUntilIo(t, () => director == 1);
    expect(c.directorInputs.single.name, '1');
    await t.pump(const Duration(seconds: 1));

    await open(t, 0);
    expect(find.byTooltip('用图'), findsNothing);
    await t.tap(inViewer(find.text('导演工具')));
    await pumpUntilIo(t, () => director == 2);
    await settle(t);
    expect(c.directorInputs, hasLength(1));
    expect(viewer, findsNothing);
    expect(generate, 3);

    await open(t, 1);
    await t.tap(find.descendant(of: viewer, matching: find.text('导演工具')));
    await pumpUntilIo(t, () => director == 3);
    expect(c.directorInputs.map((i) => i.name), ['2', '1']);
    await settle(t);

    // 收藏在底栏上，大图不动。
    await open(t, 0);
    await t.tap(inViewer(find.byTooltip('收藏')).last);
    await pumpUntilIo(t, () => g.isFavorite(g.focused!));
    await settle(t);
    expect(inViewer(find.byIcon(Icons.star)), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);
    await finish(t);
  });
}

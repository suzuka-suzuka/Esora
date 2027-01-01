import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:esora/api/generation.dart';
import 'package:esora/app/app.dart';
import 'package:esora/app/esora_logo.dart';
import 'package:esora/app/startup_splash.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/image_area.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'image_ops_test.dart' show solidPng;
import 'support/test_stores.dart';
import 'support/widget_io.dart';

/// 什么时候解好由测试决定的图。
class _SlowImage extends ImageProvider<_SlowImage> {
  final done = Completer<ImageInfo>();

  @override
  Future<_SlowImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_SlowImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(done.future);
}

void main() {
  final logo = find.descendant(
    of: find.byType(StartupSplash),
    matching: find.byWidgetPredicate((w) => w is EsoraLogo && w.size == StartupSplash.logoSize),
  );

  /// 测试环境不会通知第一帧画完了，走等不到通知时的兜底。
  Future<void> firstFrame(WidgetTester tester) => tester.pump(StartupSplash.longest);

  Future<void> frames(WidgetTester tester, [int count = 6]) async {
    for (var i = 0; i < count; i++) {
      await tester.pump();
    }
  }

  /// 第一帧只有开屏页；画完以后界面才建好，从这时开始计时。
  Future<void> pumpSplash(WidgetTester tester, {Widget? child, bool reducedMotion = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, page) => StartupSplash(reducedMotion: reducedMotion, child: page!),
        home: Scaffold(body: child),
      ),
    );
    expect(logo, findsOneWidget);
    expect(find.byType(Scaffold), findsNothing);
    await firstFrame(tester);
    await frames(tester);
    expect(logo, findsOneWidget);
    expect(find.byType(Scaffold), findsOneWidget);
  }

  Future<ui.Image> pixel(WidgetTester tester) async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.white, BlendMode.src);
    return (await tester.runAsync(() => recorder.endRecording().toImage(1, 1)))!;
  }

  testWidgets('没有图要等时也留半秒，再淡出', (tester) async {
    await pumpSplash(tester);
    expect(logo, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 450));
    expect(logo, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 50));
    await frames(tester);
    await tester.pump(const Duration(milliseconds: 100));
    final fade = find.ancestor(of: logo, matching: find.byType(FadeTransition)).first;
    expect(tester.widget<FadeTransition>(fade).opacity.value, inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(logo, findsNothing);
  });

  testWidgets('图没解好就一直盖着，解好了才淡出', (tester) async {
    final slow = _SlowImage();
    await pumpSplash(tester, child: Image(image: slow));
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump(const Duration(milliseconds: 300));
    expect(logo, findsOneWidget);

    slow.done.complete(ImageInfo(image: await pixel(tester)));
    await tester.pump();
    await tester.pump();
    expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    expect(logo, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(logo, findsNothing);
  });

  testWidgets('图一直解不好，到时间也放人进去', (tester) async {
    final slow = _SlowImage();
    await pumpSplash(tester, child: Image(image: slow));
    await tester.pump(StartupSplash.longest - const Duration(milliseconds: 50));
    expect(logo, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(logo, findsNothing);
    slow.done.complete(ImageInfo(image: await pixel(tester)));
    await tester.pump();
  });

  testWidgets('减少动画时直接撤掉；盖着时点不到下面', (tester) async {
    var taps = 0;
    await pumpSplash(
      tester,
      reducedMotion: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => taps++,
        child: const SizedBox.expand(),
      ),
    );
    await tester.tapAt(const Offset(100, 100));
    expect(taps, 0);
    await tester.pump(const Duration(milliseconds: 500));
    await frames(tester);
    expect(logo, findsNothing);
    await tester.tapAt(const Offset(100, 100));
    expect(taps, 1);
  });

  testWidgets('打开程序：开屏页撤掉时画布上的图已经在了', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1400, 900);
    addTearDown(tester.view.reset);
    final temp = Directory.systemTemp.createTempSync('esora_splash_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final file = File('${temp.path}/one.png');
    file.writeAsBytesSync((await tester.runAsync(() => solidPng(64, 96)))!);
    final history = HistoryStore(File('${temp.path}/history.json'))
      ..initial = [HistoryEntry(params: GenerationParams(), seed: 1, batchSize: 1, file: file)];
    await tester.pumpWidget(
      EsoraApp(
        settings: AppSettings(
          language: AppLanguage.simplified,
          welcomeCompleted: true,
          simpleOutputViewer: true,
        ),
        settingsStore: MemorySettingsStore(),
        imageStore: ImageStore(Directory('${temp.path}/images')..createSync()),
        historyStore: history,
        splash: true,
      ),
    );
    await firstFrame(tester);
    final picture = find.descendant(
      of: find.byType(OutputImage),
      matching: find.byWidgetPredicate((w) => w is RawImage && w.image != null),
    );
    expect(logo, findsOneWidget);
    expect(picture, findsNothing);
    await pumpUntilIo(tester, () => logo.evaluate().isEmpty);
    expect(picture, findsOneWidget);
    await unmountImageUi(tester);
  });
}

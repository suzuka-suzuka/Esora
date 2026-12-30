import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:esora/api/generation.dart';
import 'package:esora/api/nai_client.dart';
import 'package:esora/app/app.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/mask_grid.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/touch.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/image_area.dart';
import 'package:esora/features/generate/output_picture.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'image_ops_test.dart' show solidPng;
import 'support/test_stores.dart';
import 'support/widget_io.dart';

class _Stream extends Fake implements NaiClient {
  final events = StreamController<StreamEvent>();

  @override
  Stream<StreamEvent> generateImageStream(Map<String, Object?> body) => events.stream;

  void send(int index, Uint8List bytes, {int step = 6, bool done = false}) =>
      events.add(StreamEvent(isFinal: done, sample: index, step: step, image: bytes));

  @override
  Future<AccountInfo> account() async => const AccountInfo(anlas: 20, tier: 1, active: true);

  @override
  void close() {}
}

class _DelayedStore extends Fake implements ImageStore {
  _DelayedStore(this.folder);
  final Directory folder;
  late final allowSave = Completer<void>();

  @override
  Future<File> save(Uint8List bytes, {required int seed, DateTime? time, String? name}) async {
    await allowSave.future;
    return File('${folder.path}/$seed.png')..writeAsBytesSync(bytes);
  }
}

void main() {
  const background = ValueKey('background');
  late Directory temp;
  late _Stream client;
  late _DelayedStore store;
  late GenerateController c;
  late Uint8List red, blue, green;
  late Future<void> run;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('esora_output_');
    store = _DelayedStore(temp);
    c = GenerateController(
      settings: AppSettings(
        baseUrl: 'relay.example',
        apiKey: 'test',
        streamPreview: true,
        params: GenerationParams(
          model: ImageModel.v45Full,
          prompt: 'rain',
          width: 256,
          height: 256,
        ),
      ),
      settingsStore: MemorySettingsStore(),
      imageStore: store,
      clientFactory: (_) => client,
    );
  });

  tearDown(() {
    temp.deleteSync(recursive: true);
  });

  Future<void> start(WidgetTester t, {bool wide = false, bool reduced = false}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(wide ? 1400 : 400, 640);
    addTearDown(t.view.reset);
    await t.runAsync(() async {
      red = await solidPng(41, 41, const Color(0xFFFF0000));
      blue = await solidPng(42, 42, const Color(0xFF0000FF));
      green = await solidPng(43, 43, const Color(0xFF00FF00));
    });
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(size: t.view.physicalSize, disableAnimations: reduced),
            child: RepaintBoundary(
              key: background,
              child: ListenableBuilder(
                listenable: c,
                builder: (_, _) => ImageArea(controller: c),
              ),
            ),
          ),
        ),
      ),
    );
    client = _Stream();
    run = c.generate();
    await pumpUntilIo(t, () => client.events.hasListener);
    await t.pump();
    await t.pump();
  }

  Future<void> finish(WidgetTester t) async {
    if (!store.allowSave.isCompleted) store.allowSave.complete();
    if (!client.events.isClosed) await client.events.close();
    await pumpUntilIo(t, () => !c.busy);
    await run;
    await unmountImageUi(t);
    await c.flush();
    c.dispose();
  }

  Finder picture(int i) => find.byType(OutputPicture).at(i);
  List<int> layers(WidgetTester t, int i) => [
    for (final raw in t.widgetList<RawImage>(
      find.descendant(of: picture(i), matching: find.byType(RawImage)),
    ))
      if (raw.image != null) raw.image!.width,
  ];
  Future<void> waitFor(WidgetTester t, int width, [int i = 0]) =>
      pumpUntilIo(t, () => layers(t, i).contains(width));

  Future<List<int>> pixels(WidgetTester t, List<Offset> points) async {
    final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(background));
    return (await t.runAsync(() async {
      final image = await boundary.toImage();
      final width = image.width;
      final data = (await image.toByteData())!;
      image.dispose();
      return [
        for (final point in points)
          data.getUint32((point.dy.floor() * width * 4) + point.dx.floor() * 4),
      ];
    }))!;
  }

  testWidgets('多图各自换帧，成图在步骤后面，线性淡出后另一张仍在更新', (t) async {
    c.params.nSamples = 2;
    await start(t, wide: true);
    expect(find.byType(OutputPicture), findsNWidgets(2));
    final rect = t.getRect(picture(0));
    expect(rect.right, lessThan(t.getRect(picture(1)).left));
    client.send(0, red);
    client.send(1, blue);
    await waitFor(t, 41);
    await waitFor(t, 42, 1);
    expect(layers(t, 0), [41]);
    expect(layers(t, 1), [42]);
    expect(find.byType(ImageFiltered), findsNWidgets(2));
    final edge = rect.centerLeft;
    final colors = await pixels(t, [edge + const Offset(2, 0), edge - const Offset(3, 0)]);
    expect(colors.first, 0xFF0000FF);
    expect(colors.last, isNot(0xFF0000FF));

    client.send(0, blue, step: 7);
    await t.pump();
    expect(layers(t, 0), [41]);
    client.send(0, green, step: 8);
    await waitFor(t, 43);
    expect(layers(t, 1), [42]);
    client.send(0, red, done: true);
    await waitFor(t, 41);
    expect(layers(t, 0), [41, 43]);
    double opacity() =>
        t.widget<Opacity>(find.descendant(of: picture(0), matching: find.byType(Opacity))).opacity;
    await t.pump(const Duration(milliseconds: 180));
    expect(opacity(), 1);
    await t.pump(const Duration(milliseconds: 270));
    expect(opacity(), closeTo(0.5, 0.06));
    client.send(1, green, step: 8);
    await t.pump(const Duration(milliseconds: 300));
    await waitFor(t, 43, 1);
    expect(layers(t, 0), [41]);
    expect(layers(t, 1), [43]);
    expect(t.getRect(picture(0)), rect);
    client.send(1, blue, done: true);
    await client.events.close();
    await t.pump();
    expect(c.history, isEmpty);
    store.allowSave.complete();
    await pumpUntilIo(t, () => !c.busy);
    await run;
    await t.pump();
    expect(t.getRect(picture(0)), rect);
    expect(layers(t, 0), [41]);
    expect(layers(t, 1), isNotEmpty);
    await finish(t);
  });

  testWidgets('同一帧开始下一批，刚生成的图随历史下移但屏幕位置和内容不变', (t) async {
    await start(t, wide: true);
    final first = find.byKey(ValueKey((c.live!.id, 0)));
    client.send(0, red);
    await waitFor(t, 41);
    final state = t.state(picture(0));
    final rect = t.getRect(first);
    client.send(0, green, done: true);
    store.allowSave.complete();
    await client.events.close();
    await run;
    client = _Stream();
    run = c.generate();
    await t.pump();
    expect(client.events.hasListener, isTrue);
    expect(find.byType(OutputPicture), findsNWidgets(2));
    expect(t.state(picture(1)), same(state));
    expect(t.getRect(first), rect);
    expect(layers(t, 0), isEmpty);
    expect(layers(t, 1), isNotEmpty);
    client.send(0, blue);
    await waitFor(t, 42);
    await waitFor(t, 43, 1);
    await t.pump(const Duration(milliseconds: 800));
    expect(layers(t, 0), [42]);
    expect(layers(t, 1), [43]);
    client.events.addError(NaiException('cancelled', interrupted: true));
    await finish(t);
    expect(c.live, isNull);
    expect(c.history.single.batch, c.selected!.batch);
  });

  testWidgets('手机双指缩放的视图在换步、成图和入库时不重建', (t) async {
    debugTouchOnly = true;
    addTearDown(() => debugTouchOnly = null);
    await start(t);
    client.send(0, red);
    await waitFor(t, 41);
    final viewer = find.byType(InteractiveViewer);
    final state = t.state(viewer);
    final center = t.getCenter(viewer);
    final a = await t.startGesture(center - const Offset(30, 0));
    final b = await t.startGesture(center + const Offset(30, 0));
    await t.pump();
    for (var i = 0; i < 5; i++) {
      await a.moveBy(const Offset(-10, 0));
      await b.moveBy(const Offset(10, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await t.pump();
    final large = t.getRect(picture(0));
    expect(large.width, greaterThan(t.getSize(viewer).width * 1.5));
    client.send(0, green, step: 7);
    await waitFor(t, 43);
    expect(t.getRect(picture(0)), large);
    client.send(0, blue, done: true);
    await client.events.close();
    store.allowSave.complete();
    await run;
    await t.pump();
    expect(t.state(viewer), same(state));
    expect(t.getRect(picture(0)), large);
    expect(layers(t, 0), isNotEmpty);
    await waitFor(t, 42);
    await finish(t);
  });

  testWidgets('对比视图首步前仍显示选图，之后只跟随当前样本，选别的图可退出跟随', (t) async {
    final bytes = (await t.runAsync(() => solidPng(60, 60)))!;
    final entry = HistoryEntry(params: c.params.copy(), bytes: bytes, seed: 4, batchSize: 1);
    c.history.add(entry);
    c.select(entry);
    c.toggleCompare();
    c.params.nSamples = 2;
    await start(t, wide: true);
    await waitFor(t, 60, 1);
    client.send(1, green);
    await t.pump();
    expect(layers(t, 1), [60]);
    client.send(0, red);
    await waitFor(t, 41, 1);
    expect(layers(t, 0), [60]);
    client.send(0, blue, done: true);
    await waitFor(t, 42, 1);
    client.send(1, green, step: 7);
    await waitFor(t, 43, 1);
    expect(layers(t, 1), [42, 43]);
    c.select(entry);
    await t.pump();
    await waitFor(t, 60, 1);
    expect(layers(t, 1), [60]);
    c.followGeneration();
    await t.pump();
    await waitFor(t, 43, 1);
    client.send(1, green, done: true);
    await finish(t);
    expect(c.selected, c.history.first);
  });

  for (final slow in [true, false]) {
    testWidgets('单图从最后一步到文件解码始终有图且原位显示，慢保存 $slow', (t) async {
      c.settings.streamUnprocessed = true;
      await start(t, reduced: slow);
      expect(layers(t, 0), isEmpty);
      client.send(0, red, step: 0);
      await waitFor(t, 41);
      expect(find.descendant(of: picture(0), matching: find.byType(ImageFiltered)), findsNothing);
      final rect = t.getRect(picture(0));
      final state = t.state(picture(0));
      client.send(0, blue, done: true);
      await client.events.close();
      if (slow) {
        await waitFor(t, 42);
        expect(layers(t, 0), [42, 41]);
        await t.pump(const Duration(milliseconds: 150));
        expect(layers(t, 0), [42, 41]);
        await t.pump(const Duration(milliseconds: 70));
        expect(layers(t, 0), [42]);
        await t.pump(const Duration(seconds: 2));
        expect(layers(t, 0), [42]);
        expect(c.live, isNotNull);
        expect(c.history, isEmpty);
      }
      store.allowSave.complete();
      await pumpUntilIo(t, () => !c.busy);
      await run;
      expect(c.live, isNull);
      for (var i = 0; i < 55; i++) {
        await t.pump(const Duration(milliseconds: 16));
        expect(t.state(picture(0)), same(state));
        expect(t.getRect(picture(0)), rect);
        expect(layers(t, 0), isNotEmpty);
        if (i == 2) await waitFor(t, 42);
      }
      expect(layers(t, 0), [42]);
      await finish(t);
    });
  }

  for (final focus in [false, true]) {
    testWidgets('重绘从原图开始，只有请求蒙版内变化，聚焦 $focus', (t) async {
      final base = (await t.runAsync(() => solidPng(256, 256, const Color(0xFF0000FF))))!;
      c.baseImage = BaseImage(bytes: base, width: 256, height: 256)
        ..mask = (MaskGrid.forCanvas(256, 256)..stamp(16, 16, 6))
        ..focusArea = focus ? (x: 8, y: 8, width: 16, height: 16) : null;
      await start(t);
      await waitFor(t, 256);
      final rect = t.getRect(picture(0));
      final points = [rect.topLeft + const Offset(10, 10), rect.center];
      expect(await pixels(t, points), [0x0000FFFF, 0x0000FFFF]);
      expect(c.live!.backing!.area.width, focus ? 128 : 256);
      client.send(0, red);
      await waitFor(t, 41);
      expect(await pixels(t, points), [0x0000FFFF, 0xFF0000FF]);
      expect(t.getRect(picture(0)), rect);
      client.events.addError(NaiException('cancelled', interrupted: true));
      await client.events.close();
      await run;
      await t.pump();
      expect(find.byType(OutputPicture), findsNothing);
      expect(c.live, isNull);
      expect(c.history, isEmpty);
      await finish(t);
    });
  }
}

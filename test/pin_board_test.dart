import 'dart:io';

import 'package:esora/api/generation.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/pin_board_view.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('esora_pins_'));
  tearDown(() => temp.deleteSync(recursive: true));

  GenerateController make() => GenerateController(
    settings: AppSettings(baseUrl: 'x', apiKey: 'k'),
    settingsStore: SettingsStore(File('${temp.path}/s.json')),
    imageStore: ImageStore(Directory('${temp.path}/i')),
  );

  HistoryEntry entry() => HistoryEntry(
    params: GenerationParams(),
    seed: 1,
    batchSize: 1,
    width: 832,
    height: 1216,
    bytes: Uint8List(0),
  );

  Future<void> pump(WidgetTester tester, GenerateController c) async {
    tester.view.physicalSize = const Size(1200, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (_, _) => PinBoardView(controller: c),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('拖动钉上的图会移动；箭头模式下在两张图之间拖出箭头；加便签', (tester) async {
    final c = make();
    final a = entry(), b = entry();
    c.history.addAll([a, b]);
    c.togglePin(a);
    c.togglePin(b);
    await pump(tester, c);
    final pins = c.activeBoard.pins.toList();
    final x0 = pins.first.x;

    // 两张图都画出来了（图片读不出来时也有一块区域可以拖）。
    final images = find.byType(Image);
    expect(images, findsNWidgets(2));
    final first = tester.getRect(images.first);
    await tester.timedDragFrom(
      first.center,
      const Offset(-120, 0),
      const Duration(milliseconds: 300),
    );
    await tester.pump();
    expect(pins.first.x, lessThan(x0 - 100));
    expect(pins.last.x, 800); // 另一张没动

    await tester.tap(find.byTooltip('画箭头（在两样东西之间拖动）'));
    await tester.pump();
    final from = tester.getRect(images.at(0)).center;
    final to = tester.getRect(images.at(1)).center;
    await tester.timedDragFrom(from, to - from, const Duration(milliseconds: 300));
    await tester.pump();
    final arrows = c.activeBoard.arrows.toList();
    expect(arrows.length, 1);
    expect({arrows.first.from.itemId, arrows.first.to.itemId}, {pins[0].id, pins[1].id});

    await tester.tap(find.byTooltip('加便签'));
    await tester.pump();
    expect(c.activeBoard.notes.length, 1);
    await tester.enterText(find.byType(TextField), 'hello');
    expect(c.activeBoard.notes.first.text, 'hello');

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('点一下箭头、便签、钉的图就选中，按 Delete 删掉；在便签里打字时 Backspace 只删字', (tester) async {
    final c = make();
    final a = entry(), b = entry();
    c.history.addAll([a, b]);
    c.togglePin(a);
    c.togglePin(b);
    final [pa, pb] = c.activeBoard.pins.toList();
    c.addArrow(ArrowEnd.item(pa.id), ArrowEnd.item(pb.id));
    final note = c.addNote(const Offset(400, 300))..text = 'hi';
    await pump(tester, c);
    Rect rectOf(String id) => tester.getRect(find.byKey(ValueKey(id)).first);

    // 箭头：点中间（两张图中心连线的中点就在线上）。
    final mid = (rectOf(pa.id).center + rectOf(pb.id).center) / 2;
    await tester.tapAt(mid);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    expect(c.activeBoard.arrows, isEmpty);
    expect(c.activeBoard.pins.length, 2);

    // 便签：在文字里按 Backspace 只删字。
    await tester.tap(find.byType(TextField));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(c.activeBoard.notes.single.text, 'h');
    // 点便签顶上那条：选中便签，Delete 删掉。
    await tester.tapAt(rectOf(note.id).topCenter + const Offset(0, 3));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    expect(c.activeBoard.notes, isEmpty);

    // 钉的图：选中后 Backspace 也行；Esc 取消选中后按键不删。
    await tester.tapAt(rectOf(pb.id).center);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    expect(c.activeBoard.pins.length, 2);
    await tester.tapAt(rectOf(pb.id).center);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(c.activeBoard.pins.map((p) => p.id), [pa.id]);

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  Future<void> ctrl(WidgetTester tester, LogicalKeyboardKey key, {bool shift = false}) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(key);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  test('撤销 / 重做：钉图、便签、箭头、锁定、删除各一步；新改动清掉重做；每块板分开；最多 50 步', () {
    final c = make();
    final a = entry(), b = entry();
    c.history.addAll([a, b]);
    expect(c.undoBoard(), isFalse);

    c.togglePin(a);
    final pin = c.activeBoard.pins.single;
    final note = c.addNote(const Offset(100, 100));
    c.addArrow(ArrowEnd.item(pin.id), ArrowEnd.item(note.id));
    c.toggleLock(note.id);
    c.removeBoardItem(pin.id); // 连着的箭头一起拿掉
    expect(c.activeBoard.items.map((i) => i.id), [note.id]);

    expect(c.undoBoard(), isTrue); // 图和箭头回来
    expect(c.activeBoard.pins.single.id, pin.id);
    expect(c.activeBoard.arrows.length, 1);
    expect(c.undoBoard(), isTrue); // 解锁
    expect(c.activeBoard.notes.single.locked, isFalse);
    expect(c.undoBoard(), isTrue); // 没有箭头
    expect(c.activeBoard.arrows, isEmpty);
    expect(c.redoBoard(), isTrue); // 箭头又回来
    expect(c.activeBoard.arrows.length, 1);

    // 撤销记录里存的是拷贝：之后挪动板上的东西不影响记录。
    c.activeBoard.notes.single.x = 999;
    expect(c.undoBoard(), isTrue);
    expect(c.redoBoard(), isTrue);
    expect(c.activeBoard.notes.single.x, 999);

    // 新的改动清掉重做。
    c.undoBoard();
    expect(c.canRedoBoard, isTrue);
    c.togglePin(b);
    expect(c.canRedoBoard, isFalse);

    // 另一块板的记录是分开的。
    c.addBoard();
    expect(c.canUndoBoard, isFalse);
    for (var i = 0; i < 60; i++) {
      c.addNote(Offset(i * 10, 0));
    }
    var steps = 0;
    while (c.undoBoard()) {
      steps++;
    }
    expect(steps, pinUndoLimit);
    expect(c.activeBoard.notes.length, 10);
    c.dispose();
  });

  test('撤销时历史里已经拿掉的图不再钉回来，连着它的箭头也不要', () {
    final c = make();
    final a = entry(), b = entry();
    c.history.addAll([a, b]);
    c.togglePin(a);
    c.togglePin(b);
    final [pa, pb] = c.activeBoard.pins.toList();
    c.addArrow(ArrowEnd.item(pa.id), ArrowEnd.item(pb.id));
    c.removeBoardItem(pb.id);
    c.removeFromHistory(a);
    expect(c.activeBoard.items, isEmpty);
    c.undoBoard();
    expect(c.activeBoard.pins.map((p) => p.entry), [b]);
    expect(c.activeBoard.arrows, isEmpty);
    c.dispose();
  });

  testWidgets('Ctrl+Z / Ctrl+Y：拖一次算一步；便签里 Ctrl+Z 只撤销文字，连续打字在板上算一步', (tester) async {
    final c = make();
    final a = entry();
    c.history.add(a);
    c.togglePin(a);
    final pin = c.activeBoard.pins.single;
    final note = c.addNote(const Offset(400, 300))..text = 'hi';
    await pump(tester, c);
    final x0 = pin.x;

    // 拖动：中间有很多次移动，撤销一次就回到原处。
    await tester.timedDragFrom(
      tester.getRect(find.byKey(ValueKey(pin.id)).first).center,
      const Offset(-150, 0),
      const Duration(milliseconds: 300),
    );
    await tester.pump();
    expect(pin.x, lessThan(x0 - 100));
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(c.activeBoard.pins.single.x, x0);
    await ctrl(tester, LogicalKeyboardKey.keyY);
    expect(c.activeBoard.pins.single.x, lessThan(x0 - 100));
    await ctrl(tester, LogicalKeyboardKey.keyZ, shift: true); // 没有可以重做的了
    expect(c.activeBoard.pins.single.x, lessThan(x0 - 100));
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    await ctrl(tester, LogicalKeyboardKey.keyZ, shift: true); // Ctrl+Shift+Z 也是重做
    expect(c.activeBoard.pins.single.x, lessThan(x0 - 100));

    // 在便签里打字：板上记一步；这时 Ctrl+Z 归输入框，不动板子。
    await tester.tap(find.byType(TextField));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.enterText(find.byType(TextField), 'hi there');
    await tester.enterText(find.byType(TextField), 'hi there!');
    expect(c.activeBoard.notes.single.text, 'hi there!');
    final pinX = c.activeBoard.pins.single.x;
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(c.activeBoard.pins.single.x, pinX);
    expect(c.activeBoard.notes, hasLength(1));

    // 点一下板子空白处，Ctrl+Z：这次连续打的字一步撤销回 hi。
    await tester.tapAt(const Offset(30, 680));
    await tester.pump(const Duration(milliseconds: 400));
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(c.activeBoard.notes.single.text, 'hi');
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'hi');
    expect(c.activeBoard.notes.single.id, note.id);

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  test('自动调整：板子包住钉的图，四周留边（官网左右 56、上 20、下 56），排宽了往上叠；拿掉、撤销时跟着缩回去', () {
    expect(pinBoardFrame, const Rect.fromLTRB(-56, -20, 1736, 976));
    final c = make();
    final entries = [for (var i = 0; i < 7; i++) entry()];
    c.history.addAll(entries);
    // 832 × 1216 的竖图一排放三张正好在默认那块里。
    for (final e in entries.take(3)) {
      c.togglePin(e);
    }
    expect(c.boardFrame, pinBoardFrame);
    // 图离框至少留着边。
    bool padded(Rect r) {
      final f = c.boardFrame;
      return r.left - f.left >= pinFramePadSide &&
          f.right - r.right >= pinFramePadSide &&
          r.top - f.top >= pinFramePadTop &&
          f.bottom - r.bottom >= pinFramePadBottom;
    }

    expect(c.activeBoard.pins.every((p) => padded(p.rect)), isTrue);

    // 第四张落到左边外面（x = -128）：板子往左长，左边照样留 56。
    c.togglePin(entries[3]);
    final grown = c.boardFrame;
    expect(grown, const Rect.fromLTRB(-184, -20, 1736, 976));
    expect(c.activeBoard.pins.every((p) => padded(p.rect)), isTrue);

    // 第五、六张还是往左排（和官网一样），板子跟着往左长，上面不多留。
    c.togglePin(entries[4]);
    c.togglePin(entries[5]);
    expect(c.activeBoard.pins.every((p) => padded(p.rect)), isTrue);
    expect(c.boardFrame, const Rect.fromLTRB(-1112, -20, 1736, 976));

    // 排得够宽以后第七张叠到第一张上面（y = -344）：板子往上长，不会一直变成一长条。
    c.togglePin(entries[6]);
    final first = c.activeBoard.pins.first, seventh = c.activeBoard.pins.last;
    expect(seventh.x, first.x);
    expect(seventh.rect.bottom, first.y - pinGap);
    expect(c.boardFrame, const Rect.fromLTRB(-1112, -364, 1736, 976));
    expect(c.activeBoard.pins.every((p) => padded(p.rect)), isTrue);

    // 拿掉最上面那张：板子缩回去（官网的自动调整）。
    c.togglePin(entries[6]);
    expect(c.boardFrame, const Rect.fromLTRB(-1112, -20, 1736, 976));
    c.undoBoard();
    expect(c.boardFrame.top, -364);

    // 撤销后五次（拿掉的那次已经撤销了，再撤四次钉图）：板子回到默认大小。
    for (var i = 0; i < 4; i++) {
      c.undoBoard();
    }
    expect(c.boardFrame, pinBoardFrame);
    c.redoBoard();
    expect(c.boardFrame, grown);
    expect(c.activeBoard.customFrame, isNull);
    c.dispose();
  });

  test('板子的长宽比跟着画布（官网）：面积不变，夹在 0.55 到 1680:920，右下角不动；钉图按它放', () {
    expect(pinBoardBox(), pinBoardDefaultBox);
    expect(pinBoardBox(3), pinBoardDefaultBox);
    // 方的画布：1243 × 1243。
    expect(pinBoardBox(1), const Rect.fromLTRB(437, -323, pinBoardWidth, pinBoardHeight));
    // 很窄的画布按 0.55：922 × 1676。
    expect(pinBoardBox(0.3), const Rect.fromLTRB(758, -756, pinBoardWidth, pinBoardHeight));

    final c = make();
    final entries = [for (var i = 0; i < 4; i++) entry()];
    c.history.addAll(entries);
    c.pinCanvasAspect = 1;
    // 框是那块四周留边。
    expect(c.boardFrame, const Rect.fromLTRB(381, -343, 1736, 976));
    for (final e in entries) {
      c.togglePin(e);
    }
    // 方的板子一排只放三张，第四张就叠到第一张上面（1680:920 时要往左排到第七张）。
    final pins = c.activeBoard.pins.toList();
    expect(
      [for (final p in pins) (p.x, p.y)],
      [(1264.0, 312.0), (800.0, 312.0), (336.0, 312.0), (1264.0, -344.0)],
    );
    expect(c.boardFrame, const Rect.fromLTRB(280, -364, 1736, 976));
    // 画布变宽了：板子跟着变扁，钉的图不动，框照样包住它们。
    c.pinCanvasAspect = 2;
    expect(c.boardFrame, const Rect.fromLTRB(-56, -364, 1736, 976));
    expect(pins.first.x, 1264);
    c.dispose();
  });

  test('拖边改过的板子：大小固定，新钉的图从它的右下角（去掉留边）放，放不下时跟着长大；双击回到自动调整，能撤销', () {
    final c = make();
    final a = entry(), b = entry();
    c.history.addAll([a, b]);
    const custom = Rect.fromLTWH(-400, -200, 600, 720);
    c.activeBoard.customFrame = custom;
    c.pinCanvasAspect = 1;
    expect(c.boardFrame, custom);
    c.togglePin(a);
    final pin = c.activeBoard.pins.single;
    expect((pin.rect.right, pin.rect.bottom), (200 - pinFramePadSide, 520 - pinFramePadBottom));
    expect(c.boardFrame, custom);
    // 第二张放不下，落到左边外面（x = -736）：板子往左长大连留边装下它，长出去的边对齐网格，别的边不动。
    c.togglePin(b);
    expect(c.activeBoard.pins.last.x, -736);
    expect(c.boardFrame, const Rect.fromLTRB(-800, -200, 200, 520));

    c.autoSizeBoard();
    expect(c.activeBoard.customFrame, isNull);
    expect(c.boardFrame, autoPinFrame(c.activeBoard, 1));
    c.undoBoard();
    expect(c.activeBoard.customFrame, isNotNull);
    c.dispose();
  });

  testWidgets('画布变窄：钉图板记下画布的宽高比，框跟着变高变窄', (tester) async {
    final c = make();
    await pump(tester, c);
    expect(c.boardFrame, pinBoardFrame);
    Size frameOnScreen() {
      final l = tester.getCenter(find.byKey(const ValueKey('frame-edge:-1,0'))).dx;
      final r = tester.getCenter(find.byKey(const ValueKey('frame-edge:1,0'))).dx;
      final t = tester.getCenter(find.byKey(const ValueKey('frame-edge:0,-1'))).dy;
      final b = tester.getCenter(find.byKey(const ValueKey('frame-edge:0,1'))).dy;
      return Size(r - l, b - t);
    }

    final wide = frameOnScreen();
    expect(
      wide.width / wide.height,
      moreOrLessEquals(pinBoardFrame.width / pinBoardFrame.height, epsilon: 0.01),
    );

    tester.view.physicalSize = const Size(800, 900);
    await tester.pump();
    final aspect = c.pinCanvasAspect!;
    expect(aspect, lessThan(1));
    final frame = c.boardFrame;
    expect(frame, autoPinFrame(c.activeBoard, aspect));
    expect(frame.height, greaterThan(frame.width));
    expect((frame.right, frame.bottom), (pinBoardFrame.right, pinBoardFrame.bottom));
    final tall = frameOnScreen();
    expect(tall.width / tall.height, moreOrLessEquals(frame.width / frame.height, epsilon: 0.01));

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('拖板子的边改大小（对齐网格，Ctrl+Z 撤销）；双击角回到自动调整，不会变成看全部', (tester) async {
    final c = make();
    final note = c.addNote(const Offset(400, 300));
    await pump(tester, c);
    Rect noteRect() => tester.getRect(find.byKey(ValueKey(note.id)).first);
    final scale = noteRect().width / note.width;
    final right = find.byKey(const ValueKey('frame-edge:1,0'));
    expect(right, findsOneWidget);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(right));
    await tester.pump();

    // 往左拖到很小：停在最小宽度。
    await mouse.down(tester.getCenter(right));
    await tester.pump();
    await mouse.moveBy(Offset(-3000 * scale, 0));
    await tester.pump();
    await mouse.up();
    await tester.pump();
    expect(
      c.activeBoard.customFrame,
      Rect.fromLTRB(-56, -20, -56 + pinBoardMinWidth, pinBoardFrame.bottom),
    );

    // 再往右拖 1680 个板子单位（分几下，最后鼠标在窗口外面也接着算）。
    await mouse.moveTo(tester.getCenter(right));
    await mouse.down(tester.getCenter(right));
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await mouse.moveBy(Offset(420 * scale, 0));
      await tester.pump();
    }
    await mouse.up();
    await tester.pump();
    // 拖的那条边对齐网格：424 + 1680 = 2104，取到 2120。
    expect(c.boardFrame, const Rect.fromLTRB(-56, -20, 2120, 976));

    // 两次拖动各是一步撤销，撤到底回到自动调整。
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(c.boardFrame.width, pinBoardMinWidth);
    await ctrl(tester, LogicalKeyboardKey.keyZ);
    expect(c.activeBoard.customFrame, isNull);
    expect(c.boardFrame, pinBoardFrame);
    await ctrl(tester, LogicalKeyboardKey.keyY);
    expect(c.boardFrame.width, pinBoardMinWidth);
    await mouse.removePointer();
    await tester.pump();

    // 双击右下角：回到自动调整，镜头不动。
    final before = noteRect();
    final corner = tester.getCenter(find.byKey(const ValueKey('frame-edge:1,1')));
    await tester.tapAt(corner);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(corner);
    await tester.pumpAndSettle();
    expect(c.activeBoard.customFrame, isNull);
    expect(c.boardFrame, pinBoardFrame);
    expect(noteRect(), before);

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('删掉有东西的板先确认；点「算了」不删', (tester) async {
    final c = make();
    final a = entry();
    c.history.add(a);
    c.addBoard();
    c.togglePin(a);
    final board = c.activeBoard;
    await pump(tester, c);
    await tester.tap(find.text(board.name));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删掉这块板').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('不能撤销'), findsOneWidget);
    await tester.tap(find.text('算了'));
    await tester.pumpAndSettle();
    expect(c.pinBoards, contains(board));
    await tester.tap(find.byTooltip('删掉这块板').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删掉'));
    await tester.pumpAndSettle();
    expect(c.pinBoards, isNot(contains(board)));

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('只剩一块板时删不了板，用「清空这块板」一次拿掉所有东西；能撤销', (tester) async {
    final c = make();
    final a = entry(), b = entry();
    c.history.addAll([a, b]);
    c.togglePin(a);
    c.togglePin(b);
    c.addNote(const Offset(300, 300));
    c.activeBoard.customFrame = const Rect.fromLTWH(-400, 0, 2080, 920);
    final frame = c.activeBoard.customFrame;
    await pump(tester, c);
    await tester.tap(find.text('钉图板'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('删掉这块板'), findsNothing);
    await tester.tap(find.text('清空这块板'));
    await tester.pumpAndSettle();
    expect(find.text('板上的 2 张图和 1 张便签都会拿掉，图片文件和历史不受影响。'), findsOneWidget);
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(c.activeBoard.items, isEmpty);
    expect(c.activeBoard.customFrame, isNull);
    expect(c.boardFrame, pinBoardFrame);
    expect(c.hasPins, isFalse);

    expect(c.undoBoard(), isTrue);
    expect(c.activeBoard.pins.map((p) => p.entry), [a, b]);
    expect(c.activeBoard.notes, hasLength(1));
    expect(c.activeBoard.customFrame, frame);

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('拖缩放柄：鼠标一下甩出便签外面也接着缩放，参考线收起；拖的时候不刷新整个页面', (tester) async {
    final c = make();
    final note = c.addNote(const Offset(400, 300));
    await pump(tester, c);
    final w0 = note.width, h0 = note.height;
    final rect = tester.getRect(find.byKey(ValueKey(note.id)).first);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: rect.center);
    await tester.pump();
    final handle = find.byKey(const ValueKey('resize-handle'));
    expect(handle, findsOneWidget);
    // 缩放柄整个在便签框里。
    expect(rect.contains(tester.getRect(handle).bottomRight - const Offset(1, 1)), isTrue);

    var notified = 0;
    void count() => notified++;
    c.addListener(count);
    await mouse.moveTo(tester.getCenter(handle));
    await mouse.down(tester.getCenter(handle));
    await tester.pump();
    // 一下甩出去很远（鼠标跑到便签外面），再接着拖。
    for (var i = 0; i < 6; i++) {
      await mouse.moveBy(const Offset(60, 30));
      await tester.pump();
    }
    expect(handle, findsOneWidget);
    await mouse.up();
    await tester.pump();
    c.removeListener(count);
    final scale = rect.width / w0;
    expect(note.width, moreOrLessEquals(w0 + 360 / scale, epsilon: 12 / scale));
    expect(note.height, moreOrLessEquals(h0 + 180 / scale, epsilon: 12 / scale));
    // 拖动中不通知外面：开始时提到最上面、结束时各一次。
    expect(notified, lessThanOrEqualTo(2));
    await mouse.removePointer();
    await tester.pump(const Duration(seconds: 1));

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('双击缩放柄：便签宽高都按文字调整，不会变成双击看全部', (tester) async {
    final c = make();
    final note = c.addNote(const Offset(400, 300))..text = 'a';
    await pump(tester, c);
    Rect rect() => tester.getRect(find.byKey(ValueKey(note.id)).first);
    final before = rect();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: before.center);
    await tester.pump();
    final handle = find.byKey(const ValueKey('resize-handle'));
    Future<void> doubleTapHandle() async {
      final at = tester.getCenter(handle);
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(at);
      await tester.pumpAndSettle();
    }

    // 一个字：缩到最窄，高度是一行。
    await doubleTapHandle();
    expect(note.width, 160);
    final oneLine = note.height;
    expect(oneLine, lessThan(300));
    // 镜头没动（没有变成看全部）：便签左上角还在原处。
    expect(rect().topLeft, before.topLeft);

    // 三行，最长一行 12 个字：宽按最长那行，高是三行。
    note.text = 'abc\nabcdefghijkl\nab';
    c.boardChanged();
    await tester.pump();
    await mouse.moveTo(rect().center);
    await tester.pump();
    await doubleTapHandle();
    expect(note.width, greaterThan(160));
    expect(note.width, lessThan(800));
    final line = oneLine - 60; // 一行的高度（去掉上下的边）
    expect(note.height - 60, moreOrLessEquals(line * 3, epsilon: 3));

    // 一行很长：宽到上限，折成几行。
    note.text = 'x' * 80;
    c.boardChanged();
    await tester.pump();
    await mouse.moveTo(rect().center);
    await tester.pump();
    await doubleTapHandle();
    expect(note.width, 800);
    expect(note.height - 60, greaterThan(line * 2));
    await mouse.removePointer();

    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
}

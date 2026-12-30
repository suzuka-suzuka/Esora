import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:archive/archive.dart';
import 'package:esora/api/generation.dart';
import 'package:esora/api/nai_client.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/history_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'png_metadata_test.dart' show fakePng;

Uint8List fakeZip(Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((name, data) => archive.addFile(ArchiveFile.bytes(name, data)));
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('esora_history_'));
  tearDown(() => temp.deleteSync(recursive: true));

  File touch(String name) => File('${temp.path}/$name')..writeAsBytesSync(fakePng());

  test('生成、换选中的图、关掉再打开：历史栏和选中的图都还在', () async {
    final settingsStore = SettingsStore(File('${temp.path}/settings.json'));
    final historyFile = File('${temp.path}/history.json');
    final c = GenerateController(
      settings: AppSettings(
        baseUrl: 'relay.example.com',
        apiKey: 'k',
        streamPreview: false,
        params: GenerationParams(model: ImageModel.v45Full, prompt: '1girl'),
      ),
      settingsStore: settingsStore,
      imageStore: ImageStore(Directory('${temp.path}/images')),
      historyStore: HistoryStore(historyFile),
      clientFactory: (s) => NaiClient(
        baseUrl: s.baseUrl,
        apiKey: s.apiKey,
        httpClient: MockClient((request) async {
          if (request.url.path == '/user/subscription') return http.Response('{}', 200);
          return http.Response.bytes(
            fakeZip({
              'image_0.png': fakePng(comment: {'seed': 11}),
              'image_1.png': fakePng(comment: {'seed': 12}),
            }),
            200,
            headers: {'content-type': 'application/zip'},
          );
        }),
      ),
    );
    c.params.nSamples = 2;
    await c.generate();
    c.params.prompt = 'cat';
    await c.generate();
    expect(c.history.map((e) => e.seed), [11, 12, 11, 12]);
    c.select(c.history[3]);
    await c.flush();
    c.dispose();

    // 重新打开。
    final store = HistoryStore(historyFile);
    store.initial = await store.load();
    final again = GenerateController(
      settings: await settingsStore.load(),
      settingsStore: settingsStore,
      imageStore: ImageStore(Directory('${temp.path}/images')),
      historyStore: store,
    );
    expect(again.history.map((e) => e.seed), [11, 12, 11, 12]);
    expect(again.history.map((e) => e.file!.path), c.history.map((e) => e.file!.path));
    expect(again.history.map((e) => e.params.prompt), ['cat', 'cat', '1girl', '1girl']);
    // 同一批还是同一批（输出画布按批排），两批不混。
    expect(again.history[0].batch, same(again.history[1].batch));
    expect(again.history[1].batch, isNot(same(again.history[2].batch)));
    expect(again.history.map((e) => e.index), [0, 1, 0, 1]);
    expect(again.history[0].time, c.history[0].time);
    // 选中的还是关掉前的那张。
    expect(again.selected, again.history[3]);
    expect(again.recentBatches().length, 2);

    // 拿掉一张，再打开就没有它了。
    again.removeFromHistory(again.history[0]);
    await again.flush();
    again.dispose();
    expect((await HistoryStore(historyFile).load()).length, 3);
  });

  test('文件被删掉的图不再出现；上次选中的那张没了就选最新的', () async {
    final p = GenerationParams(prompt: 'a');
    final a = HistoryEntry(params: p, seed: 1, batchSize: 1, file: touch('a.png'));
    final b = HistoryEntry(params: p, seed: 2, batchSize: 1, file: touch('b.png'));
    final c = HistoryEntry(params: p, seed: 3, batchSize: 1, file: touch('c.png'));
    final file = File('${temp.path}/history.json');
    await HistoryStore(file).save([a, b, c]);
    b.file!.deleteSync();

    final store = HistoryStore(file);
    store.initial = await store.load();
    expect(store.initial.map((e) => e.seed), [1, 3]);

    final ctrl = GenerateController(
      settings: AppSettings(selectedImage: b.file!.path),
      settingsStore: SettingsStore(File('${temp.path}/s.json')),
      imageStore: ImageStore(Directory('${temp.path}/i')),
      historyStore: store,
    );
    expect(ctrl.selected?.seed, 1);
    ctrl.dispose();
  });

  test('变体那批最前面的原图和原来那张共用文件，存取后两条都在', () {
    final p = GenerationParams(prompt: 'a');
    final source = HistoryEntry(params: p, seed: 1, batchSize: 1, file: touch('src.png'));
    final batch = Object();
    final mirror = HistoryEntry(
      params: p,
      seed: 1,
      batchSize: 1,
      file: source.file,
      variationOriginal: true,
      batch: batch,
    );
    final variation = HistoryEntry(
      params: p,
      seed: 2,
      batchSize: 3,
      tool: '变体',
      file: touch('var.png'),
      index: 1,
      batch: batch,
    );
    final json = jsonDecode(jsonEncode(encodeHistory([mirror, variation, source])));
    final restored = decodeHistory(json, exists: (_) => true);
    expect(restored, hasLength(3));
    expect(restored.map((e) => e.variationOriginal), [true, false, false]);
    expect(restored[0].file!.path, source.file!.path);
    expect(restored[0], isNot(same(restored[2])));
    expect(restored[0].batch, same(restored[1].batch));
    expect(restored[2].batch, isNot(same(restored[1].batch)));
  });

  test('没存上文件的图不记；增强前的原图和移除背景的几种都能连回去', () {
    final p = GenerationParams(prompt: 'a');
    final source = HistoryEntry(params: p, seed: 1, batchSize: 1, file: touch('src.png'));
    final gone = HistoryEntry(params: p, seed: 9, batchSize: 1, file: touch('gone.png'));
    final enhanced = HistoryEntry(
      params: p,
      seed: 1,
      batchSize: 1,
      tool: '增强',
      action: GenerateAction.img2img,
      file: touch('enh.png'),
      width: 1216,
      height: 1792,
      original: source,
    );
    final enhancedGone = HistoryEntry(
      params: p,
      seed: 9,
      batchSize: 1,
      tool: '放大',
      file: touch('up.png'),
      original: gone,
    );
    final batch = Object();
    final variants = [
      for (final (i, v) in ['蒙版', '生成', '混合'].indexed)
        HistoryEntry(
          params: p,
          seed: 5,
          batchSize: 3,
          tool: '移除背景',
          file: touch('v$i.png'),
          variant: v,
          index: i,
          batch: batch,
          toolParams: {'tool': 'bg-removal'},
        ),
    ];
    for (final v in variants) {
      v.variants = variants;
    }
    final memoryOnly = HistoryEntry(params: p, seed: 7, batchSize: 1, bytes: fakePng());

    final json = jsonDecode(
      jsonEncode(encodeHistory([...variants, memoryOnly, enhancedGone, enhanced, source])),
    );
    // 一份参数只记一次。
    expect((json as Map)['params'], hasLength(1));
    final restored = decodeHistory(json, exists: (_) => true);
    expect(restored.map((e) => e.seed), [5, 5, 5, 9, 1, 1]);

    final r = restored[4];
    expect(r.tool, '增强');
    expect(r.action, GenerateAction.img2img);
    expect((r.width, r.height), (1216, 1792));
    // 原图还在历史里：就是历史里那一张。
    expect(r.original, same(restored[5]));
    // 原图已经不在历史里了：单独读回来。
    expect(restored[3].original?.file?.path, gone.file!.path);

    expect(restored[0].variants, hasLength(3));
    expect(restored[0].variants.map((e) => e.variant), ['蒙版', '生成', '混合']);
    expect(restored[1].variants, same(restored[0].variants));
    expect(restored[2].toolParams, {'tool': 'bg-removal'});
    // 以前按中文名记的导演工具结果也认得出来；放大、增强、普通图都有参数。
    expect(restored.map((e) => e.hasParams), [false, false, false, true, true, true]);
  });

  test('放大的图有没有参数跟着原图，原图没了也记得；增强导演工具的结果有自己的参数', () {
    final p = GenerationParams(prompt: 'a');
    HistoryEntry make(String name, {String? tool, HistoryEntry? original, bool? hasParams}) =>
        HistoryEntry(
          params: p,
          seed: 1,
          batchSize: 1,
          tool: tool,
          file: touch('$name.png'),
          original: original,
          hasParams: hasParams,
        );
    final photo = make('photo');
    final line = make('line', tool: 'lineart');
    final history = [
      make('up-line', tool: 'upscale', original: line),
      make(
        'up-up',
        tool: 'upscale',
        original: make('up2', tool: 'upscale', original: line),
      ),
      make('up-upload', tool: 'upscale', hasParams: false),
      make('enhanced-line', tool: 'enhanced', original: line),
      make('up-photo', tool: 'upscale', original: photo),
    ];
    const expected = [false, false, false, true, true];
    expect(history.map((e) => e.hasParams), expected);

    final json = jsonDecode(jsonEncode(encodeHistory(history))) as Map;
    final gone = [photo.file!.path, line.file!.path];
    for (final exists in [(String _) => true, (String path) => !gone.contains(path)]) {
      expect(decodeHistory(json, exists: exists).map((e) => e.hasParams), expected);
    }
    // 这次改之前存的历史没有这个标记，从原图看出来。
    for (final e in json['entries'] as List) {
      (e as Map).remove('hasParams');
    }
    expect(decodeHistory(json, exists: (_) => true).first.hasParams, isFalse);
  });

  test('钉图板关掉再打开还在：钉的图、便签、箭头、几块板和当前那块；文件没了的图连箭头一起去掉', () async {
    final historyFile = File('${temp.path}/history.json');
    final p = GenerationParams(prompt: 'a');
    final a = HistoryEntry(params: p, seed: 1, batchSize: 1, file: touch('a.png'));
    final b = HistoryEntry(params: p, seed: 2, batchSize: 1, file: touch('b.png'));
    final gone = HistoryEntry(params: p, seed: 3, batchSize: 1, file: touch('gone.png'));
    GenerateController open(HistoryStore store) => GenerateController(
      settings: AppSettings(),
      settingsStore: SettingsStore(File('${temp.path}/s.json')),
      imageStore: ImageStore(Directory('${temp.path}/i')),
      historyStore: store,
    );

    final c = open(HistoryStore(historyFile));
    c.history.addAll([a, b, gone]);
    c.togglePin(a);
    c.togglePin(b);
    c.togglePin(gone);
    final [pa, pb, pg] = c.activeBoard.pins.toList();
    pa
      ..x = 12
      ..y = 34
      ..width = 300
      ..locked = true;
    final note = c.addNote(const Offset(500, 400))..text = '对比一下';
    c.addArrow(ArrowEnd.item(pa.id), ArrowEnd.item(pb.id));
    c.addArrow(ArrowEnd.item(note.id), const ArrowEnd.point(Offset(7, 8)));
    c.addArrow(ArrowEnd.item(pg.id), ArrowEnd.item(note.id));
    final firstBoard = c.activeBoardId;
    c.addBoard();
    c.renameBoard(c.activeBoardId, '角色设定');
    c.addNote(const Offset(100, 100)).text = '第二块';
    c.setActiveBoard(firstBoard);
    c.activeBoard.customFrame = const Rect.fromLTWH(-200, -80, 2000, 1040);
    await HistoryStore(historyFile).save(c.history);
    await c.flush();
    c.dispose();

    // gone.png 被删了：历史里没有它，钉的图和连着它的箭头也不要。
    gone.file!.deleteSync();
    final store = HistoryStore(historyFile);
    store.initial = await store.load();
    store.initialBoards = jsonDecode(store.boardsFile.readAsStringSync());
    final again = open(store);
    expect(again.pinBoards.map((b) => b.name), ['', '角色设定']);
    expect(again.activeBoardId, firstBoard);
    final board = again.activeBoard;
    final pins = board.pins.toList();
    expect(pins.map((p) => p.entry.seed), [1, 2]);
    // 对回的是历史里那一张。
    expect(pins.first.entry, same(again.history.first));
    expect((pins.first.x, pins.first.y, pins.first.width, pins.first.locked), (12, 34, 300, true));
    expect(board.notes.single.text, '对比一下');
    expect(board.arrows.length, 2);
    expect(board.arrows.last.to.point, const Offset(7, 8));
    expect(again.pinBoards.last.notes.single.text, '第二块');
    // 拖边改过的大小也记着；没改过的还是自动调整。
    expect(board.customFrame, const Rect.fromLTWH(-200, -80, 2000, 1040));
    expect(again.pinBoards.last.customFrame, isNull);
    again.dispose();

    // 上一版存的 frame（自动长大的结果）不认：按自动调整，照样包住钉的图。
    final old = jsonDecode(store.boardsFile.readAsStringSync()) as Map<String, dynamic>;
    final first = (old['boards'] as List).first as Map<String, dynamic>;
    first
      ..remove('size')
      ..['frame'] = {'x': -2000, 'y': 0, 'width': 3680, 'height': 920};
    ((first['items'] as List).first as Map<String, dynamic>)['x'] = -300;
    final legacy = HistoryStore(historyFile);
    legacy.initial = await legacy.load();
    legacy.initialBoards = old;
    final third = open(legacy);
    expect(third.activeBoard.customFrame, isNull);
    final frame = third.boardFrame;
    expect(frame.left, -300 - pinFramePadSide);
    expect((frame.right, frame.bottom), (pinBoardFrame.right, pinBoardFrame.bottom));
    third.dispose();
  });

  test('文件坏了：挪成 .broken，从空的开始', () async {
    final file = File('${temp.path}/history.json')..writeAsStringSync('{坏了');
    expect(await HistoryStore(file).load(), isEmpty);
    expect(File('${file.path}.broken').existsSync(), isTrue);
  });
}

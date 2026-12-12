import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:esora/api/generation.dart';
import 'package:esora/api/metadata_import.dart';
import 'package:esora/api/nai_client.dart';
import 'package:esora/api/references.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/png_metadata.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/vibe_store.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:archive/archive.dart' show ZipDecoder;
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'image_ops_test.dart' show solidPng;
import 'png_metadata_test.dart' show fakePng;

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('esora_vibe_'));
  tearDown(() => temp.deleteSync(recursive: true));

  GenerateController make({VibeStore? store, ImageModel model = ImageModel.v45Full}) =>
      GenerateController(
        settings: AppSettings(
          baseUrl: 'relay.example.com',
          apiKey: 'k',
          params: GenerationParams(model: model, prompt: '1girl'),
        ),
        settingsStore: SettingsStore(File('${temp.path}/settings.json')),
        imageStore: ImageStore(Directory('${temp.path}/images')),
        clientFactory: (s) => NaiClient(
          baseUrl: s.baseUrl,
          apiKey: s.apiKey,
          httpClient: MockClient((_) async => http.Response('{}', 200)),
        ),
        vibeStore: store,
      );

  test('Vibe 的 id 和名字照官网：原图 base64 的 SHA-256，名字取头尾各 6 位', () {
    final image = Uint8List.fromList([1, 2, 3]);
    final v = VibeReference(image: image);
    final id = sha256.convert(utf8.encode(base64Encode(image))).toString();
    expect(v.id, id);
    expect(v.name, '${id.substring(0, 6)}-${id.substring(58)}');
    final only = VibeReference(encodings: {'nai-diffusion-4-full@1.000': 'QUJD'});
    expect(only.id, sha256.convert(utf8.encode('QUJD')).toString());
  });

  test('写成官网格式再读回来：编码按模型和参数指纹分组，导出为编码时不带原图', () {
    final v = VibeReference(
      image: fakePng(),
      thumbnail: fakePng(),
      strength: 0.3,
      informationExtracted: 0.7,
      encodings: {'nai-diffusion-4-5-full@0.700': 'RU5D', 'nai-diffusion-4-full@1.000': 'T0xE'},
    )..name = '雨天';
    final json = vibeToJson(v, importInfo: vibeImportInfo(v, 'nai-diffusion-4-5-full'))!;
    expect(json['type'], 'image');
    expect((json['encodings'] as Map)['v4-5full'], {
      vibeParamsKey(0.7): {
        'encoding': 'RU5D',
        'params': {'information_extracted': 0.7},
      },
    });
    expect(vibeParamsKey(1), sha256.convert(utf8.encode('information_extracted:1')).toString());
    final back = parseVibeFile(jsonEncode(json)).single;
    expect(back.id, v.id);
    expect(back.name, '雨天');
    expect(back.strength, 0.3);
    expect(back.sourceModel, 'nai-diffusion-4-5-full');
    expect(back.encodings, v.encodings);

    final enc = vibeToJson(v, asEncodingFor: 'nai-diffusion-4-5-full')!;
    expect(enc['type'], 'encoding');
    expect(enc.containsKey('image'), false);
    expect(enc['id'], sha256.convert(utf8.encode('RU5D')).toString());
    expect(((enc['encodings'] as Map)['v4-5full'] as Map).keys, ['unknown']);
    expect(vibeToJson(v, asEncodingFor: 'nai-diffusion-4-curated-preview'), isNull);
  });

  test('Vibe 合集嵌进 PNG 的 naidata 文字块，再读出来', () {
    final bundle = jsonEncode(vibeBundleJson([vibeToJson(VibeReference(image: fakePng()))!]));
    final png = writePngText(fakePng(), {'naidata': base64Encode(utf8.encode(bundle))});
    expect(readPngText(png)['Software'], 'NovelAI');
    expect(vibeFileFromPng(png), bundle);
    expect(vibeFileFromPng(fakePng()), isNull);
    expect(parseVibeFile(vibeFileFromPng(png)!).single.image, isNotNull);
  });

  test('Vibe 列表存在本地：重开后还在（含开关和强度），没用到的文件删掉', () async {
    final store = VibeStore(Directory('${temp.path}/vibes'));
    final c = make(store: store);
    final a = VibeReference(image: fakePng(), thumbnail: fakePng(), strength: 0.4);
    final b = VibeReference(encodings: {'nai-diffusion-4-5-full@1.000': 'QUJD'}, enabled: false);
    c.addVibes([a, b]);
    await c.saveVibes();
    final items = Directory('${temp.path}/vibes/items');
    expect(items.listSync().length, 2);

    final again = VibeStore(Directory('${temp.path}/vibes'));
    again.initial = await again.load();
    final c2 = make(store: again);
    expect(c2.vibes.length, 2);
    expect(c2.vibes.first.strength, 0.4);
    expect(c2.vibes.first.image, isNotNull);
    expect(c2.vibes.last.enabled, false);
    expect(c2.enabledVibes.length, 1);

    c2.removeVibe(c2.vibes.last);
    await c2.saveVibes();
    expect(items.listSync().length, 1);
    c.dispose();
    c2.dispose();
  });

  test('导入 Vibe 文件时换到文件里记的模型；那个模型不能用 Vibe 时换成 V4.5', () {
    final c = make(model: ImageModel.v5Curated);
    c.addVibes([VibeReference(image: fakePng())], model: 'nai-diffusion-4-full');
    expect(c.params.model, ImageModel.v4Full);
    expect(c.vibes.length, 1);
    c.addVibes([VibeReference(image: fakePng())], model: 'nai-diffusion-5-full');
    expect(c.params.model, ImageModel.v45Full);
    // V4 和 V4.5 是同一组。
    expect(c.vibes.length, 2);
    c.dispose();
  });

  test('关掉的 Vibe 不算钱；打开的超过 16 张时不能生成', () async {
    final c = make();
    c.account = AccountInfo(active: true, tier: 1, anlas: 100, v5Allowance: false);
    final list = [
      for (var i = 0; i < 17; i++)
        VibeReference(encodings: {'nai-diffusion-4-5-full@1.000': 'QUJD$i'}),
    ];
    c.addVibes(list);
    expect(c.validate(), contains('最多同时用 16 张'));
    for (final v in list.skip(5)) {
      v.enabled = false;
    }
    c.referencesChanged();
    expect(c.validate(), isNull);
    final five = c.cost!.anlas;
    list[4].enabled = false;
    expect(five - c.cost!.anlas, 2);
    c.dispose();
  });

  test('精准参考打包成官网的 zip，再导入回来', () async {
    final c = make();
    late Uint8List image;
    await TestWidgetsFlutterBinding.ensureInitialized().runAsync(() async {
      image = await solidPng(32, 32);
    });
    await c.addPreciseImage(image, filename: 'a.png');
    await c.addPreciseImage(image, filename: 'a.png');
    c.preciseRefs.last
      ..type = ReferenceType.character
      ..sameOutfit = true
      ..strength = 0.5
      ..enabled = false;
    final zip = c.exportPreciseZip();
    c.preciseRefs.clear();
    expect(await c.importPreciseZip(zip), isNull);
    expect(c.preciseRefs.map((r) => r.filename), ['a.png', 'a_1.png']);
    expect(c.preciseRefs.last.type, ReferenceType.character);
    expect(c.preciseRefs.last.sameOutfit, true);
    expect(c.preciseRefs.last.strength, 0.5);
    expect(c.preciseRefs.last.enabled, false);
    expect(await c.importPreciseZip(Uint8List.fromList([1, 2, 3])), isNotNull);
    c.dispose();
  });

  group('读图里的参数', () {
    Uint8List png(
      Map<String, Object?> comment, {
      String source = '',
      String software = 'NovelAI',
    }) => writePngText(fakePng(), {
      'Software': software,
      'Source': source,
      'Comment': jsonEncode(comment),
    });

    test('不是 NovelAI 的图、导演工具的结果都不算带参数', () {
      expect(readNaiMetadata(png({'prompt': 'x'}, software: 'X'), GenerationParams()), isNull);
      expect(
        readNaiMetadata(png({'prompt': 'x', 'req_type': 'bg-removal'}), GenerationParams()),
        isNull,
      );
      expect(readNaiMetadata(png({'prompt': 'x'}), GenerationParams()), isNotNull);
    });

    test('老模型、复现不出来的原因、实际抽到的提示词', () {
      final old = readNaiMetadata(
        png({'prompt': 'x'}, source: 'Stable Diffusion 81274D13'),
        GenerationParams(),
      )!;
      expect(old.deprecated, true);
      final xl = readNaiMetadata(
        png({'prompt': 'x'}, source: 'Stable Diffusion XL B0BDF6C1'),
        GenerationParams(),
      )!;
      expect(xl.deprecated, false);
      expect(xl.params.model, ImageModel.animeV3);

      final i2i = readNaiMetadata(png({'request_type': 'Img2ImgRequest'}), GenerationParams())!;
      expect(i2i.notReproducible, '图生图');
      final vibe = readNaiMetadata(
        png({
          'reference_strength_multiple': [0.5],
        }),
        GenerationParams(),
      )!;
      expect(vibe.notReproducible, 'Vibe 迁移，又没带编码');

      final comment = {
        'prompt': '||a|b||',
        'v4_prompt': {
          'caption': {'base_caption': '||a|b||', 'char_captions': <Object>[]},
        },
        'actual_prompts': {
          'prompt': {'base_caption': 'b', 'char_captions': <Object>[]},
          'negative_prompt': {'base_caption': 'lowres', 'char_captions': <Object>[]},
        },
      };
      final data = readNaiMetadata(
        png(comment, source: 'NovelAI Diffusion V4.5 1229B44F'),
        GenerationParams(),
      )!;
      expect(data.hasActualPrompts, true);
      expect(data.params.prompt, '||a|b||');
      final actual = readNaiMetadata(
        png(comment, source: 'NovelAI Diffusion V4.5 1229B44F'),
        GenerationParams(),
        actual: true,
      )!;
      expect(actual.params.prompt, 'b');
      expect(actual.params.negativePrompt, '');
    });

    test('几张 Vibe 强度加起来约等于 1 时推断开了标准化', () {
      final data = readNaiMetadata(
        png({
          'reference_image_multiple': ['A', 'B'],
          'reference_strength_multiple': [0.5, 0.5],
        }, source: 'NovelAI Diffusion V4.5 1229B44F'),
        GenerationParams(),
      )!;
      expect(data.vibesNormalized, true);
      expect(data.vibes.length, 2);
    });

    test('清理导入', () {
      expect(cleanImportedPrompt('{a},[b] ,c'), 'a, b, c');
    });
  });

  group('角色位置', () {
    test('新角色按官网顺序找空位：先中间一排，再由近到远', () {
      expect(characterSpots.take(6).toList(), [
        (0.5, 0.5),
        (0.3, 0.5),
        (0.7, 0.5),
        (0.1, 0.5),
        (0.9, 0.5),
        // 浮点误差：0.7 - 0.5 比 0.5 - 0.3 略小，官网（JS）也是先下后上。
        (0.5, 0.7),
      ]);
      final chars = [CharacterPrompt(x: 0.5, y: 0.5)];
      expect(freeCharacterSpot(chars, freeform: false), (0.3, 0.5));
      // V5：离得不到 0.1 才算占了。
      expect(freeCharacterSpot([CharacterPrompt(x: 0.45, y: 0.5)], freeform: true), (0.3, 0.5));
      expect(freeCharacterSpot([CharacterPrompt(x: 0.35, y: 0.5)], freeform: true), (0.5, 0.5));
    });

    test('重叠：V5 看距离，V4.5 看格子', () {
      final a = CharacterPrompt(x: 0.5, y: 0.5), b = CharacterPrompt(x: 0.55, y: 0.52);
      expect(overlappingCharacters([a, b], freeform: true), {0, 1});
      final c = CharacterPrompt(x: 0.62, y: 0.5);
      expect(overlappingCharacters([a, c], freeform: true), isEmpty);
      // 0.5 和 0.55 在 V4.5 的同一格。
      expect(overlappingCharacters([a, b], freeform: false), {0, 1});
      expect(overlappingCharacters([a, c], freeform: false), isEmpty);
    });

    test('自定义位置时叠在一起才提醒，摆位置时不提醒', () {
      final c = make(model: ImageModel.v5Curated);
      c.addCharacter(CharacterGender.female);
      c.addCharacter(CharacterGender.male);
      expect(c.params.characters.last.x, 0.3);
      c.params.characters.last.x = 0.52;
      expect(c.charactersOverlap, false);
      c.update((p) => p.customPositions = true);
      expect(c.charactersOverlap, true);
      c.setEditingPositions(true);
      expect(c.charactersOverlap, false);
      c.dispose();
    });
  });

  group('提示词片段', () {
    test('改名时提示词和别的片段里的引用一起改；删除时引用换成内容', () {
      final c = make();
      final hair = PromptChunk(label: 'hair', expansion: 'long hair');
      final style = PromptChunk(label: 'style', expansion: '!macro:hair!, smile');
      c.saveChunk(hair);
      c.saveChunk(style);
      c.params.prompt = '1girl, !macro:hair!';
      hair.label = '发型';
      c.saveChunk(hair, oldLabel: 'hair');
      expect(c.params.prompt, '1girl, !macro:发型!');
      expect(style.expansion, '!macro:发型!, smile');

      c.deleteChunk(hair);
      expect(c.params.prompt, '1girl, long hair');
      expect(c.settings.chunks, [style]);
      c.dispose();
    });

    test('分类：挪进挪出、排序，删分类时片段回到未分类', () {
      final c = make();
      final a = PromptChunk(label: 'a', expansion: '1');
      final b = PromptChunk(label: 'b', expansion: '2');
      final d = PromptChunk(label: 'd', expansion: '3');
      for (final x in [a, b, d]) {
        c.saveChunk(x);
      }
      final cat = ChunkCategory(label: '画风');
      c.saveChunkCategory(cat);
      c.moveChunk(d, cat.id);
      c.moveChunk(a, cat.id, before: d);
      expect(c.settings.chunks.where((x) => x.categoryId == cat.id), [a, d]);
      expect(c.settings.chunks.where((x) => x.categoryId == null), [b]);
      final cat2 = ChunkCategory(label: '人物');
      c.saveChunkCategory(cat2);
      c.moveChunkCategory(cat2, cat);
      expect(c.settings.chunkCategories, [cat2, cat]);
      c.deleteChunkCategory(cat);
      expect(a.categoryId, isNull);

      // 存了再读回来。
      final json = c.settings.toJson();
      final back = AppSettings.fromJson(jsonDecode(jsonEncode(json)) as Map<String, Object?>);
      expect(back.chunks.map((x) => x.label), ['a', 'd', 'b']);
      expect(back.chunkCategories.single.label, '人物');
      // 旧版的「名字 → 内容」也能读。
      final old = AppSettings.fromJson({
        'promptChunks': {'x': 'y'},
      });
      expect(old.promptChunks, {'x': 'y'});
      c.dispose();
    });
  });

  test('设基础图时的画布尺寸照官网：比例一样装得下不变，64 的倍数用原尺寸，否则挑 1216 或 896', () {
    expect(baseImageCanvasSize(832, 1216, 832, 1216), (832, 1216));
    expect(baseImageCanvasSize(512, 512, 832, 1216), (512, 512));
    expect(baseImageCanvasSize(1000, 1500, 832, 1216), (896, 1344));
    expect(baseImageCanvasSize(1500, 1000, 832, 1216), (1344, 896));
    expect(baseImageCanvasSize(1080, 1920, 832, 1216), (896, 1600));
    expect(nearestMultiple(810.67, 64), 832);
    expect(nearestMultiple(10, 64), 64);
  });

  test('历史多选：加减一张、选一段；删选中的时改选后面一张；打包 zip', () async {
    final c = make();
    final entries = [
      for (var i = 0; i < 5; i++)
        HistoryEntry(
          params: GenerationParams(),
          seed: i,
          batchSize: 1,
          bytes: Uint8List.fromList([i, i, i]),
        ),
    ];
    c.history.addAll(entries);
    c.select(entries[1]);
    c.toggleHistorySelection(entries[1]);
    c.toggleHistorySelection(entries[3], range: true);
    expect(c.historySelection, {entries[1], entries[2], entries[3]});
    c.toggleHistorySelection(entries[2]);
    expect(c.historySelection, {entries[1], entries[3]});

    final zips = await c.zipEntries(c.history.where(c.historySelection.contains).toList());
    expect(zips.length, 1);
    final archive = ZipDecoder().decodeBytes(zips.single);
    expect(archive.files.length, 2);

    c.removeEntries(c.historySelection.toList());
    expect(c.history, [entries[0], entries[2], entries[4]]);
    expect(c.selected, entries[2]);
    expect(c.historySelection, isEmpty);
    c.dispose();
  });
}

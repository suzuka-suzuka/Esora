import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:archive/archive.dart';
import 'package:esora/api/cost.dart';
import 'package:esora/api/generation.dart';
import 'package:esora/api/metadata_import.dart';
import 'package:esora/api/nai_client.dart';
import 'package:esora/app/generation_notifications.dart';
import 'package:esora/core/cpu_image.dart';
import 'package:esora/core/image_ops.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/inpaint.dart';
import 'package:esora/core/mask_grid.dart';
import 'package:esora/core/png_metadata.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/vibe_cache.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/generation_progress.dart';
import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'image_ops_test.dart' show redAt, solidPng, textChunk;
import 'msgpack_test.dart' show encodeMsgpack, frame;
import 'png_metadata_test.dart' show fakePng;
import 'support/test_stores.dart';

Uint8List _zip(Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((name, data) => archive.addFile(ArchiveFile.bytes(name, data)));
  return ZipEncoder().encodeBytes(archive);
}

/// 带 Comment 文字块的纯红 PNG，像服务器返回的图那样带着生成参数。
Uint8List _redPng(int width, int height) {
  final rgba = Uint8List(width * height * 4);
  for (var i = 0; i < rgba.length; i += 4) {
    rgba[i] = 255;
    rgba[i + 3] = 255;
  }
  return encodePng(
    rgba,
    width,
    height,
    textChunks: [
      textChunk('Comment', jsonEncode({'seed': 3})),
    ],
  );
}

http.Response _account() => http.Response(
  jsonEncode({
    'tier': 3,
    'active': true,
    'trainingStepsLeft': {'fixedTrainingStepsLeft': 500},
  }),
  200,
);

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('esora_ctrl_'));
  tearDown(() => temp.deleteSync(recursive: true));

  GenerateController make(
    http.Client client, {
    String prompt = '1girl',
    bool stream = false,
    VibeCache? cache,
    HistoryStore? historyStore,
  }) => GenerateController(
    settings: AppSettings(
      baseUrl: 'relay.example.com',
      apiKey: 'k',
      streamPreview: stream,
      params: GenerationParams(model: ImageModel.v45Full, steps: 28, prompt: prompt),
    ),
    settingsStore: MemorySettingsStore(),
    imageStore: ImageStore(Directory('${temp.path}/images')),
    historyStore: historyStore,
    clientFactory: (s) => NaiClient(baseUrl: s.baseUrl, apiKey: s.apiKey, httpClient: client),
    vibeCache: cache,
  );

  Future<void> finish(GenerateController c) async {
    await c.flush();
    c.dispose();
  }

  test('一次两张：按图里的种子存文件、进历史，然后刷新余额', () async {
    late Map<String, Object?> sent;
    final c = make(
      MockClient((request) async {
        if (request.url.path == '/user/subscription') return _account();
        sent = jsonDecode(request.body) as Map<String, Object?>;
        return http.Response.bytes(
          _zip({
            'image_0.png': fakePng(comment: {'seed': 11}),
            'image_1.png': fakePng(comment: {'seed': 12}),
          }),
          200,
          headers: {'content-type': 'application/zip'},
        );
      }),
    );
    final refreshed = Completer<void>();
    c.addListener(() {
      if (c.account != null && !refreshed.isCompleted) refreshed.complete();
    });
    c.params
      ..nSamples = 2
      ..seed = 10;

    await c.generate();

    expect(c.error, isNull);
    expect((sent['parameters'] as Map)['seed'], 10);
    expect((sent['parameters'] as Map)['n_samples'], 2);
    expect(c.history.map((e) => e.seed), [11, 12]);
    expect(c.history.first.batchSize, 2);
    expect(c.selected, c.history.first);
    expect(c.history.first.file!.existsSync(), true);
    expect(c.history.first.file!.path, endsWith('_11.png'));
    await refreshed.future.timeout(const Duration(seconds: 3));
    expect(c.account?.anlas, 500);
    await finish(c);
  });

  test('后台连接中断只发一次生成，停止后续批次，回到前台重新查询余额', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    var sent = 0, queries = 0;
    final c = make(
      MockClient((request) async {
        if (request.url.path == '/user/subscription') {
          queries++;
          return _account();
        }
        sent++;
        started.complete();
        await release.future;
        throw const SocketException('Software caused connection abort');
      }),
    );
    c.settings.batchCount = 3;
    final pending = c.generateBatches();
    await started.future;
    expect(c.hasTransfers, isTrue);
    c.enterBackground();
    release.complete();
    await pending;
    expect(c.hasTransfers, isFalse);
    expect(c.error, contains('未自动重试'));
    await c.resumeConnections();
    await c.resumeConnections();
    expect(sent, 1);
    expect(queries, inInclusiveRange(1, 2));
    expect(c.account?.anlas, 500);
    expect(c.error, contains('未自动重试'));
    await finish(c);
  });

  test('切到后台再返回不关闭正在生成的请求，结果只保存一次', () async {
    final started = Completer<void>();
    final response = Completer<http.Response>();
    var sent = 0;
    final c = make(
      MockClient((request) async {
        if (request.url.path == '/user/subscription') return _account();
        sent++;
        started.complete();
        return response.future;
      }),
    );
    final pending = c.generate();
    await started.future;
    c.enterBackground();
    await c.resumeConnections();
    expect(c.hasTransfers, isTrue);
    response.complete(
      http.Response.bytes(_redPng(16, 16), 200, headers: {'content-type': 'image/png'}),
    );
    await pending;
    expect(sent, 1);
    expect(c.error, isNull);
    expect(c.history.single.file!.existsSync(), isTrue);
    await finish(c);
  });

  test('回到前台时只读余额查询断线可以恢复，一次失败后再查一次', () async {
    var queries = 0;
    final c = make(
      MockClient((request) async {
        expect(request.url.path, '/user/subscription');
        if (++queries == 1) throw http.ClientException('Software caused connection abort');
        return _account();
      }),
    );
    c.enterBackground();
    await c.resumeConnections();
    expect(queries, 2);
    expect(c.account?.anlas, 500);
    await finish(c);
  });

  test('隐私 ZIP 移除图片参数和文件名中的提示词，原图不变', () async {
    final c = make(MockClient((_) async => _account()));
    c.settings
      ..privateExport = true
      ..filenameTemplateEnabled = true;
    final png = _redPng(20, 22);
    final e = HistoryEntry(
      params: GenerationParams(prompt: 'secret'),
      seed: 44444,
      batchSize: 1,
      bytes: png,
    );
    final archive = ZipDecoder().decodeBytes((await c.zipEntries([e, e])).single);
    expect(archive.files.map((f) => f.name), ['Esora-image-1.png', 'Esora-image-2.png']);
    for (final file in archive.files) {
      expect(readPngText(file.content), isEmpty);
    }
    expect(readPngText(png), contains('Comment'));
    await finish(c);
  });

  test('另存为和打包下载的默认名是日期_时分秒_种子，开了模板才按模板', () async {
    final c = make(MockClient((_) async => _account()));
    final e = HistoryEntry(
      params: GenerationParams(prompt: 'rain, sky'),
      seed: 42,
      batchSize: 1,
      bytes: _redPng(20, 22),
      time: DateTime(2027, 1, 1, 15, 30, 12),
    );
    expect(c.downloadName(e), '20270101_153012_42');
    final archive = ZipDecoder().decodeBytes((await c.zipEntries([e, e])).single);
    expect(archive.files.map((f) => f.name), [
      '20270101_153012_42.png',
      '20270101_153012_42_2.png',
    ]);
    // 导演工具的结果没有自己的种子，不写；放大不改画面，照写。
    HistoryEntry made(String tool) => HistoryEntry(
      params: e.params,
      seed: 42,
      batchSize: 1,
      tool: tool,
      bytes: e.bytes,
      time: e.time,
    );
    for (final tool in DirectorTool.values) {
      expect(c.downloadName(made(tool.id)), '20270101_153012');
    }
    expect(c.downloadName(made('upscale')), '20270101_153012_42');
    c.settings.filenameTemplateEnabled = true;
    expect(c.downloadName(e), 'rain, sky s-42');
    c.settings.filenameTemplate = '{type}-{seed}';
    expect(c.downloadName(made(DirectorTool.lineArt.id)), isNot(contains('42')));
    await finish(c);
  });

  test('服务器报错：显示中文错误，不进历史', () async {
    final c = make(
      MockClient((request) async {
        if (request.url.path == '/user/subscription') return _account();
        return http.Response('', 402);
      }),
    );
    await c.generate();
    expect(c.error, '点数不足（HTTP 402）');
    expect(c.history, isEmpty);
    expect(c.busy, false);
    await finish(c);
  });

  test('和官网一样：固定种子、参数完全一样时不再生成；DDIM 配特定步数会拦下', () async {
    var calls = 0;
    final c = make(
      MockClient((request) async {
        if (request.url.path == '/user/subscription') return _account();
        calls++;
        return http.Response.bytes(fakePng(), 200, headers: {'content-type': 'image/png'});
      }),
    );
    c.update((p) => p.seed = 5);
    await c.generate();
    expect(c.error, isNull);
    await c.generate();
    expect(c.error, contains('完全一样'));
    expect(calls, 1);
    c.update((p) => p.seed = 6);
    await c.generate();
    expect(c.error, isNull);
    expect(calls, 2);
    // 种子随机时每次都生成；接着复用它的种子，出来的还是同一张，也拦下。
    c.update((p) => p.seed = null);
    await c.generate();
    await c.generate();
    expect(calls, 4);
    c.reuse(c.selected!, reuseParams: false, reuseSeed: true);
    await c.generate();
    expect(c.error, contains('完全一样'));
    expect(calls, 4);
    // 片段里有随机段时每次都不同；写成刚才实际发出的文字就是同一张了。
    c.settings.chunks = [PromptChunk(label: '色', expansion: '||red|red||')];
    c.update((p) => p.prompt = '!macro:色!');
    await c.generate();
    await c.generate();
    expect(c.error, isNull);
    expect(calls, 6);
    c.update((p) => p.prompt = 'red');
    await c.generate();
    expect(c.error, contains('完全一样'));
    expect(calls, 6);
    c.update(
      (p) => p
        ..model = ImageModel.animeV3
        ..sampler = Sampler.ddim
        ..steps = 27,
    );
    expect(c.validate(), contains('DDIM'));
    await finish(c);
  });

  test('和官网一样：没写提示词也能生成和增强，只发质量词', () async {
    final inputs = <String>[];
    final c = make(
      MockClient((request) async {
        if (request.url.path == '/user/subscription') return _account();
        inputs.add((jsonDecode(request.body) as Map)['input'] as String);
        return http.Response.bytes(_redPng(64, 64), 200, headers: {'content-type': 'image/png'});
      }),
      prompt: '',
    );
    await c.generate();
    expect(c.error, isNull);
    await c.enhance(c.selected!, strength: 0.5, noise: 0);
    expect(c.error, isNull);
    expect(inputs, [
      'very aesthetic, masterpiece, no text',
      'very aesthetic, masterpiece, no text, -2::upscaled, blurry::,',
    ]);
    await finish(c);
  });

  test('尺寸太大时不发请求', () async {
    final c = make(MockClient((_) async => _account()));
    c.params
      ..width = 2048
      ..height = 2048;
    await c.generate();
    expect(c.error, contains('像素'));
    await finish(c);
  });

  test('复用：只复用参数时保留自己的种子，复用种子时只换种子', () async {
    final c = make(MockClient((_) async => _account()));
    c.params.seed = 5;
    final entry = HistoryEntry(
      params: GenerationParams(model: ImageModel.v45Full, prompt: 'old', steps: 20, seed: 99),
      seed: 1234,
      batchSize: 1,
      bytes: Uint8List(0),
    );

    c.reuse(entry);
    expect(c.params.prompt, 'old');
    expect(c.params.steps, 20);
    expect(c.params.seed, 5);
    expect(c.paramsVersion, 1);

    c.params.prompt = 'new';
    c.reuse(entry, reuseParams: false, reuseSeed: true);
    expect(c.params.prompt, 'new');
    expect(c.params.seed, 1234);
    await finish(c);
  });

  test('增强能选的倍数和 Max 照官网', () async {
    final c = make(MockClient((_) async => _account()));
    HistoryEntry img(int w, int h) => HistoryEntry(
      params: GenerationParams(),
      seed: 1,
      batchSize: 1,
      width: w,
      height: h,
      bytes: Uint8List(0),
    );
    expect(c.enhanceFactors(img(832, 1216)), [1, 1.5]);
    expect(c.enhanceFactors(img(1216, 832)), [1, 1.5]);
    expect(c.enhanceFactors(img(512, 768)), [1, 1.5, 2]);
    // 1024×1024：2× 是 2048×2048，超过 3MP。
    expect(c.enhanceFactors(img(1024, 1024)), [1, 1.5]);
    // 704×704：1.5× 是 1056，不是 64 的倍数。
    expect(c.enhanceFactors(img(704, 704)), [1, 2]);
    expect(c.enhanceFactors(img(1024, 3072)), [1]);
    // 宽高不是 64 的倍数的图没有倍数可选。
    expect(c.enhanceFactors(img(1000, 1000)), isEmpty);
    c.update((p) => p.model = ImageModel.v5Full);
    expect(c.canMaxEnhance(img(832, 1216)), true);
    expect(c.canMaxEnhance(img(1088, 1920)), true);
    // 原图到了像素上限的八成就不能 Max。
    expect(c.canMaxEnhance(img(1024, 2496)), false);
    c.update((p) => p.model = ImageModel.v45Full);
    expect(c.canMaxEnhance(img(832, 1216)), false);
    await finish(c);
  });

  test('改尺寸时张数跟着限制', () async {
    final c = make(MockClient((_) async => _account()));
    c.update((p) {
      p.width = 512;
      p.height = 768;
      p.nSamples = 6;
    });
    expect(c.params.nSamples, 6);
    c.update((p) {
      p.width = 832;
      p.height = 1216;
    });
    expect(c.params.nSamples, 4);
    await finish(c);
  });

  testWidgets('有基础图就是图生图，涂了蒙版就是局部重绘', (tester) async {
    await tester.runAsync(() async {
      final sent = <Map<String, Object?>>[];
      final c = make(
        MockClient((request) async {
          if (request.url.path == '/user/subscription') return _account();
          final body = jsonDecode(request.body) as Map<String, Object?>;
          sent.add(body);
          final params = body['parameters'] as Map;
          return http.Response.bytes(
            body['action'] == 'infill'
                ? _redPng(params['width'] as int, params['height'] as int)
                : fakePng(comment: {'seed': 3}),
            200,
            headers: {'content-type': 'image/png'},
          );
        }),
      );
      Map<String, Object?> lastParams() => sent.last['parameters'] as Map<String, Object?>;

      expect(await c.setBaseImage(await solidPng(1000, 1500)), true);
      expect(c.action, GenerateAction.img2img);
      // 官网的规则：1000 × 1500 不是 64 的倍数，挑比例更接近的「短边 896」。
      expect((c.params.width, c.params.height), (896, 1344));

      await c.generate();
      expect(c.error, isNull);
      expect(sent.last['action'], 'img2img');
      expect(await readImageSize(base64Decode(lastParams()['image'] as String)), (896, 1344));
      expect(c.history.first.action, GenerateAction.img2img);

      // 画布 896 × 1344：原图 (500, 500) 在画布 (448, 448)，也就是 (56, 56) 格。
      c.setMask(MaskGrid.forCanvas(896, 1344)..stamp(56, 56, 12));
      expect(c.action, GenerateAction.infill);
      await c.generate();
      expect(c.error, isNull);
      expect(sent.last['action'], 'infill');
      expect(sent.last['model'], 'nai-diffusion-4-5-full-inpainting');
      expect(await readImageSize(base64Decode(lastParams()['mask'] as String)), (896, 1344));
      expect(c.history.first.action, GenerateAction.infill);
      // 和官网一样：不让服务器叠原图，结果在本地按柔化的蒙版贴回去。
      final infill = lastParams();
      expect(infill['add_original_image'], false);
      expect(infill['color_correct'], false);
      expect(infill['extra_noise_seed'], ((infill['seed'] as int) - 1) & 0xFFFFFFFF);
      expect(infill['inpaintImg2ImgStrength'], 1.0);
      expect(infill.containsKey('img2img'), false);
      final result = await c.history.first.readBytes();
      expect(await readImageSize(result), (896, 1344));
      // 涂过的地方换成新图，远处保持原样。
      expect(await redAt(result, 448, 448), 255);
      expect(await redAt(result, 60, 1300), 0xCC);
      expect(seedFromPng(result), 3);

      c.update((p) => p.inpaintStrength = 0.5);
      await c.generate();
      expect(c.error, isNull);
      expect(lastParams()['img2img'], {'strength': 0.5, 'color_correct': true});

      // V5 Curated 和官网一样借用 V4.5 Curated 的重绘模型。
      c.update((p) => p.model = ImageModel.v5Curated);
      await c.generate();
      expect(c.error, isNull);
      expect(sent.last['model'], 'nai-diffusion-4-5-curated-inpainting');
      expect(lastParams()['params_version'], 4);

      c.removeBaseImage();
      expect(c.action, GenerateAction.generate);
      await finish(c);
    });
  });

  testWidgets('832 × 1216 连续局部重绘：沿用上次结果，保留两处改动和远处原图', (tester) async {
    await tester.runAsync(() async {
      const w = 832, h = 1216;
      final colors = [
        await solidPng(w, h, const Color(0xFFFF0000)),
        await solidPng(w, h, const Color(0xFF00FF00)),
      ];
      var calls = 0;
      final c = make(
        MockClient((request) async {
          if (request.url.path == '/user/subscription') return _account();
          final body = jsonDecode(request.body) as Map;
          expect(body['action'], 'infill');
          final input = base64Decode(body['parameters']['image'] as String);
          expect(await redAt(input, 160, 160), calls == 0 ? 0 : 255);
          return http.Response.bytes(colors[calls++], 200, headers: {'content-type': 'image/png'});
        }),
      );
      await c.setBaseImage(await solidPng(w, h, const Color(0xFF0000FF)));
      for (final center in [20.0, 70.0]) {
        c.setMask(MaskGrid.forCanvas(w, h)..stamp(center, center, 16));
        await c.generate();
        expect(c.error, isNull);
        expect(c.busy, isFalse);
        expect(await c.useAsBaseImage(c.history.first), isTrue);
      }
      expect(calls, 2);
      expect(c.history, hasLength(2));
      final pixels = await decodeRgba(await c.history.first.readBytes(), w, h);
      List<int> pixel(int n) {
        final start = (n * w + n) * 4;
        return pixels.sublist(start, start + 4);
      }

      expect(pixel(160), [255, 0, 0, 255]);
      expect(pixel(560), [0, 255, 0, 255]);
      expect(pixel(800), [0, 0, 255, 255]);
      await finish(c);
    });
  });

  testWidgets('重绘合成图全透明时报错，不存空图，保留蒙版并可继续生成', (tester) async {
    await tester.runAsync(() async {
      final blank = encodePng(Uint8List(512 * 512 * 4), 512, 512);
      var response = blank;
      final c = make(
        MockClient((request) async {
          if (request.url.path == '/user/subscription') return _account();
          return http.Response.bytes(response, 200, headers: {'content-type': 'image/png'});
        }),
      );
      await c.setBaseImage(blank);
      c.setMask(MaskGrid.forCanvas(512, 512)..stamp(32, 32, 8));
      await c.generate();
      expect(c.error, contains('全透明'));
      expect(c.history, isEmpty);
      expect(c.baseImage!.hasMask, isTrue);
      expect(c.busy, isFalse);
      response = _redPng(512, 512);
      await c.generate();
      expect(c.error, isNull);
      expect(await redAt(await c.history.single.readBytes(), 256, 256), 255);
      await finish(c);
    });
  });

  testWidgets('用作基础图：同一张图再点不会清掉蒙版；读不出来的图报错', (tester) async {
    await tester.runAsync(() async {
      final c = make(MockClient((_) async => _account()));
      final entry = HistoryEntry(
        params: GenerationParams(model: ImageModel.v45Full, steps: 28, width: 512, height: 768),
        seed: 1,
        batchSize: 1,
        bytes: await solidPng(512, 768),
      );
      expect(await c.useAsBaseImage(entry), true);
      expect(c.baseImage!.source, entry);
      c.setMask(MaskGrid.forCanvas(512, 768)..stamp(2, 2, 2));
      expect(await c.useAsBaseImage(entry), true);
      expect(c.baseImage!.hasMask, true);

      expect(await c.setBaseImage(Uint8List.fromList([1, 2, 3])), false);
      expect(c.error, '这张图读不出来，换一张试试');
      expect(c.baseImage!.source, entry);
      await finish(c);
    });
  });

  group('生成批次', () {
    List<MethodCall> backgroundNotifications(GenerateController c) {
      const channel = MethodChannel('esora/android');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'generationResult' ? null : true;
      });
      final notifications = GenerationNotifications(() => fail('前台服务未启动'));
      c.addListener(() => notifications.sync(c, background: true));
      addTearDown(() {
        notifications.stop();
        messenger.setMockMethodCallHandler(channel, null);
      });
      return calls;
    }

    /// 每次生成回一张图；[failFrom] 起的请求回 402（点数不足）。
    GenerateController batchController(List<int> calls, {int? failFrom}) => make(
      MockClient((request) async {
        if (request.url.path == '/user/subscription') return _account();
        calls.add(calls.length + 1);
        if (failFrom != null && calls.length >= failFrom) {
          return http.Response('{"message":"no"}', 402);
        }
        return http.Response.bytes(
          fakePng(comment: {'seed': calls.length}),
          200,
          headers: {'content-type': 'image/png'},
        );
      }),
    );

    testWidgets('安卓通知的进度条合计已完成批次和本批步数，冷却、停止时不重启服务', (t) async {
      final c = batchController([]);
      final notices = backgroundNotifications(c);
      c.batchTotal = 5;
      c.batchIndex = 2;
      c.completedBatches = 1;
      c.task = GenerationTask.generate;
      c.generationProgress = const StreamingProgress(0.5);
      c.settingsChanged();
      expect(notices.single.arguments['progress'], 30);
      expect(notices.single.arguments['title'], contains('第 2/5 批'));
      c.completedBatches = 2;
      c.cooldownLeft = 7;
      c.task = null;
      c.settingsChanged();
      await t.pump(const Duration(seconds: 1));
      expect(notices.last.method, 'generationProgress');
      expect(notices.last.arguments['progress'], 40);
      expect(notices.last.arguments['title'], '冷却 7 秒 · 下一批 3/5');
      expect(notices.last.arguments['text'], '已完成 2/5 批');
      c.stopBatches();
      await t.pump(const Duration(seconds: 1));
      expect(notices.last.arguments['title'], '这批完成后停止…');
      c.batchIndex = null;
      c.batchStopping = false;
      c.cooldownLeft = null;
      c.settingsChanged();
      await t.pump(const Duration(seconds: 2));
      expect(notices.map((n) => n.method), [
        'generationService',
        'generationProgress',
        'generationProgress',
        'generationService',
        'generationResult',
      ]);
      await finish(c);
    });

    test('连着跑几批，每批之间冷却倒数；跑完状态清掉；设置能存能读', () async {
      final calls = <int>[];
      final c = batchController(calls);
      final notices = backgroundNotifications(c);
      c.settings
        ..batchCount = 3
        ..batchCooldown = 0.3;
      final countdown = <int>{};
      c.addListener(() {
        if (c.cooldownLeft case final left?) countdown.add(left);
      });
      await c.generateBatches();
      expect(c.error, isNull);
      expect(calls.length, 3);
      expect(c.history.length, 3);
      expect(countdown, {1});
      expect(c.runningBatches, false);
      expect(c.cooldownLeft, isNull);
      expect(notices.where((call) => call.method == 'generationService'), hasLength(2));
      expect(notices.first.arguments['title'], contains('第 1/3 批'));
      expect(notices.first.arguments['progress'], 0);
      final result = notices.singleWhere((call) => call.method == 'generationResult');
      expect(result.arguments['title'], '生成完成');
      expect(result.arguments['text'], '已完成 3/3 批');
      // 批次数不改生成张数。
      expect(c.params.nSamples, 1);

      final back = AppSettings.fromJson(
        jsonDecode(jsonEncode((c.settings..showBatchCount = true).toJson()))
            as Map<String, Object?>,
      );
      expect((back.showBatchCount, back.batchCount, back.batchCooldown), (true, 3, 0.3));
      final bad = AppSettings.fromJson({'batchCount': 0, 'batchCooldown': -5});
      expect((bad.showBatchCount, bad.batchCount, bad.batchCooldown), (false, 1, 0));
      await finish(c);
    });

    test('出错就不往下跑', () async {
      final calls = <int>[];
      final c = batchController(calls, failFrom: 2);
      final notices = backgroundNotifications(c);
      c.settings.batchCount = 5;
      await c.generateBatches();
      expect(calls.length, 2);
      expect(c.history.length, 1);
      expect(c.error, startsWith('点数不足'));
      expect(c.runningBatches, false);
      final result = notices.singleWhere((call) => call.method == 'generationResult');
      expect(result.arguments['title'], '生成未完成');
      expect(result.arguments['text'], '已完成 1/5 批');
      expect(result.arguments.toString(), isNot(contains(c.error!)));
      await finish(c);
    });

    test('冷却中点停止：马上停，提示生成了几批', () async {
      final calls = <int>[];
      final c = batchController(calls);
      final notices = backgroundNotifications(c);
      c.settings
        ..batchCount = 5
        ..batchCooldown = 30;
      final told = <String>[];
      final sub = c.messages.listen(told.add);
      final run = c.generateBatches();
      while (c.cooldownLeft == null) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(c.cooldownLeft, 30);
      expect(c.batchIndex, 1);
      c.stopBatches();
      await run.timeout(const Duration(seconds: 2));
      final result = notices.singleWhere((call) => call.method == 'generationResult');
      expect(result.arguments['title'], '生成已停止');
      expect(result.arguments['text'], '已完成 1/5 批');
      expect(calls.length, 1);
      expect(c.runningBatches, false);
      await Future<void>.delayed(Duration.zero);
      expect(told, ['已停止，生成了 1 / 5 批']);
      await sub.cancel();
      await finish(c);
    });

    test('只有一批就是普通生成', () async {
      final calls = <int>[];
      final c = batchController(calls);
      final notices = backgroundNotifications(c);
      await c.generateBatches();
      expect(calls.length, 1);
      expect(c.batchIndex, isNull);
      final result = notices.singleWhere((call) => call.method == 'generationResult');
      expect(result.arguments['title'], '生成完成');
      expect(result.arguments['text'], '点按返回 Esora 查看详情');
      await finish(c);
    });

    test('安卓后台收到图片但无法保存时不报完成，也不把路径写入通知', () async {
      File('${temp.path}/images').writeAsStringSync('占用存图目录');
      final c = batchController([]);
      final notices = backgroundNotifications(c);
      await c.generate();
      expect(c.history.single.bytes, isNotNull);
      expect(c.error, isNotNull);
      final result = notices.singleWhere((call) => call.method == 'generationResult');
      expect(result.arguments['title'], '生成未完成');
      expect(result.arguments.toString(), isNot(contains(temp.path)));
      await finish(c);
    });
  });

  test('取消选中：选中的图清掉，在看钉图板时也切回来', () async {
    final c = make(MockClient((_) async => _account()));
    final entry = HistoryEntry(params: GenerationParams(), seed: 1, batchSize: 1, bytes: fakePng());
    c.select(entry);
    expect(c.selected, entry);
    c.deselect();
    expect(c.selected, isNull);
    c.select(entry);
    c.showPinBoard(true);
    expect(c.viewingPins, true);
    c.deselect();
    expect(c.selected, isNull);
    expect(c.viewingPins, false);
    await finish(c);
  });

  testWidgets('重置：清空提示词、角色、基础图、Vibe 和精准参考，别的设置不动；撤销原样放回', (tester) async {
    await tester.runAsync(() async {
      final c = make(MockClient((_) async => _account()));
      c.update((p) => p.negativePrompt = 'lowres');
      c.addCharacter(CharacterGender.female);
      final character = c.params.characters.single;
      expect(await c.setBaseImage(await solidPng(512, 768)), true);
      final base = c.baseImage;
      expect(await c.addVibeImage(await solidPng(64, 64)), true);
      final vibe = c.vibes.single;
      expect(await c.addPreciseImage(await solidPng(300, 200)), true);
      final precise = c.preciseRefs.single;
      c.setEditingPositions(true);
      final model = c.params.model;
      final size = (c.params.width, c.params.height);
      final version = c.paramsVersion;

      final cleared = c.clearInputs()!;
      expect(c.params.prompt, '');
      expect(c.params.negativePrompt, '');
      expect(c.params.characters, isEmpty);
      expect(c.editingPositions, false);
      expect(c.baseImage, isNull);
      expect(c.action, GenerateAction.generate);
      expect(c.vibes, isEmpty);
      expect(c.preciseRefs, isEmpty);
      // 输入框跟着重建，显示清空后的内容。
      expect(c.paramsVersion, greaterThan(version));
      expect(c.params.model, model);
      expect((c.params.width, c.params.height), size);
      // 已经全空了再点什么也不做。
      expect(c.clearInputs(), isNull);

      c.restoreInputs(cleared);
      expect(c.params.prompt, '1girl');
      expect(c.params.negativePrompt, 'lowres');
      expect(c.params.characters.single, same(character));
      expect(c.baseImage, same(base));
      expect(c.vibes.single, same(vibe));
      expect(c.preciseRefs.single, same(precise));
      await finish(c);
    });
  });

  group('实时预览', () {
    test('走流式接口：中间预览会更新，结束后进历史、清掉预览', () async {
      final client = MockClient.streaming((request, body) async {
        if (request.url.path == '/user/subscription') {
          return http.StreamedResponse(Stream.value(_account().bodyBytes), 200);
        }
        expect(request.url.path, '/ai/generate-image-stream');
        final sent = jsonDecode(await utf8.decodeStream(body)) as Map;
        expect((sent['parameters'] as Map)['stream'], 'msgpack');
        return http.StreamedResponse(
          Stream.fromIterable([
            frame(
              encodeMsgpack({
                'event_type': 'intermediate',
                'samp_ix': 0,
                'step_ix': 13,
                'image': Uint8List.fromList([1, 2, 3]),
              }),
            ),
            frame(
              encodeMsgpack({
                'event_type': 'final',
                'samp_ix': 0,
                'step_ix': 27,
                'image': fakePng(comment: {'seed': 7}),
              }),
            ),
          ]),
          200,
          headers: {'content-type': 'application/x-msgpack'},
        );
      });
      final c = make(client, stream: true);
      final progress = <GenerationProgress?>[];
      c.addListener(() {
        if (c.live?.current.step != null) progress.add(c.generationProgress);
      });
      await c.generate();
      expect(c.error, isNull);
      // 官网的算法：丢掉前 5 步，(13 - 5) / (28 - 5)，四舍五入到百分之一。
      expect((progress.first! as StreamingProgress).value, 0.35);
      expect(c.history.single.seed, 7);
      expect(c.live, isNull);
      expect(c.awaitingImages, isFalse);
      expect(c.generationProgress, isA<DoneProgress>());
      await finish(c);
    });

    test('服务器没有流式接口时退回普通生成', () async {
      final paths = <String>[];
      final c = make(
        MockClient((request) async {
          if (request.url.path == '/user/subscription') return _account();
          paths.add(request.url.path);
          if (request.url.path == '/ai/generate-image-stream') return http.Response('', 404);
          final params = (jsonDecode(request.body) as Map)['parameters'] as Map;
          expect(params.containsKey('stream'), false);
          return http.Response.bytes(
            fakePng(comment: {'seed': 8}),
            200,
            headers: {'content-type': 'image/png'},
          );
        }),
        stream: true,
      );
      await c.generate();
      expect(c.error, isNull);
      expect(paths, ['/ai/generate-image-stream', '/ai/generate-image']);
      expect(c.history.single.seed, 8);
      await finish(c);
    });

    Future<void> waitFor(bool Function() ready) async {
      for (var i = 0; i < 200 && !ready(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(ready(), isTrue);
    }

    test('流式：一开始就看生成中的那批；生成中能点别的图，点了出完也不跳过去', () async {
      final frames = StreamController<List<int>>();
      var calls = 0;
      final c = make(
        MockClient.streaming((request, body) async {
          if (request.url.path == '/user/subscription') {
            return http.StreamedResponse(Stream.value(_account().bodyBytes), 200);
          }
          await body.drain<void>();
          calls++;
          if (calls == 1) {
            return http.StreamedResponse(
              Stream.value(fakePng(comment: {'seed': 1})),
              200,
              headers: {'content-type': 'image/png'},
            );
          }
          return http.StreamedResponse(
            frames.stream,
            200,
            headers: {'content-type': 'application/x-msgpack'},
          );
        }),
      );
      await c.generate();
      final old = c.history.single;
      expect(c.selected, old);

      c.settings.streamPreview = true;
      final done = c.generate();
      await waitFor(() => c.pendingBatch);
      expect(c.followingGeneration, isTrue);
      expect(c.showingGeneration, isTrue);
      expect(c.awaitingImages, isTrue);
      expect(c.generationProgress, isNull);

      // 官网不锁：生成中点历史里的图就看那张；点占位格又回去看生成中的那批。
      c.select(old);
      expect(c.showingGeneration, isFalse);
      c.followGeneration();
      expect(c.showingGeneration, isTrue);
      c.select(old);

      frames.add(
        frame(
          encodeMsgpack({
            'event_type': 'final',
            'samp_ix': 0,
            'step_ix': 27,
            'image': fakePng(comment: {'seed': 2}),
          }),
        ),
      );
      await frames.close();
      await done;
      expect(c.error, isNull);
      expect(c.history.map((e) => e.seed), [2, 1]);
      expect(c.selected, old);
      expect(c.pendingBatch, isFalse);
      expect(c.followingGeneration, isFalse);
      await finish(c);
    });

    test('非流式：生成中停在原来那张、进度按估时走，出完切到新图', () async {
      var calls = 0;
      final reply = Completer<void>();
      final c = make(
        MockClient((request) async {
          if (request.url.path == '/user/subscription') return _account();
          calls++;
          if (calls == 2) await reply.future;
          return http.Response.bytes(
            fakePng(comment: {'seed': calls}),
            200,
            headers: {'content-type': 'image/png'},
          );
        }),
      );
      await c.generate();
      final old = c.history.single;

      final done = c.generate();
      await waitFor(() => c.pendingBatch);
      expect(c.followingGeneration, isFalse);
      expect(c.showingGeneration, isFalse);
      expect(c.selected, old);
      expect(c.generationProgress, isA<EstimatingProgress>());
      reply.complete();
      await done;
      expect(c.history.map((e) => e.seed), [2, 1]);
      expect(c.selected, c.history.first);
      expect(c.generationProgress, isA<DoneProgress>());
      // 记下了这次用时（很快，所以比默认的 300 小）。
      expect(c.settings.msPerStepMegapixel, lessThan(300));
      await finish(c);
    });

    test('非流式：当前没选中图时马上看生成中的那批', () async {
      final reply = Completer<void>();
      final c = make(
        MockClient((request) async {
          if (request.url.path == '/user/subscription') return _account();
          await reply.future;
          return http.Response.bytes(
            fakePng(comment: {'seed': 5}),
            200,
            headers: {'content-type': 'image/png'},
          );
        }),
      );
      final done = c.generate();
      await waitFor(() => c.pendingBatch);
      expect(c.followingGeneration, isTrue);
      reply.complete();
      await done;
      expect(c.selected, c.history.single);
      await finish(c);
    });
  });

  test('生成前展开片段和随机段，输入框里的原文不变', () async {
    late Map<String, Object?> sent;
    final c = make(
      MockClient((request) async {
        if (request.url.path == '/user/subscription') return _account();
        sent = jsonDecode(request.body) as Map<String, Object?>;
        return http.Response.bytes(fakePng(), 200, headers: {'content-type': 'image/png'});
      }),
      prompt: '1girl, !macro:hair!, ||smile|smile||',
    );
    c.settings.chunks.add(PromptChunk(label: 'hair', expansion: 'long hair'));
    c.update((p) => p.quality = QualityPreset.none);
    await c.generate();
    expect(sent['input'], '1girl, long hair, smile');
    expect(c.history.single.params.prompt, '1girl, long hair, smile');
    expect(c.params.prompt, '1girl, !macro:hair!, ||smile|smile||');
    await finish(c);
  });

  group('参考图', () {
    testWidgets('Vibe：第一次编码，之后用内存和本地缓存', (tester) async {
      await tester.runAsync(() async {
        var encodes = 0;
        final generated = <Map<String, Object?>>[];
        final client = MockClient((request) async {
          switch (request.url.path) {
            case '/user/subscription':
              return _account();
            case '/ai/encode-vibe':
              encodes++;
              return http.Response.bytes([7, 7, 7], 200);
          }
          generated.add((jsonDecode(request.body) as Map)['parameters'] as Map<String, Object?>);
          return http.Response.bytes(fakePng(), 200, headers: {'content-type': 'image/png'});
        });
        final cache = VibeCache(Directory('${temp.path}/vibe'));
        final c = make(client, cache: cache);
        await c.refreshAccount();
        final image = await solidPng(64, 64);
        expect(await c.addVibeImage(image), true);
        expect(c.vibeNotice, isNull);
        expect(c.vibeEncoded(c.vibes.single), false);
        expect(c.cost!.anlas, 2);

        await c.generate();
        expect(c.error, isNull);
        expect(encodes, 1);
        expect(generated.last['reference_image_multiple'], [
          base64Encode([7, 7, 7]),
        ]);
        expect(generated.last['reference_strength_multiple'], [0.6]);
        expect(c.vibeEncoded(c.vibes.single), true);
        expect(c.cost!.anlas, 0);

        await c.generate();
        expect(encodes, 1);
        await finish(c);

        // 重开程序：同一张图从本地缓存读。
        final again = make(client, cache: cache);
        await again.addVibeImage(image);
        expect(again.vibeEncoded(again.vibes.single), true);
        await again.generate();
        expect(encodes, 1);
        await finish(again);
      });
    });

    testWidgets('V5 加 Vibe 时和官网一样换成 V4.5；有精准参考时只发精准参考', (tester) async {
      await tester.runAsync(() async {
        final generated = <Map<String, Object?>>[];
        final c = make(
          MockClient((request) async {
            if (request.url.path == '/user/subscription') return _account();
            expect(request.url.path, '/ai/generate-image');
            generated.add((jsonDecode(request.body) as Map)['parameters'] as Map<String, Object?>);
            return http.Response.bytes(fakePng(), 200, headers: {'content-type': 'image/png'});
          }),
        );
        c.update((p) => p.model = ImageModel.v5Full);
        await c.addVibeImage(await solidPng(64, 64));
        expect(c.params.model, ImageModel.v45Full);
        expect(c.vibes.length, 1);
        // V5 没有自己的 Vibe 组，换回去就看不到也不发。
        c.update((p) => p.model = ImageModel.v5Full);
        expect(c.vibes, isEmpty);
        expect(c.vibeNotice, isNull);
        await c.generate();
        expect(generated.last.containsKey('reference_image_multiple'), false);

        expect(await c.addPreciseImage(await solidPng(300, 200)), true);
        c.preciseRefs.single
          ..type = ReferenceType.character
          ..sameOutfit = true
          ..strength = 3;
        await c.generate();
        expect(c.error, isNull);
        final caption = (generated.last['director_reference_descriptions'] as List).single as Map;
        expect((caption['caption'] as Map)['base_caption'], 'character_mainoutfit');
        expect(generated.last['director_reference_strength_values'], [3]);
        expect(generated.last['director_reference_secondary_strength_values'], [0]);
        final sentImage = base64Decode(
          (generated.last['director_reference_images'] as List).single as String,
        );
        expect(await readImageSize(sentImage), preciseReferenceSize(300, 200, v5: true));

        // 服装参考只有 V5，别的模型和官网一样跳过，也不收费。
        c.preciseRefs.single.type = ReferenceType.costume;
        c.update((p) => p.model = ImageModel.v45Full);
        c.account = const AccountInfo(anlas: 100, tier: 1, active: true);
        expect(c.cost!.anlas, estimateCost(c.params, c.account)!.anlas);
        await c.generate();
        expect(c.error, isNull);
        expect(generated.last['director_reference_images'], isNull);
        await finish(c);
      });
    });

    testWidgets('V3：Vibe 单独一组，不编码，原图缩到 448×448 发；加精准参考会换到 V4.5', (tester) async {
      await tester.runAsync(() async {
        final generated = <Map<String, Object?>>[];
        final paths = <String>[];
        final c = make(
          MockClient((request) async {
            if (request.url.path == '/user/subscription') return _account();
            paths.add(request.url.path);
            if (request.url.path == '/ai/encode-vibe') return http.Response.bytes([7], 200);
            generated.add((jsonDecode(request.body) as Map)['parameters'] as Map<String, Object?>);
            return http.Response.bytes(fakePng(), 200, headers: {'content-type': 'image/png'});
          }),
          stream: true,
        );
        await c.addVibeImage(await solidPng(300, 200));
        expect(c.vibes.length, 1);
        c.update((p) => p.model = ImageModel.animeV3);
        expect(c.vibes, isEmpty);
        await c.addVibeImage(await solidPng(300, 200));
        // V3 不能用精准参考：和官网一样换成 V4.5 Curated，再换回 V3 时提示不会发送。
        await c.addPreciseImage(await solidPng(64, 64));
        expect(c.params.model, ImageModel.v45Curated);
        c.update((p) => p.model = ImageModel.animeV3);
        expect(c.vibeNotice, isNull);
        expect(c.preciseNotice, contains('不能用精准参考'));
        await c.generate();
        expect(c.error, isNull);
        // V3 没有实时预览，也不用编码。
        expect(paths, ['/ai/generate-image']);
        final sent = base64Decode((generated.last['reference_image_multiple'] as List).single);
        expect(await readImageSize(sent), (448, 448));
        expect(generated.last.containsKey('director_reference_images'), false);

        c.update((p) => p.model = ImageModel.v4Full);
        expect(c.vibeNotice, isNull);
        await c.generate();
        expect(paths.where((p) => p == '/ai/encode-vibe').length, 1);
        expect(generated.last['reference_image_multiple'], [
          base64Encode([7]),
        ]);
        await finish(c);
      });
    });
  });

  test('V4 新角色预填 lowres, aliasing；V3 不能加角色，换过去时收起位置编辑', () async {
    final c = make(MockClient((_) async => _account()));
    c.update((p) => p.model = ImageModel.v4Full);
    c.addCharacter(CharacterGender.female);
    expect(c.params.characters.single.uc, 'lowres, aliasing, ');
    c.setEditingPositions(true);
    expect(c.editingPositions, true);
    c.update((p) => p.switchModel(ImageModel.animeV3));
    expect(c.editingPositions, false);
    c.addCharacter(CharacterGender.male);
    expect(c.params.characters.length, 1);
    expect(c.params.activeCharacters, isEmpty);
    await finish(c);
  });

  testWidgets('有精准参考图时只能用标准档：请求换成完整模型，删掉后回到节省档', (tester) async {
    await tester.runAsync(() async {
      final models = <String>[];
      final c = make(
        MockClient((request) async {
          if (request.url.path == '/user/subscription') return _account();
          models.add((jsonDecode(request.body) as Map)['model'] as String);
          return http.Response.bytes(fakePng(), 200, headers: {'content-type': 'image/png'});
        }),
      );
      c.update((p) => p.switchModel(ImageModel.v5Full));
      expect(c.params.isMedium, true);
      await c.generate();
      expect(models.last, 'nai-diffusion-5-full-medium');

      expect(await c.addPreciseImage(await solidPng(300, 200)), true);
      expect(c.params.isMedium, false);
      expect(c.params.effort, Effort.medium);
      await c.generate();
      expect(c.error, isNull);
      expect(models.last, 'nai-diffusion-5-full');
      expect(c.selected!.params.effort, Effort.high);

      c.removePrecise(c.preciseRefs.single);
      expect(c.params.isMedium, true);
      await finish(c);
    });
  });

  test('标签补全：同时只发一个请求，中间打的字跳过，只查最新的', () async {
    final asked = <String>[];
    final gate = Completer<void>();
    final c = make(
      MockClient((request) async {
        if (request.url.path != '/ai/generate-image/suggest-tags') return _account();
        final q = request.url.queryParameters['prompt']!;
        asked.add(q);
        if (q == 'lo') await gate.future;
        return http.Response(
          jsonEncode({
            'tags': [
              {'tag': '${q}ng hair', 'count': 1},
            ],
          }),
          200,
        );
      }),
    );
    final first = c.suggestTags('lo');
    final skipped = c.suggestTags('lon');
    final latest = c.suggestTags('long');
    await Future<void>.delayed(Duration.zero);
    expect(asked, ['lo']);
    gate.complete();
    expect((await first).single.tag, 'long hair');
    expect(await skipped, isEmpty);
    expect((await latest).single.tag, 'longng hair');
    expect(asked, ['lo', 'long']);

    // 查过的直接用缓存；打得更长时先从缓存里筛。
    expect((await c.suggestTags('long')).single.tag, 'longng hair');
    expect(c.cachedTags('long h').map((t) => t.tag), ['long hair']);
    expect(asked, ['lo', 'long']);
    await finish(c);
  });

  group('图片工具', () {
    late List<http.Request> requests;
    late Uint8List result;

    MockClient tools() => MockClient((request) async {
      if (request.url.path == '/user/subscription') return _account();
      requests.add(request);
      final count =
          request.url.path == '/ai/augment-image' &&
              (jsonDecode(request.body) as Map)['req_type'] == 'bg-removal'
          ? 3
          : 1;
      return http.Response.bytes(
        _zip({for (var i = 0; i < count; i++) 'image_$i.png': result}),
        200,
        headers: {'content-type': 'application/zip'},
      );
    });

    Map<String, Object?> body(http.Request r) => jsonDecode(r.body) as Map<String, Object?>;
    String saved(HistoryEntry e) => e.file!.uri.pathSegments.last;

    testWidgets('增强、变体、放大、导演工具', (tester) async {
      await tester.runAsync(() async {
        requests = [];
        result = await solidPng(64, 64);
        final c = make(tools(), prompt: 'current prompt');
        final entry = HistoryEntry(
          params: GenerationParams(
            model: ImageModel.v45Full,
            steps: 28,
            prompt: 'old prompt',
            seed: 1,
          ),
          seed: 1,
          batchSize: 1,
          bytes: await solidPng(832, 1216),
        );

        await c.enhance(entry, strength: 0.5, noise: 0.1, scale: 1.5);
        expect(c.error, isNull);
        var sent = body(requests.last);
        var params = sent['parameters'] as Map;
        expect(sent['action'], 'img2img');
        expect(sent['input'], contains('current prompt'));
        expect((params['width'], params['height']), generationSizeFor(1248, 1824));
        expect(params['strength'], 0.5);
        expect(params['noise'], 0.1);
        expect(params['n_samples'], 1);
        expect(c.history.first.tool, '增强');

        // 变体带上现在的精准参考。
        expect(await c.addPreciseImage(await solidPng(300, 200)), true);
        await c.variations(entry);
        expect(c.error, isNull);
        sent = body(requests.last);
        params = sent['parameters'] as Map;
        expect(sent['input'], contains('old prompt'));
        expect(params['strength'], 0.8);
        expect(params['noise'], 0.1);
        // 官网一次出 3 张变体。
        expect(params['n_samples'], 3);
        expect(params['director_reference_images'], hasLength(1));
        // 和官网一样，这一批最前面放原图（共用原来的图，不另存），选中的是新图。
        expect(c.history.first.variationOriginal, true);
        expect(c.history.first.bytes, same(entry.bytes));
        expect(c.history.first.batch, same(c.history[1].batch));
        expect(c.history[1].tool, '变体');
        expect(c.selected, same(c.history[1]));

        // 原图是 V5 Full 节省档、又有精准参考：改用标准档。
        final medium = HistoryEntry(
          params: GenerationParams(
            model: ImageModel.v5Full,
            effort: Effort.medium,
            steps: 28,
            prompt: 'old prompt',
          ),
          seed: 1,
          batchSize: 1,
          bytes: await solidPng(832, 1216),
        );
        await c.variations(medium);
        expect(c.error, isNull);
        expect(body(requests.last)['model'], 'nai-diffusion-5-full');
        c.removePrecise(c.preciseRefs.single);

        await c.upscale(entry);
        expect(requests.last.url.path, '/ai/upscale');
        expect(c.history.first.tool, '放大');
        expect(saved(c.history.first), matches(r'^\d{8}_\d{6}_1(_\d+)?\.png$'));
        expect(c.history.first.width, 64);
        expect(c.history.first.hasParams, isTrue);

        expect(await c.sendToDirector(entry), true);
        expect(c.directorInput!.width, 832);
        // 官网导演工具里只能放大 1MP 以内的图（832×1216 是 1,011,712 像素，可以）。
        expect(c.directorUpscaleCost, 1);
        await c.addDirectorInput(await solidPng(1024, 1536), name: 'big.png');
        expect(c.directorUpscaleCost, isNull);
        c.removeDirectorInput(0);
        expect(c.directorInput!.width, 832);
        c.setDirectorTool(DirectorTool.emotion);
        c.directorParams
          ..emotion = Emotion.happy
          ..emotionPrompt = ' smile '
          ..emotionDefry = 2;
        await c.runDirectorTool();
        sent = body(requests.last);
        expect(sent['req_type'], 'emotion');
        expect(sent['prompt'], 'happy;;smile');
        expect(sent['defry'], 2);
        expect((sent['width'], sent['height']), (832, 1216));
        expect(c.history.first.toolParams?['emotion'], 'happy');

        // 放大跟着原图：导演工具的结果、外面拖进来的图都没有参数，生成的图有。
        final drawn = c.history.first;
        expect(drawn.original, same(entry));
        expect(drawn.hasParams, isFalse);
        // 原图的种子是 1，不写进文件名；重名的序号从 2 开始。
        expect(saved(drawn), matches(r'^\d{8}_\d{6}(_[2-9])?\.png$'));
        await c.upscale(drawn);
        expect((c.history.first.toolId, c.history.first.hasParams), ('upscale', false));
        await c.upscaleDirectorInput();
        expect((c.history.first.toolId, c.history.first.hasParams), ('upscale', true));
        expect(c.history.first.original, same(entry));
        await c.useResultAsInput(drawn);
        await c.upscaleDirectorInput();
        expect(c.history.first.original, same(drawn));
        expect(c.history.first.hasParams, isFalse);
        c.removeDirectorInput(0);
        await c.addDirectorInput(await solidPng(64, 64), name: 'upload.png');
        await c.upscaleDirectorInput();
        expect(c.error, isNull);
        expect((c.history.first.toolId, c.history.first.hasParams), ('upscale', false));
        expect(c.history.first.original, isNull);
        c.removeDirectorInput(0);
        // 变体批里放的那张原图也一样。
        await c.variations(drawn);
        expect(c.history.where((e) => e.variationOriginal).first.hasParams, isFalse);
        expect(c.history.firstWhere((e) => e.toolId == 'variations').hasParams, isTrue);

        // 小图按官网放大到约 1MP 再发。
        await c.addDirectorInput(await solidPng(512, 512), name: 'small.png');
        expect(c.directorUpscaleCost, 1);
        c.setDirectorTool(DirectorTool.lineArt);
        await c.runDirectorTool();
        expect(c.history.first.toolId, DirectorTool.lineArt.id);
        expect(c.history.first.original, isNull);
        expect(c.history.first.hasParams, isFalse);
        sent = body(requests.last);
        expect((sent['width'], sent['height']), (1024, 1024));
        c.removeDirectorInput(0);

        final before = c.history.length;
        c.setDirectorTool(DirectorTool.removeBackground);
        await c.runDirectorTool();
        expect(body(requests.last).containsKey('prompt'), false);
        expect(c.history.length, before + 3);
        expect(c.history.first.variants.length, 3);
        final names = c.history.take(3).map(saved).toSet();
        expect(names, hasLength(3));
        expect(names, everyElement(matches(r'^\d{8}_\d{6}(_[2-9])?\.png$')));
        expect(c.history.first.variant, '蒙版');
        expect(c.history.first.tool, '移除背景');
        await finish(c);
      });
    });

    testWidgets('移除背景的三张结果都记住原图，重读历史时只要文件还在就能查看', (tester) async {
      await tester.runAsync(() async {
        requests = [];
        result = _redPng(832, 1216);
        final store = HistoryStore(File('${temp.path}/history.json'));
        final c = make(tools(), historyStore: store);
        await c.generate();
        final source = c.history.single;
        expect(await c.sendToDirector(source), isTrue);
        c.settings
          ..filenameTemplateEnabled = true
          ..filenameTemplate = '{type}-{seed}-{index}';
        result = await solidPng(64, 64);
        c.setDirectorTool(DirectorTool.removeBackground);
        await c.runDirectorTool();
        expect(c.error, isNull);
        expect(c.selected!.file!.path, endsWith('bg-removal--1.png'));
        expect(c.selected!.variants, hasLength(3));
        expect(c.selected!.variants.map((e) => e.original), everyElement(same(source)));

        await c.flush();
        final restored = await store.load();
        expect(restored, hasLength(4));
        expect(restored.first.variants.map((e) => e.variantId), ['mask', 'generated', 'blend']);
        for (final e in restored.take(3)) {
          expect(e.original, same(restored.last));
          expect(e.hasParams, isFalse);
          expect(e.reusableTool, DirectorTool.removeBackground);
        }

        c.removeFromHistory(source);
        await finish(c);
        final remaining = await store.load();
        expect(remaining, hasLength(3));
        expect(remaining.map((e) => e.original?.file?.path), everyElement(source.file!.path));
        await source.file!.delete();
        final withoutSource = await store.load();
        expect(withoutSource, hasLength(3));
        expect(withoutSource.map((e) => e.original), everyElement(isNull));
        expect(withoutSource.map((e) => e.hasParams), everyElement(isFalse));
      });
    });

    testWidgets('像素修整独占出图流程，出图后保留原图和工具设置并允许继续生成', (tester) async {
      await tester.runAsync(() async {
        requests = [];
        result = _redPng(64, 64);
        final c = make(tools());
        const side = 128;
        final pixels = Uint8List(side * side * 4);
        for (var i = 0; i < side * side; i++) {
          pixels[i * 4] = (i % side ~/ 4 + i ~/ side ~/ 4).isEven ? 255 : 0;
          pixels[i * 4 + 3] = 255;
        }
        final source = HistoryEntry(
          params: GenerationParams(width: side, height: side),
          seed: 42,
          batchSize: 1,
          bytes: encodePng(pixels, side, side),
        );
        c.history.add(source);
        expect(await c.sendToDirector(source), isTrue);
        c.setDirectorTool(DirectorTool.pixelSnap);
        final pending = c.runDirectorTool();
        final during = (c.busy, c.awaitingImages, c.busyLabel);
        await Future.wait([
          c.generate(),
          c.enhance(source, strength: 0.5, noise: 0),
          c.variations(source),
          c.upscale(source),
          c.runDirectorTool(),
          pending,
        ]);
        expect(during, (true, true, '像素修整中'));
        expect(requests, isEmpty);
        expect(c.busy, isFalse);
        expect(c.awaitingImages, isFalse);
        expect(c.error, isNull);
        expect(c.history, hasLength(2));
        expect(c.selected, same(c.history.first));
        expect(c.history.first.original, same(source));
        expect(c.history.first.hasParams, isFalse);
        expect(c.history.first.reusableTool, DirectorTool.pixelSnap);
        final image = decodeCpuImage(await c.selected!.readBytes())!;
        expect(image.every((pixel) => pixel.a == 255), isTrue);

        await c.generate();
        expect(requests, hasLength(1));
        expect(c.history, hasLength(3));
        expect(c.history.first.batch, isNot(same(c.history[1].batch)));
        await finish(c);
      });
    });

    testWidgets('离线像素修整失败时不写入空图，清掉进度并恢复空闲', (tester) async {
      await tester.runAsync(() async {
        final c = make(MockClient((_) async => fail('本机修整不应发请求')));
        c.settings.apiKey = '';
        c.setDirectorTool(DirectorTool.pixelSnap);
        final blank = encodePng(Uint8List(64 * 64 * 4), 64, 64);
        await c.addDirectorInput(blank, name: 'blank.png');
        c.generationProgress = const DoneProgress();
        final pending = c.runDirectorTool();
        final during = (c.awaitingImages, c.generationProgress);
        await pending;
        expect(during, (true, null));
        expect(c.error, '这张图是全透明的');
        expect(c.history, isEmpty);
        expect(c.directorRunning, isFalse);
        expect(c.awaitingImages, isFalse);
        expect(c.generationProgress, isNull);
        await finish(c);
      });
    });

    testWidgets('聚焦重绘：框出的区域放大到约 1MP 重画，结果贴回画布', (tester) async {
      await tester.runAsync(() async {
        requests = [];
        result = _redPng(1024, 1024);
        final c = make(tools());
        await c.setBaseImage(await solidPng(512, 512, const Color(0xFF000000)));
        expect((c.params.width, c.params.height), (512, 512));
        // 64 × 64 格的画布上框出 (32,32) 起 32 × 32 格（256 × 256 像素），蒙版在中间。
        final mask = MaskGrid.forCanvas(512, 512)..stamp(48, 48, 6);
        c.setMask(mask, focusArea: (x: 32, y: 32, width: 32, height: 32));
        expect(c.baseImage!.focused, true);
        // 和官网一样，画布尺寸不变。
        expect((c.params.width, c.params.height), (512, 512));
        // 点数按实际发送的 1024×1024 算，不按 512×512 的画布。
        c.account = const AccountInfo(anlas: 100, tier: 1, active: true);
        final sent = c.params.copy()
          ..width = 1024
          ..height = 1024;
        expect(c.cost!.anlas, estimateCost(sent, c.account, action: GenerateAction.infill)!.anlas);
        expect(
          c.cost!.anlas,
          isNot(estimateCost(c.params, c.account, action: GenerateAction.infill)!.anlas),
        );
        await c.generate();
        expect(c.error, isNull);
        final params = body(requests.last)['parameters'] as Map;
        expect((params['width'], params['height']), (1024, 1024));
        expect(await readImageSize(base64Decode(params['image'] as String)), (1024, 1024));
        expect(await readImageSize(base64Decode(params['mask'] as String)), (1024, 1024));
        final entry = c.history.single;
        expect((entry.width, entry.height), (512, 512));
        expect(entry.tool, '聚焦重绘');
        final bytes = await entry.readBytes();
        expect(await readImageSize(bytes), (512, 512));
        expect(await redAt(bytes, 384, 384), 255);
        expect(await redAt(bytes, 50, 50), 0);
        expect(await redAt(bytes, 250, 250), 0);
        expect(seedFromPng(bytes), 3);

        c.clearMask();
        expect(c.baseImage!.focused, false);
        expect(c.baseImage!.focusArea, isNull);
        await finish(c);
      });
    });
  });

  test('换模型：照官网换成那个模型上次的设置，提示词共用；采样器记住各自的噪声调度', () async {
    final c = make(MockClient((_) async => _account()));
    c.params
      ..prompt = 'shared'
      ..steps = 30
      ..width = 1024
      ..height = 1024;
    // 一开始是 V4.5 Full。没用过的模型用它的默认设置。
    c.switchModel(ImageModel.v5Curated);
    expect(c.params.steps, 23);
    expect(c.params.scale, ImageModel.v5Curated.defaultScale);
    expect((c.params.width, c.params.height), (832, 1216));
    expect(c.params.prompt, 'shared');
    c.update((p) => p.steps = 12);
    c.switchModel(ImageModel.v45Full);
    expect(c.params.steps, 30);
    expect((c.params.width, c.params.height), (1024, 1024));
    c.switchModel(ImageModel.v5Curated);
    expect(c.params.steps, 12);
    // 存进了设置，下次打开还在。
    expect(c.settings.modelParams['nai-diffusion-4-5-full']!['steps'], 30);

    c.update((p) => p.noiseSchedule = NoiseSchedule.exponential);
    c.setSampler(Sampler.dpmpp2mSde);
    expect(c.params.noiseSchedule, NoiseSchedule.karras);
    c.setSampler(Sampler.dpmpp2m);
    expect(c.params.noiseSchedule, NoiseSchedule.exponential);
    c.update((p) => p.noiseSchedule = NoiseSchedule.polyexponential);
    c.setSampler(Sampler.eulerAncestral);
    expect(c.params.noiseSchedule, NoiseSchedule.exponential);
    c.setSampler(Sampler.dpmpp2m);
    expect(c.params.noiseSchedule, NoiseSchedule.polyexponential);
    await finish(c);
  });

  test('导入参数：按勾选的项填，选择会记住；设置才换模型，张数不导入', () async {
    final c = make(MockClient((_) async => _account()));
    c.params
      ..prompt = 'mine'
      ..negativePrompt = 'my uc'
      ..steps = 28
      ..nSamples = 2;
    final data = ImportedMetadata(
      params: GenerationParams(
        model: ImageModel.v4Full,
        prompt: '[theirs],{x}',
        negativePrompt: 'their uc',
        steps: 12,
        nSamples: 4,
      ),
      seed: 99,
      vibes: [],
      hasCharacters: false,
    );
    expect(c.importOptions.settings, false);
    c.applyImport(data, ImportOptions(uc: false, seed: true, clean: true));
    expect(c.params.prompt, 'theirs, x');
    expect(c.params.negativePrompt, 'my uc');
    expect(c.params.steps, 28);
    expect(c.params.model, ImageModel.v45Full);
    expect(c.params.seed, 99);
    expect(c.paramsVersion, 1);
    expect(c.importOptions.clean, true);

    c.applyImport(data, ImportOptions(prompt: false, uc: false, characters: false, settings: true));
    expect(c.params.steps, 12);
    expect(c.params.model, ImageModel.v4Full);
    // 张数不导入：换到 V4 Full 后用它自己存的张数（没用过就是默认的 1），和官网一样。
    expect(c.params.nSamples, 1);

    // 老模型的图不导入设置和种子。
    final old = ImportedMetadata(
      params: GenerationParams(steps: 40),
      seed: 5,
      vibes: [],
      hasCharacters: false,
      deprecated: true,
    );
    // 种子也按模型分开存（官网也是），换到 V4 Full 后是它自己的种子。
    final seedBefore = c.params.seed;
    c.applyImport(old, ImportOptions(settings: true, seed: true));
    expect(c.params.steps, 12);
    expect(c.params.seed, seedBefore);
    await finish(c);
  });

  test('导入参数：角色可以追加，超过上限时截断并提示', () async {
    final c = make(MockClient((_) async => _account()));
    c.params.model = ImageModel.v45Full;
    c.params.characters = [for (var i = 0; i < 5; i++) CharacterPrompt(prompt: 'mine $i')];
    final data = ImportedMetadata(
      params: GenerationParams(
        model: ImageModel.v45Full,
        characters: [
          CharacterPrompt(prompt: 'a'),
          CharacterPrompt(prompt: 'b'),
        ],
      ),
      seed: null,
      vibes: [],
      hasCharacters: true,
    );
    final notices = c.applyImport(data, ImportOptions(appendCharacters: true));
    expect(c.params.characters.length, 6);
    expect(c.params.characters.last.prompt, 'a');
    expect(notices.single, contains('最多 6 个角色'));
    c.applyImport(data, ImportOptions());
    expect(c.params.characters.map((e) => e.prompt), ['a', 'b']);
    await finish(c);
  });

  test('钉图板：钉上、放在右下角、满 50 张不让钉、从历史移除时一起拿掉', () async {
    final c = make(MockClient((_) async => _account()));
    HistoryEntry entry() =>
        HistoryEntry(params: GenerationParams(), seed: 1, batchSize: 1, bytes: Uint8List(0));
    final a = entry(), b = entry();
    c.history.addAll([a, b]);
    expect(c.hasPins, false);
    c.togglePin(a);
    expect(c.isPinned(a), true);
    expect(c.hasPins, true);
    // 和官网一样从板子右下角开始放：x = 1680 - 416，底边贴着 920。
    final first = c.activeBoard.pins.first;
    expect((first.x, first.y + first.height), (1680 - 416, 920));
    c.togglePin(b);
    // 832 × 1216 的图叠不下第二张，和官网一样放到左边一列（间隔 48）。
    final second = c.activeBoard.pins.last;
    expect(second.x, first.x - 416 - 48);
    expect(second.y + second.height, 920);
    c.addArrow(ArrowEnd.item(first.id), ArrowEnd.item(second.id));
    expect(c.activeBoard.arrows.length, 1);
    // 拿掉一张图时连着它的箭头一起拿掉。
    c.removeFromHistory(b);
    expect(c.isPinned(b), false);
    expect(c.activeBoard.arrows, isEmpty);
    c.togglePin(a);
    expect(c.hasPins, false);

    for (var i = 0; i < pinBoardLimit; i++) {
      c.togglePin(entry());
    }
    expect(c.activeBoard.pins.length, pinBoardLimit);
    c.togglePin(entry());
    expect(c.activeBoard.pins.length, pinBoardLimit);
    expect(c.error, contains('钉满'));

    c.addBoard();
    expect(c.pinBoards.length, 2);
    expect(c.activeBoard.name, '钉图板 2');
    expect(c.activeBoard.items, isEmpty);
    c.deleteBoard(c.activeBoardId);
    expect(c.pinBoards.length, 1);
    await finish(c);
  });

  test('标签建议有缓存，查不到时返回空', () async {
    var calls = 0;
    final c = make(
      MockClient((request) async {
        if (request.url.path == '/user/subscription') return _account();
        calls++;
        if (request.url.queryParameters['prompt'] == 'bad') return http.Response('', 500);
        return http.Response(
          jsonEncode({
            'tags': [
              {'tag': 'long hair', 'count': 10},
            ],
          }),
          200,
        );
      }),
    );
    expect((await c.suggestTags('long')).single.tag, 'long hair');
    await c.suggestTags('long');
    expect(calls, 1);
    expect(await c.suggestTags('bad'), isEmpty);
    await finish(c);
  });
}

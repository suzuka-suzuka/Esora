import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:esora/api/generation.dart';
import 'package:esora/api/nai_client.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/generation_progress.dart';
import 'package:esora/l10n/language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'msgpack_test.dart' show encodeMsgpack, frame;
import 'png_metadata_test.dart' show fakePng;
import 'support/test_stores.dart';

class _SlowStore extends Fake implements ImageStore {
  final started = Completer<void>();
  final release = Completer<void>();
  final saved = <Uint8List>[];

  @override
  Future<File> save(Uint8List bytes, {required int? seed, DateTime? time, String? name}) async {
    if (!started.isCompleted) started.complete();
    await release.future;
    saved.add(bytes);
    return File('$seed.png');
  }
}

void main() {
  late GenerateController c;
  late _SlowStore store;
  late StreamController<List<int>> frames;
  late Future<void> run;

  setUp(() async {
    store = _SlowStore();
    final listening = Completer<void>();
    frames = StreamController(onListen: () => listening.complete());
    final client = MockClient.streaming((request, body) async {
      await body.drain<void>();
      if (request.url.path == '/user/subscription') {
        return http.StreamedResponse(Stream.value(utf8.encode('{}')), 200);
      }
      expect(request.url.path, '/ai/generate-image-stream');
      return http.StreamedResponse(
        frames.stream,
        200,
        headers: {'content-type': 'application/x-msgpack'},
      );
    });
    c = GenerateController(
      settings: AppSettings(
        baseUrl: 'relay.example.com',
        apiKey: 'k',
        params: GenerationParams(
          model: ImageModel.v45Full,
          prompt: 'rain',
          nSamples: 2,
          steps: 25,
          seed: 40,
        ),
      ),
      settingsStore: MemorySettingsStore(),
      imageStore: store,
      clientFactory: (s) => NaiClient(baseUrl: s.baseUrl, apiKey: s.apiKey, httpClient: client),
    );
    run = c.generate();
    await listening.future;
  });

  tearDown(() async {
    if (!store.release.isCompleted) store.release.complete();
    await frames.close();
    await run;
    await c.flush();
    c.dispose();
  });

  Future<void> send(int sample, Uint8List image, {int? step}) async {
    frames.add(
      frame(
        encodeMsgpack({
          'event_type': step == null ? 'final' : 'intermediate',
          'samp_ix': sample,
          'step_ix': step ?? 24,
          'image': image,
        }),
      ),
    );
    await Future<void>.delayed(Duration.zero);
  }

  test('各位置独立换帧，单图只跟随首张未完成图的新步骤，保存期间持续显示成品', () async {
    final batch = c.live!;
    expect(c.showingGeneration, isTrue);
    expect(c.pendingCount, 2);
    expect(batch.shown, 0);
    expect(batch.current.step, isNull);
    expect(batch.current.result, isNull);
    await send(0, Uint8List.fromList([4]), step: 4);
    expect(batch.current.step, isNull);
    expect(c.generationProgress, isNull);

    await send(1, Uint8List.fromList([16]), step: 9);
    expect(batch.shown, 0);
    expect(batch.current.step, isNull);
    expect(batch.frames[1].step, [16]);
    await send(0, Uint8List.fromList([7]), step: 7);
    expect(batch.current.step, [7]);
    expect((c.generationProgress as StreamingProgress).value, 0.15);
    await send(0, Uint8List.fromList([6]), step: 6);
    expect(batch.current.step, [7]);
    await send(0, Uint8List.fromList([8]), step: 8);
    expect(batch.current.step, [8]);
    expect(batch.frames[1].step, [16]);

    final first = fakePng(comment: {'seed': 91});
    final second = fakePng(comment: {'seed': 92});
    await send(0, first);
    expect(batch.shown, 0);
    expect(batch.current.result, first);
    expect(batch.current.step, [8]);
    expect((c.generationProgress as StreamingProgress).value, 0.6);
    await send(1, Uint8List.fromList([17]), step: 11);
    expect(batch.shown, 1);
    expect(batch.current.step, [17]);
    expect(batch.current.result, isNull);
    await send(0, Uint8List.fromList([9]), step: 22);
    await send(0, second);
    expect(batch.frames[0].result, first);
    expect(batch.frames[0].step, [8]);
    expect((c.generationProgress as StreamingProgress).value, 0.65);

    await send(1, second);
    await frames.close();
    await store.started.future;
    expect(c.generationProgress, isA<DoneProgress>());
    expect(c.awaitingImages, isFalse);
    expect(c.showingGeneration, isTrue);
    expect(c.live, same(batch));
    expect(batch.frames.map((f) => f.result), [first, second]);
    expect(c.history, isEmpty);

    store.release.complete();
    await run;
    expect(c.error, isNull);
    expect(c.live, isNull);
    expect(c.selected, c.history.first);
    expect(c.history.map((entry) => entry.seed), [91, 92]);
    expect(c.history.map((entry) => entry.index), [0, 1]);
    expect(c.history.every((entry) => entry.batch == batch.id), isTrue);
    expect(store.saved, [first, second]);
  });

  test('第一步之前服务端报错，清掉整批占位', () async {
    expect(c.pendingBatch, isTrue);
    frames.add(frame(encodeMsgpack({'event_type': 'error', 'message': 'failed'})));
    await frames.close();
    await run;
    expect(c.error, tr.generationFailed('failed'));
    expect(c.live, isNull);
    expect(c.generationProgress, isNull);
    expect(c.awaitingImages, isFalse);
    expect(c.history, isEmpty);
    expect(store.started.isCompleted, isFalse);
  });

  test('只收到预览就中断，不留下占位、进度或历史记录', () async {
    await send(0, Uint8List.fromList([1]), step: 9);
    expect(c.live!.current.step, [1]);
    await frames.close();
    await run;
    expect(c.error, tr.streamInterrupted);
    expect(c.live, isNull);
    expect(c.showingGeneration, isFalse);
    expect(c.followingGeneration, isFalse);
    expect(c.generationProgress, isNull);
    expect(c.history, isEmpty);
    expect(store.saved, isEmpty);
  });

  for (final interrupted in [true, false]) {
    test('第二张先完成后${interrupted ? '中断' : '报错'}，只保留这一张和它的原批次索引', () async {
      final id = c.live!.id;
      final second = fakePng();
      await send(0, Uint8List.fromList([2]), step: 8);
      await send(1, second);
      expect(c.live!.shown, 0);
      expect(c.live!.frames[1].result, second);
      store.release.complete();
      if (!interrupted) {
        frames.add(frame(encodeMsgpack({'event_type': 'error', 'message': 'failed'})));
      }
      await frames.close();
      await run;
      expect(c.error, interrupted ? tr.streamInterrupted : tr.generationFailed('failed'));
      expect(c.live, isNull);
      expect(c.generationProgress, isNull);
      expect(c.followingGeneration, isFalse);
      expect(store.saved, [second]);
      final result = c.history.single;
      expect(result.batch, same(id));
      expect(result.index, 1);
      expect(result.seed, 41);
      expect(c.selected, result);
    });
  }
}

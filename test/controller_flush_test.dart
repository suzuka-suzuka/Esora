import 'dart:async';
import 'dart:io';

import 'package:esora/api/generation.dart';
import 'package:esora/api/references.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/vibe_store.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_stores.dart';

class _SlowSettings extends MemorySettingsStore {
  final release = Completer<void>();
  int writes = 0;

  @override
  Future<void> save(AppSettings settings) async {
    writes++;
    await release.future;
    await super.save(settings);
  }
}

class _SlowVibes extends Fake implements VibeStore {
  @override
  final initial = <String, List<VibeReference>>{};

  final release = Completer<void>();
  int writes = 0;

  @override
  Future<void> save(Map<String, List<VibeReference>> groups) {
    writes++;
    return release.future;
  }
}

void main() {
  test('后台保存已经开始时，flush 返回后能立即读到完整的设置文件', () async {
    final dir = Directory.systemTemp.createTempSync('esora_flush_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File.fromUri(dir.uri.resolve('settings.json'));
    final store = SettingsStore(file);
    final controller = GenerateController(
      settings: AppSettings(params: GenerationParams(prompt: 'sky')),
      settingsStore: store,
      imageStore: UnusedImageStore(),
    );
    addTearDown(controller.dispose);

    final writing = controller.save();
    // 即使断言失败，清理目录前也要确保写入已经结束。
    addTearDown(() => writing);
    await controller.flush();
    expect(file.existsSync(), isTrue);
    expect(File('${file.path}.tmp').existsSync(), isFalse);
    expect((await store.load()).params.prompt, 'sky');
  });

  for (final settingsFirst in [true, false]) {
    final slower = settingsFirst ? 'Vibe' : '设置';
    testWidgets('两种保存都已触发，flush 要等较慢的 $slower 写完且不重复保存', (tester) async {
      final settings = _SlowSettings();
      final vibes = _SlowVibes();
      final controller = GenerateController(
        settings: AppSettings(params: GenerationParams(model: ImageModel.v45Full)),
        settingsStore: settings,
        imageStore: UnusedImageStore(),
        vibeStore: vibes,
      );
      addTearDown(controller.dispose);
      controller.update((p) => p.prompt = 'sky');
      controller.addVibes([VibeReference()]);
      await tester.pump(const Duration(seconds: 1));
      expect((settings.writes, vibes.writes), (1, 1));

      var flushed = false;
      final done = controller.flush().then((_) => flushed = true);
      await tester.pump();
      expect(flushed, isFalse);
      final first = settingsFirst ? settings.release : vibes.release;
      final last = settingsFirst ? vibes.release : settings.release;
      first.complete();
      await tester.pump();
      expect(flushed, isFalse);
      last.complete();
      await done;
      expect((await settings.load()).params.prompt, 'sky');
      expect((settings.writes, vibes.writes), (1, 1));
    });
  }

  testWidgets('flush 在防抖到期前立即保存，写完后原计时器不会再触发', (tester) async {
    final settings = _SlowSettings();
    final controller = GenerateController(
      settings: AppSettings(),
      settingsStore: settings,
      imageStore: UnusedImageStore(),
    );
    addTearDown(controller.dispose);
    controller.settingsChanged();
    var flushed = false;
    final done = controller.flush().then((_) => flushed = true);
    await tester.pump();
    expect(settings.writes, 1);
    expect(flushed, isFalse);
    settings.release.complete();
    await done;
    await tester.pump(const Duration(seconds: 1));
    expect(settings.writes, 1);
  });
}

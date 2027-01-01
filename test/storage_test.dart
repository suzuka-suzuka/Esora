import 'dart:io';
import 'dart:typed_data';

import 'package:esora/api/generation.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/save_location.dart';
import 'package:esora/core/settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;

  setUp(() async => temp = await Directory.systemTemp.createTemp('esora_test_'));
  tearDown(() async => temp.delete(recursive: true));

  group('SettingsStore', () {
    test('没有文件时用默认值', () async {
      final store = SettingsStore(File('${temp.path}/settings.json'));
      final settings = await store.load();
      expect(settings.baseUrl, '');
      expect(settings.isConnectionSet, false);
      expect(settings.proxyMode, ProxyMode.system);
    });

    test('安卓忽略旧版代理设置，下次保存时不再写入代理模式和地址', () async {
      debugSupportsProxySettings = false;
      addTearDown(() => debugSupportsProxySettings = null);
      final file = File('${temp.path}/settings.json');
      final store = SettingsStore(file);
      expect((await store.load()).proxyMode, ProxyMode.none);
      for (final mode in ProxyMode.values) {
        await file.writeAsString(
          '{"proxyMode":"${mode.name}","proxyAddress":"127.0.0.1:7890","apiKey":"test"}',
        );
        final settings = await store.load();
        expect(settings.proxyMode, ProxyMode.none);
        expect(settings.proxyAddress, isEmpty);
        await store.save(settings);
        expect(await file.readAsString(), isNot(contains('"proxy')));
        expect((await store.load()).apiKey, 'test');
      }
    });

    test('存了再读回来一样', () async {
      final store = SettingsStore(File('${temp.path}/sub/settings.json'));
      await store.save(
        AppSettings(
          baseUrl: 'https://relay.example.com',
          apiKey: 'skr_x',
          proxyMode: ProxyMode.manual,
          proxyAddress: '127.0.0.1:7890',
          params: GenerationParams(prompt: '1girl', seed: 5),
        ),
      );
      final back = await store.load();
      expect(back.baseUrl, 'https://relay.example.com');
      expect(back.apiKey, 'skr_x');
      expect(back.proxyMode, ProxyMode.manual);
      expect(back.proxyAddress, '127.0.0.1:7890');
      expect(back.params.prompt, '1girl');
      expect(back.params.seed, 5);
      expect(back.isConnectionSet, true);
      expect(File('${temp.path}/sub/settings.json.tmp').existsSync(), false);
    });

    test('文件坏了就挪开，用默认值', () async {
      final file = File('${temp.path}/settings.json')..writeAsStringSync('{oops');
      final settings = await SettingsStore(file).load();
      expect(settings.apiKey, '');
      expect(File('${file.path}.broken').existsSync(), true);
    });
  });

  group('ImageStore', () {
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]);

    test('直接存进图片文件夹，文件名是日期_时分秒_种子，重名加序号', () async {
      final root = Directory('${temp.path}/images');
      final store = ImageStore(root);
      final time = DateTime(2026, 12, 6, 9, 5, 3);
      final a = await store.save(png, seed: 42, time: time);
      final b = await store.save(png, seed: 42, time: time);
      final named = await store.save(png, seed: 42, time: time, name: 'rain s-42');
      final sep = Platform.pathSeparator;
      expect(a.path, '${root.path}${sep}20261206_090503_42.png');
      expect(b.path, '${root.path}${sep}20261206_090503_42_2.png');
      expect(named.path, '${root.path}${sep}rain s-42.png');
      // 导演工具的结果没有种子。
      final c = await store.save(png, seed: null, time: time);
      final d = await store.save(png, seed: null, time: time);
      expect(c.path, '${root.path}${sep}20261206_090503.png');
      expect(d.path, '${root.path}${sep}20261206_090503_2.png');
      expect(await a.readAsBytes(), png);
    });

    test('按文件头认格式', () {
      expect(imageExtension(png), 'png');
      expect(imageExtension(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])), 'jpg');
      expect(
        imageExtension(Uint8List.fromList([...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WEBP'.codeUnits])),
        'webp',
      );
    });
  });

  test('另存为到「下载」时重名加序号', () {
    final dir = Directory.systemTemp.createTempSync('esora_save_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final sep = Platform.pathSeparator;
    expect(freeFilePath(dir.path, 'a.png'), '${dir.path}${sep}a.png');
    File('${dir.path}${sep}a.png').writeAsStringSync('x');
    expect(freeFilePath(dir.path, 'a.png'), '${dir.path}${sep}a (2).png');
    File('${dir.path}${sep}a (2).png').writeAsStringSync('x');
    expect(freeFilePath(dir.path, 'a.png'), '${dir.path}${sep}a (3).png');
    expect(freeFilePath(dir.path, 'noext'), '${dir.path}${sep}noext');
  });
}

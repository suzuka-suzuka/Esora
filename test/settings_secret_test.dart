import 'dart:convert';
import 'dart:io';

import 'package:esora/core/secret_box.dart';
import 'package:esora/core/settings.dart';
import 'package:flutter_test/flutter_test.dart';

/// 测试用：倒过来写再加前缀，[failSeal] 时加密失败，[failOpen] 时解不开。
class _FakeBox implements SecretBox {
  bool failSeal = false;
  bool failOpen = false;
  int seals = 0;
  int opens = 0;

  @override
  Future<String?> seal(String plain) async {
    seals++;
    return failSeal ? null : 'x:${plain.split('').reversed.join()}';
  }

  @override
  Future<String?> open(String sealed) async {
    opens++;
    return failOpen || !sealed.startsWith('x:')
        ? null
        : sealed.substring(2).split('').reversed.join();
  }
}

void main() {
  late Directory temp;
  late File file;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('esora_secret_');
    file = File('${temp.path}${Platform.pathSeparator}settings.json');
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Map<String, Object?> onDisk() => jsonDecode(file.readAsStringSync()) as Map<String, Object?>;

  test('密钥加密后写进文件，读回来是明文', () async {
    final box = _FakeBox();
    final store = SettingsStore(file, secrets: box);
    await store.save(AppSettings(baseUrl: 'https://relay.example', apiKey: 'skr_abc'));

    final json = onDisk();
    expect(json.containsKey('apiKey'), isFalse);
    expect(json['apiKeyEncrypted'], 'x:cba_rks');
    expect(file.readAsStringSync(), isNot(contains('skr_abc')));
    expect(json['baseUrl'], 'https://relay.example');

    final back = await SettingsStore(file, secrets: box).load();
    expect(back.apiKey, 'skr_abc');
    expect(back.apiKeyUnreadable, isFalse);
  });

  test('代理地址只有带用户名密码时才加密', () async {
    final store = SettingsStore(file, secrets: _FakeBox());
    await store.save(AppSettings(apiKey: 'k', proxyAddress: '127.0.0.1:7890'));
    expect(onDisk()['proxyAddress'], '127.0.0.1:7890');

    await store.save(AppSettings(apiKey: 'k', proxyAddress: 'http://u:p@h:1'));
    final json = onDisk();
    expect(json.containsKey('proxyAddress'), isFalse);
    expect(json['proxyAddressEncrypted'], isA<String>());
    expect((await store.load()).proxyAddress, 'http://u:p@h:1');
  });

  test('安卓读取旧设置只解密服务密钥，保存时移除加密代理地址', () async {
    final box = _FakeBox();
    await SettingsStore(file, secrets: box).save(
      AppSettings(apiKey: 'secret', proxyMode: ProxyMode.manual, proxyAddress: 'http://u:p@h:1'),
    );
    expect(onDisk()['proxyAddressEncrypted'], isA<String>());
    debugSupportsProxySettings = false;
    addTearDown(() => debugSupportsProxySettings = null);
    final store = SettingsStore(file, secrets: box);
    final settings = await store.load();
    expect(box.opens, 1);
    expect(settings.apiKey, 'secret');
    expect(settings.proxyMode, ProxyMode.none);
    expect(settings.proxyAddress, isEmpty);
    await store.save(settings);
    expect(onDisk().containsKey('proxyAddressEncrypted'), isFalse);
    expect(onDisk()['apiKeyEncrypted'], 'x:terces');
  });

  test('空密钥不加密', () async {
    await SettingsStore(file, secrets: _FakeBox()).save(AppSettings());
    expect(onDisk()['apiKey'], '');
    expect(onDisk().containsKey('apiKeyEncrypted'), isFalse);
  });

  test('旧版明文的密钥读进来后马上加密存回去', () async {
    file.writeAsStringSync(jsonEncode({'baseUrl': 'https://r', 'apiKey': 'skr_old'}));
    final settings = await SettingsStore(file, secrets: _FakeBox()).load();
    expect(settings.apiKey, 'skr_old');
    final json = onDisk();
    expect(json.containsKey('apiKey'), isFalse);
    expect(json['apiKeyEncrypted'], 'x:dlo_rks');
  });

  test('解不开时密钥为空并标出来，其他设置照常', () async {
    final box = _FakeBox();
    await SettingsStore(
      file,
      secrets: box,
    ).save(AppSettings(baseUrl: 'https://r', apiKey: 'skr_a'));
    box.failOpen = true;
    final settings = await SettingsStore(file, secrets: box).load();
    expect(settings.apiKey, '');
    expect(settings.apiKeyUnreadable, isTrue);
    expect(settings.baseUrl, 'https://r');
  });

  test('加密失败时照旧明文存，不丢密钥', () async {
    final box = _FakeBox()..failSeal = true;
    await SettingsStore(file, secrets: box).save(AppSettings(apiKey: 'skr_a'));
    expect(onDisk()['apiKey'], 'skr_a');
  });

  test('密钥没变时不重新加密', () async {
    final box = _FakeBox();
    final store = SettingsStore(file, secrets: box);
    final settings = AppSettings(apiKey: 'skr_a');
    await store.save(settings);
    await store.save(settings);
    expect(box.seals, 1);
    settings.apiKey = 'skr_b';
    await store.save(settings);
    expect(box.seals, 2);
  });

  test('没有加密办法时照旧明文存', () async {
    await SettingsStore(file).save(AppSettings(apiKey: 'skr_a'));
    expect(onDisk()['apiKey'], 'skr_a');
    expect((await SettingsStore(file).load()).apiKey, 'skr_a');
  });

  test('连着保存几次：一次写完再写下一次，最后文件里是最后一次的内容', () async {
    final store = SettingsStore(file, secrets: _FakeBox());
    final settings = AppSettings(apiKey: 'skr_1');
    final saves = <Future<void>>[];
    for (var i = 1; i <= 5; i++) {
      settings.apiKey = 'skr_$i';
      saves.add(store.save(settings));
    }
    await Future.wait(saves);
    expect(onDisk()['apiKeyEncrypted'], 'x:5_rks');
    expect(File('${file.path}.tmp').existsSync(), false);
  });

  group('DPAPI', () {
    test('加密再解开得到原文，每次加密结果不同', () {
      final box = DpapiSecretBox();
      final a = box.sealSync('skr_密钥🔑')!;
      final b = box.sealSync('skr_密钥🔑')!;
      expect(a, isNot(contains('skr_')));
      expect(a, isNot(b));
      expect(box.openSync(a), 'skr_密钥🔑');
      expect(box.openSync(b), 'skr_密钥🔑');
      expect(box.openSync(box.sealSync('')!), '');
    });

    test('被改过或不是加密结果时解不开', () {
      final box = DpapiSecretBox();
      final sealed = base64Decode(box.sealSync('skr_abc')!);
      sealed[sealed.length - 1] ^= 0xFF;
      expect(box.openSync(base64Encode(sealed)), isNull);
      expect(box.openSync('不是 base64'), isNull);
      expect(box.openSync(base64Encode(utf8.encode('skr_abc'))), isNull);
    });
  }, skip: !Platform.isWindows);
}

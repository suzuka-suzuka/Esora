import 'dart:convert';
import 'dart:io';

import 'package:esora/api/proxy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  group('ProxyServer.parse', () {
    test('主机:端口，可带 http://、末尾斜杠和空格', () {
      expect(ProxyServer.parse(' 127.0.0.1:7890 '), const ProxyServer('127.0.0.1', 7890));
      expect(ProxyServer.parse('http://localhost:10809/'), const ProxyServer('localhost', 10809));
      expect(ProxyServer.parse('HTTP://[::1]:7890').host, '::1');
      expect(ProxyServer.parse('[::1]:7890').label, '[::1]:7890');
    });

    test('用户名和密码：解开百分号编码，密码里可以有 @', () {
      final p = ProxyServer.parse('http://me:p%40ss@proxy.lan:8080');
      expect(p, const ProxyServer('proxy.lan', 8080, username: 'me', password: 'p@ss'));
      expect(p.label, 'proxy.lan:8080');
      expect(p.directive, 'PROXY me:p@ss@proxy.lan:8080');
      expect(ProxyServer.parse('me:a@b@h:1').password, 'a@b');
    });

    test('填错时给中文说明', () {
      String why(String text) {
        try {
          ProxyServer.parse(text);
        } on FormatException catch (e) {
          return e.message;
        }
        fail('$text 应该报错');
      }

      expect(why(''), contains('还没填'));
      expect(why('127.0.0.1'), contains('要带端口'));
      expect(why('socks5://127.0.0.1:7891'), contains('SOCKS'));
      expect(why('https://127.0.0.1:7890'), contains('只支持 HTTP'));
      expect(why('127.0.0.1:70000'), contains('65535'));
      expect(why('127.0.0.1:0'), contains('65535'));
      expect(why('me@127.0.0.1:7890'), contains('用户名和密码'));
      expect(why('a b:7890'), contains('格式不对'));
    });
  });

  group('SystemProxy.fromRegistry', () {
    test('没开代理就是空的；开着 PAC 记下来', () {
      expect(SystemProxy.fromRegistry(enabled: false, server: '127.0.0.1:7890').isEmpty, true);
      expect(SystemProxy.fromRegistry(enabled: true, server: '').isEmpty, true);
      final pac = SystemProxy.fromRegistry(enabled: false, autoConfigUrl: 'http://x/proxy.pac');
      expect(pac.isEmpty, true);
      expect(pac.autoConfig, true);
    });

    test('所有协议共用一个代理（Clash、v2rayN 的写法）', () {
      final p = SystemProxy.fromRegistry(
        enabled: true,
        server: '127.0.0.1:7890',
        override: 'localhost;127.*;192.168.*;*.lan;<local>',
      );
      const expected = ProxyServer('127.0.0.1', 7890);
      expect(p.serverFor(Uri.parse('https://image.novelai.net/x')), expected);
      expect(p.serverFor(Uri.parse('http://relay.example.com')), expected);
      expect(p.serverFor(Uri.parse('http://192.168.1.5:8787')), isNull);
      expect(p.serverFor(Uri.parse('http://NAS.LAN')), isNull);
      expect(p.serverFor(Uri.parse('http://nas')), isNull);
    });

    test('按协议分开写：SOCKS 和写坏的项跳过', () {
      final p = SystemProxy.fromRegistry(
        enabled: true,
        server: 'http=127.0.0.1:1080;https=http://127.0.0.1:1081;socks=127.0.0.1:1082;ftp=x',
      );
      expect(p.serverFor(Uri.parse('http://a.com')), const ProxyServer('127.0.0.1', 1080));
      expect(p.serverFor(Uri.parse('https://a.com')), const ProxyServer('127.0.0.1', 1081));
      final socksOnly = SystemProxy.fromRegistry(enabled: true, server: 'socks=127.0.0.1:1082');
      expect(socksOnly.isEmpty, true);
    });

    test('在 Windows 上能读出来（不管有没有开代理都不报错）', () {
      expect(SystemProxy.read, returnsNormally);
    });
  });

  group('proxyFor', () {
    final novelai = Uri.parse('https://image.novelai.net/ai/generate-image');
    SystemProxy clash() => SystemProxy.fromRegistry(enabled: true, server: '127.0.0.1:7890');
    SystemProxy nothing() => const SystemProxy();

    test('本机地址总是直连', () {
      for (final host in ['localhost', '127.0.0.1', '127.8.8.8', '[::1]']) {
        final uri = Uri.parse('http://$host:8787/x');
        expect(proxyFor(uri, ProxyMode.manual, '127.0.0.1:7890'), isNull, reason: host);
        expect(proxyFor(uri, ProxyMode.system, '', system: clash), isNull, reason: host);
      }
    });

    test('三种模式', () {
      expect(proxyFor(novelai, ProxyMode.none, '1.2.3.4:5', system: clash), isNull);
      expect(
        proxyFor(novelai, ProxyMode.manual, '10.0.0.2:3128'),
        const ProxyServer('10.0.0.2', 3128),
      );
      expect(() => proxyFor(novelai, ProxyMode.manual, ''), throwsFormatException);
      expect(
        proxyFor(novelai, ProxyMode.system, 'ignored:1', system: clash),
        const ProxyServer('127.0.0.1', 7890),
      );
    });

    test('跟随系统：系统没设代理时看环境变量', () {
      final env = {'https_proxy': 'http://10.1.1.1:8080', 'no_proxy': 'relay.example.com'};
      expect(
        proxyFor(novelai, ProxyMode.system, '', system: nothing, environment: env),
        const ProxyServer('10.1.1.1', 8080),
      );
      expect(
        proxyFor(
          Uri.parse('https://relay.example.com/x'),
          ProxyMode.system,
          '',
          system: nothing,
          environment: env,
        ),
        isNull,
      );
      expect(
        proxyFor(novelai, ProxyMode.system, '', system: nothing, environment: const {}),
        isNull,
      );
    });
  });

  group('ProxyHttpClient', () {
    late HttpServer proxy;
    final seen = <String>[];

    setUp(() async {
      seen.clear();
      // 假代理：收到的是完整地址（http://主机/路径），原样回一句。
      proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      proxy.listen((request) {
        seen.add('${request.uri} ${request.headers.value('proxy-authorization') ?? '-'}');
        request.response
          ..write('via proxy')
          ..close();
      });
    });
    tearDown(() => proxy.close(force: true));

    test('手动设置：请求走填的代理，带上代理密码', () async {
      final client = ProxyHttpClient(
        mode: ProxyMode.manual,
        address: 'http://me:pw@127.0.0.1:${proxy.port}',
      );
      addTearDown(client.close);
      final response = await client.get(Uri.parse('http://image.novelai.invalid/hello'));
      expect(response.body, 'via proxy');
      expect(seen, [
        'http://image.novelai.invalid/hello Basic ${base64.encode(utf8.encode('me:pw'))}',
      ]);
    });

    test('跟随系统：每次请求现读系统代理', () async {
      var on = false;
      final client = ProxyHttpClient(
        system: () => on
            ? SystemProxy.fromRegistry(enabled: true, server: '127.0.0.1:${proxy.port}')
            : const SystemProxy(),
      );
      addTearDown(client.close);
      // 系统没开代理时直连，这个地址连不上。
      await expectLater(
        client.get(Uri.parse('http://image.novelai.invalid/a')),
        throwsA(isA<http.ClientException>()),
      );
      on = true;
      final response = await client.get(Uri.parse('http://image.novelai.invalid/b'));
      expect(response.body, 'via proxy');
      expect(seen, ['http://image.novelai.invalid/b -']);
    });

    test('代理连不上时，错误里写明走的哪个代理', () async {
      final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = closed.port;
      await closed.close();
      final client = ProxyHttpClient(mode: ProxyMode.manual, address: '127.0.0.1:$port');
      addTearDown(client.close);
      await expectLater(
        client.get(Uri.parse('http://image.novelai.invalid/')),
        throwsA(
          isA<http.ClientException>().having(
            (e) => e.message,
            'message',
            contains('走的代理 127.0.0.1:$port'),
          ),
        ),
      );
    });

    test('代理地址填错时不发请求，直接说设置有误', () async {
      final client = ProxyHttpClient(mode: ProxyMode.manual, address: 'socks5://127.0.0.1:1');
      addTearDown(client.close);
      await expectLater(
        client.get(Uri.parse('http://image.novelai.invalid/')),
        throwsA(
          isA<http.ClientException>().having((e) => e.message, 'message', contains('代理设置有误')),
        ),
      );
      expect(seen, isEmpty);
    });
  });
}

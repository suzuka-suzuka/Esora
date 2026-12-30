import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:esora/api/nai_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'msgpack_test.dart' show encodeMsgpack, frame;

final _png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]);

Uint8List _zip(Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((name, data) => archive.addFile(ArchiveFile.bytes(name, data)));
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  group('parseBaseUrl', () {
    test('补协议，去掉末尾斜杠、查询和锚点', () {
      expect(
        NaiClient.parseBaseUrl(' relay.example.com/ ').toString(),
        'https://relay.example.com',
      );
      expect(
        NaiClient.parseBaseUrl('http://127.0.0.1:8787/nai/?x=1#y').toString(),
        'http://127.0.0.1:8787/nai',
      );
    });

    test('空地址和乱填的地址报错', () {
      expect(() => NaiClient.parseBaseUrl(''), throwsA(isA<NaiException>()));
      expect(() => NaiClient.parseBaseUrl('ftp://x'), throwsA(isA<NaiException>()));
    });
  });

  group('generateImage', () {
    test('带上密钥，解出 zip 里的图片', () async {
      late http.Request seen;
      final client = NaiClient(
        baseUrl: 'https://relay.example.com/',
        apiKey: ' skr_abc ',
        httpClient: MockClient((request) async {
          seen = request;
          return http.Response.bytes(
            _zip({'image_0.png': _png}),
            200,
            headers: {'content-type': 'application/zip'},
          );
        }),
      );
      final images = await client.generateImage({'input': 'x'});
      expect(seen.url.toString(), 'https://relay.example.com/ai/generate-image');
      expect(seen.headers['Authorization'], 'Bearer skr_abc');
      expect(jsonDecode(seen.body), {'input': 'x'});
      expect(images, [_png]);
    });

    test('JSON 形式的 base64 图片', () async {
      final client = NaiClient(
        baseUrl: 'relay.example.com',
        apiKey: 'k',
        httpClient: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'images': [
                {
                  'image': base64Encode([2]),
                  'index': 1,
                },
                {
                  'image': base64Encode([1]),
                  'index': 0,
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );
      expect(await client.generateImage({}), [
        [1],
        [2],
      ]);
    });

    test('402 翻成中文，带上服务器的说明，不泄露密钥', () async {
      final client = NaiClient(
        baseUrl: 'relay.example.com',
        apiKey: 'skr_secret',
        httpClient: MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(jsonEncode({'statusCode': 402, 'message': '余额不足 skr_secret'})),
            402,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );
      await expectLater(
        client.generateImage({}),
        throwsA(isA<NaiException>().having((e) => e.message, 'message', '点数不足（HTTP 402）：余额不足 ***')),
      );
    });

    test('HTML 错误页不显示原文', () async {
      final client = NaiClient(
        baseUrl: 'relay.example.com',
        apiKey: 'k',
        httpClient: MockClient((_) async => http.Response('<html>bad gateway</html>', 502)),
      );
      await expectLater(
        client.generateImage({}),
        throwsA(isA<NaiException>().having((e) => e.message, 'message', '服务器出错（HTTP 502）')),
      );
    });

    test('连不上时给中文提示', () async {
      final client = NaiClient(
        baseUrl: 'relay.example.com',
        apiKey: 'k',
        httpClient: MockClient((_) async => throw http.ClientException('refused')),
      );
      await expectLater(
        client.generateImage({}),
        throwsA(isA<NaiException>().having((e) => e.message, 'message', startsWith('连不上服务器'))),
      );
    });

    test('没填密钥不发请求', () async {
      var called = false;
      final client = NaiClient(
        baseUrl: 'relay.example.com',
        apiKey: '  ',
        httpClient: MockClient((_) async {
          called = true;
          return http.Response('', 200);
        }),
      );
      await expectLater(client.generateImage({}), throwsA(isA<NaiException>()));
      expect(called, false);
    });
  });

  group('account', () {
    test('中转：点数', () async {
      late Uri seen;
      final client = NaiClient(
        baseUrl: 'https://relay.example.com',
        apiKey: 'k',
        httpClient: MockClient((request) async {
          seen = request.url;
          return http.Response(
            jsonEncode({
              'tier': 3,
              'active': true,
              'trainingStepsLeft': {'fixedTrainingStepsLeft': 1200, 'purchasedTrainingSteps': 34},
            }),
            200,
          );
        }),
      );
      final info = await client.account();
      expect(seen.toString(), 'https://relay.example.com/user/subscription');
      expect(info.anlas, 1234);
      expect(info.tierName, 'Opus');
    });

    test('账户有效和 V5 免费额度照官网判断', () async {
      Future<AccountInfo> parse(Map<String, Object?> data) => NaiClient(
        baseUrl: 'https://relay.example.com',
        apiKey: 'k',
        httpClient: MockClient((_) async => http.Response(jsonEncode(data), 200)),
      ).account();
      final future = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
      // 常规额度仍可用，或储备电池有余额，都能抵扣。
      expect(
        (await parse({
          'usage': {'isNegative': false, 'percent': 0},
        })).v5Allowance,
        true,
      );
      final battery = await parse({
        'usage': {'isNegative': true, 'percent': 0, 'purchasedPercent': 350},
      });
      expect(battery.usagePercent, 0);
      expect(battery.purchasedPercent, 350);
      expect(battery.v5Allowance, true);
      final exhausted = await parse({
        'usage': {'isNegative': true, 'purchasedPercent': 4},
      });
      expect(exhausted.usagePercent, 0);
      expect(exhausted.purchasedPercent, 4);
      expect((await parse({})).usagePercent, isNull);
      // 即使旧中继仍返回专用标记，也只读取标准 usage 字段。
      final exhaustedUsage = await parse({
        'usage': {'isNegative': true, 'percent': 0, 'purchasedPercent': 0},
        'relay': {'billing': 'local', 'v5MediumOnly': true},
      });
      expect(exhaustedUsage.usagePercent, 0);
      expect(exhaustedUsage.purchasedPercent, 0);
      expect(exhaustedUsage.v5Allowance, false);
      for (final invalid in [null, -1, 0, '100']) {
        final empty = await parse({
          'usage': {'isNegative': true, 'percent': 0, 'purchasedPercent': invalid},
        });
        expect(empty.purchasedPercent, 0);
        expect(empty.v5Allowance, false);
      }
      expect((await parse({})).v5Allowance, true);
      // 到期时间没过还要等级大于 0；B2B 等内部账号（accountType 1–4）总是有效。
      expect((await parse({'tier': 3, 'expiresAt': future})).active, true);
      expect((await parse({'tier': 0, 'expiresAt': future})).active, false);
      expect((await parse({'tier': 3, 'expiresAt': 1})).active, false);
      expect((await parse({'tier': 0, 'expiresAt': 1, 'accountType': 1})).active, true);
    });

    test('官方地址查账户和生成都走 image.novelai.net', () async {
      late Uri seen;
      final client = NaiClient(
        baseUrl: 'https://image.novelai.net',
        apiKey: 'pst-x',
        httpClient: MockClient((request) async {
          seen = request.url;
          return http.Response(
            jsonEncode({
              'trainingStepsLeft': {'fixedTrainingStepsLeft': 10},
            }),
            200,
          );
        }),
      );
      final info = await client.account();
      expect(seen.toString(), 'https://image.novelai.net/user/subscription');
      expect(info.anlas, 10);
      expect(info.tierName, '未订阅');
    });

    test('401 提示密钥无效', () async {
      final client = NaiClient(
        baseUrl: 'relay.example.com',
        apiKey: 'k',
        httpClient: MockClient((_) async => http.Response('', 401)),
      );
      await expectLater(
        client.account(),
        throwsA(isA<NaiException>().having((e) => e.message, 'message', '密钥无效或已过期（HTTP 401）')),
      );
    });
  });

  group('流式生成', () {
    NaiClient streaming(List<List<int>> chunks, {String type = 'application/x-msgpack'}) =>
        NaiClient(
          baseUrl: 'relay.example.com',
          apiKey: 'k',
          httpClient: MockClient.streaming((request, body) async {
            expect(request.url.path, '/ai/generate-image-stream');
            return http.StreamedResponse(
              Stream.fromIterable(chunks),
              200,
              headers: {'content-type': type},
            );
          }),
        );

    Map<String, Object?> body(int n) => {
      'parameters': {'n_samples': n},
    };

    test('msgpack：中间预览和最终结果，帧可以被拆开', () async {
      final bytes = [
        ...frame(
          encodeMsgpack({
            'event_type': 'intermediate',
            'samp_ix': 0,
            'step_ix': 3,
            'image': Uint8List.fromList([9]),
          }),
        ),
        ...frame(
          encodeMsgpack({'event_type': 'final', 'samp_ix': 0, 'step_ix': 27, 'image': _png}),
        ),
      ];
      final client = streaming([bytes.sublist(0, 5), bytes.sublist(5, 30), bytes.sublist(30)]);
      final events = await client.generateImageStream(body(1)).toList();
      expect(events.map((e) => e.isFinal), [false, true]);
      expect(events.first.step, 3);
      expect(events.last.image, _png);
    });

    test('SSE：base64 图片，error 事件报错', () async {
      final ok = streaming([
        utf8.encode(
          'event: intermediate\ndata: {"samp_ix":0,"step_ix":1,"image":"CQ=="}\n\n'
          'event: final\ndata: {"samp_ix":0,"image":"${base64Encode(_png)}"}\n\n',
        ),
      ], type: 'text/event-stream');
      final events = await ok.generateImageStream(body(1)).toList();
      expect(events.last.isFinal, true);
      expect(events.last.image, _png);

      final bad = streaming([
        utf8.encode('event: error\ndata: {"message":"点数不足"}\n\n'),
      ], type: 'text/event-stream');
      expect(
        bad.generateImageStream(body(1)).toList(),
        throwsA(isA<NaiException>().having((e) => e.message, 'message', contains('点数不足'))),
      );
    });

    test('没传完就断了报错', () async {
      final client = streaming([
        frame(encodeMsgpack({'event_type': 'final', 'samp_ix': 0, 'image': _png})),
      ]);
      expect(client.generateImageStream(body(2)).toList(), throwsA(isA<NaiException>()));
    });

    test('服务器直接回 zip 时当成普通结果', () async {
      final client = streaming([
        _zip({'a.png': _png, 'b.png': _png}),
      ], type: 'application/zip');
      final events = await client.generateImageStream(body(2)).toList();
      expect(events.length, 2);
      expect(events.every((e) => e.isFinal), true);
    });

    test('404 带状态码，方便退回普通生成', () async {
      final client = NaiClient(
        baseUrl: 'relay.example.com',
        apiKey: 'k',
        httpClient: MockClient((_) async => http.Response('not found', 404)),
      );
      expect(
        client.generateImageStream(body(1)).toList(),
        throwsA(isA<NaiException>().having((e) => e.statusCode, 'statusCode', 404)),
      );
    });
  });

  group('其他接口', () {
    test('encodeVibe 发图片、模型和信息提取，返回二进制', () async {
      late Map<String, Object?> sent;
      final client = NaiClient(
        baseUrl: 'relay.example.com',
        apiKey: 'k',
        httpClient: MockClient((request) async {
          expect(request.url.path, '/ai/encode-vibe');
          sent = jsonDecode(request.body) as Map<String, Object?>;
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );
      final data = await client.encodeVibe(
        image: _png,
        model: 'nai-diffusion-4-5-full',
        informationExtracted: 0.7,
      );
      expect(data, [1, 2, 3]);
      expect(sent, {
        'image': base64Encode(_png),
        'model': 'nai-diffusion-4-5-full',
        'information_extracted': 0.7,
      });
    });

    test('upscale 用 multipart，request 部分是 JSON', () async {
      late http.Request seen;
      final client = NaiClient(
        baseUrl: 'relay.example.com',
        apiKey: 'k',
        httpClient: MockClient((request) async {
          seen = request;
          return http.Response.bytes(
            _zip({'x.png': _png}),
            200,
            headers: {'content-type': 'application/zip'},
          );
        }),
      );
      expect(await client.upscale(_png), [_png]);
      expect(seen.url.path, '/ai/upscale');
      expect(seen.headers['content-type'], startsWith('multipart/form-data'));
      final text = latin1.decode(seen.bodyBytes);
      expect(text, contains('name="request"'));
      expect(text, contains('"model":"nai-diffusion-5-curated"'));
      expect(text, contains('name="image"'));
    });

    test('augmentImage：只有上色和表情带提示词和程度', () async {
      final bodies = <Map<String, Object?>>[];
      final client = NaiClient(
        baseUrl: 'relay.example.com',
        apiKey: 'k',
        httpClient: MockClient((request) async {
          expect(request.url.path, '/ai/augment-image');
          bodies.add(jsonDecode(request.body) as Map<String, Object?>);
          return http.Response.bytes(
            _zip({'x.png': _png}),
            200,
            headers: {'content-type': 'application/zip'},
          );
        }),
      );
      await client.augmentImage(image: _png, width: 832, height: 1216, reqType: 'lineart');
      await client.augmentImage(
        image: _png,
        width: 832,
        height: 1216,
        reqType: 'emotion',
        prompt: 'happy;;',
        defry: 2,
      );
      expect(bodies.first.containsKey('prompt'), false);
      expect(bodies.first.containsKey('defry'), false);
      expect(bodies.last['prompt'], 'happy;;');
      expect(bodies.last['defry'], 2);
      expect(bodies.last['width'], 832);
    });

    test('suggestTags 读标签、次数和置信度', () async {
      final client = NaiClient(
        baseUrl: 'relay.example.com',
        apiKey: 'k',
        httpClient: MockClient((request) async {
          expect(request.url.path, '/ai/generate-image/suggest-tags');
          expect(request.url.queryParameters['prompt'], 'long h');
          expect(request.url.queryParameters['model'], 'nai-diffusion-4-5-full');
          return http.Response(
            jsonEncode({
              'tags': [
                {'tag': 'long hair', 'count': 123456, 'confidence': 0.9},
              ],
            }),
            200,
          );
        }),
      );
      final tags = await client.suggestTags(model: 'nai-diffusion-4-5-full', prompt: 'long h');
      expect(tags.single.tag, 'long hair');
      expect(tags.single.count, 123456);
    });
  });
}

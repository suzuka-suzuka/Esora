import 'dart:convert';

import 'package:esora/api/generation.dart';
import 'package:esora/api/metadata_import.dart';
import 'package:esora/api/references.dart';
import 'package:esora/core/png_metadata.dart';
import 'package:flutter_test/flutter_test.dart';

import 'png_metadata_test.dart' show fakePng;

Map<String, Object?> _vibe({String type = 'encoding', String? image, Map? encodings}) => {
  'identifier': 'novelai-vibe-transfer',
  'version': 1,
  'type': type,
  'name': '雨天',
  'image': ?image,
  'encodings':
      encodings ??
      {
        'v4-5full': {
          'abc': {
            'encoding': 'RU5D\nT0RF',
            'params': {'information_extracted': 0.5},
          },
        },
        'unknown-model': {
          'x': {'encoding': 'Zm9v'},
        },
      },
  'importInfo': {'strength': 0.4, 'information_extracted': 0.5},
};

void main() {
  group('Vibe 文件', () {
    test('单个 .naiv4vibe：读名字、强度和编码，不认识的模型跳过', () {
      final list = parseVibeFile(jsonEncode(_vibe()));
      final v = list.single;
      expect(v.name, '雨天');
      expect(v.strength, 0.4);
      expect(v.informationExtracted, 0.5);
      expect(v.image, isNull);
      expect(v.encodings, {'nai-diffusion-4-5-full@0.500': 'RU5DT0RF'});
      expect(v.encodingFor('nai-diffusion-4-5-full'), 'RU5DT0RF');
      expect(v.encodingFor('nai-diffusion-4-5-curated'), isNull);
      expect(v.availableExtractions('nai-diffusion-4-5-full'), [0.5]);
    });

    test('带原图的 Vibe 和 bundle', () {
      final png = base64Encode(fakePng());
      final bundle = {
        'identifier': 'novelai-vibe-transfer-bundle',
        'version': 1,
        'vibes': [
          _vibe(type: 'image', image: 'data:image/png;base64,$png', encodings: {}),
          _vibe(),
        ],
      };
      final list = parseVibeFile(jsonEncode(bundle));
      expect(list.length, 2);
      expect(list.first.image, isNotNull);
      expect(list.first.encodings, isEmpty);
    });

    test('看不懂的文件报中文错误', () {
      expect(() => parseVibeFile('不是 json'), throwsFormatException);
      expect(() => parseVibeFile('{"identifier":"x"}'), throwsFormatException);
      expect(
        () => parseVibeFile(jsonEncode(_vibe(encodings: {}))),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('没有原图'))),
      );
    });

    test('元数据里的 Vibe 只有编码', () {
      final vibes = vibesFromComment({
        'reference_image_multiple': ['A', 'B'],
        'reference_strength_multiple': [0.3, 0.9],
        'reference_information_extracted_multiple': [1, 0.2],
      }, 'nai-diffusion-4-5-full');
      expect(vibes.length, 2);
      expect(vibes.last.strength, 0.9);
      expect(vibes.last.encodingFor('nai-diffusion-4-5-full'), 'B');
    });
  });

  group('导入图片参数', () {
    test('拆出质量词、负面预设、Furry，读角色、设置和种子', () {
      final model = ImageModel.v45Full;
      final quality = qualityTagsFor(model, QualityPreset.standard);
      final uc = ucPresetText(model, UcPreset.light);
      final png = fakePng(
        comment: {
          'prompt': 'ignored',
          'v4_prompt': {
            'caption': {
              'base_caption': 'fur dataset, 1girl, rain, $quality',
              'char_captions': [
                {
                  'char_caption': 'girl, red hair',
                  'centers': [
                    {'x': 0.3, 'y': 0.7},
                  ],
                },
              ],
            },
            'use_coords': true,
          },
          'v4_negative_prompt': {
            'caption': {
              'base_caption': '$uc, blurry',
              'char_captions': [
                {'char_caption': 'hat'},
              ],
            },
          },
          'width': 1024,
          'height': 1024,
          'steps': 23,
          'scale': 6.5,
          'sampler': 'k_euler',
          'n_samples': 1,
          'seed': 42,
          'reference_image_multiple': ['ENC'],
        },
        itxt: {'Source': 'NovelAI Diffusion V4.5 4BDE2A90'},
      );
      final data = readNaiMetadata(readPngText(png), GenerationParams(model: ImageModel.v5Full))!;
      final p = data.params;
      expect(p.model, ImageModel.v45Full);
      expect(p.mode, PromptMode.furry);
      expect(p.quality, QualityPreset.standard);
      expect(p.prompt, '1girl, rain');
      expect(p.ucPreset, UcPreset.light);
      expect(p.negativePrompt, 'blurry');
      expect(p.characters.single.prompt, 'girl, red hair');
      expect(p.characters.single.uc, 'hat');
      expect(p.characters.single.gender, CharacterGender.female);
      expect(p.characters.single.x, 0.3);
      expect(p.customPositions, true);
      expect((p.width, p.height, p.steps, p.scale), (1024, 1024, 23, 6.5));
      expect(p.sampler, Sampler.euler);
      expect(data.seed, 42);
      expect(data.vibes.single.encodingFor('nai-diffusion-4-5-full'), 'ENC');
    });

    test('按 Source 里的哈希认模型，和官网的对照表一致', () {
      ImportedMetadata? read(String source) => readNaiMetadata(
        readPngText(fakePng(comment: {'prompt': 'x'}, itxt: {'Source': source})),
        GenerationParams(model: ImageModel.v45Full),
      );
      expect(read('NovelAI Diffusion V5 DB276663')!.params.model, ImageModel.v5Curated);
      final full = read('NovelAI Diffusion V5 81E2A1BD')!.params;
      expect((full.model, full.effort), (ImageModel.v5Full, Effort.high));
      final medium = read('NovelAI Diffusion V5 93F4BD30')!.params;
      expect((medium.model, medium.effort), (ImageModel.v5Full, Effort.medium));
      expect(read('NovelAI Diffusion V4.5 C02D4F98')!.params.model, ImageModel.v45Curated);
      expect(read('NovelAI Diffusion V4 37442FCA')!.params.model, ImageModel.v4Full);
      expect(read('NovelAI Diffusion V4 7ABFFA2A')!.params.model, ImageModel.v4Curated);
      expect(read('Stable Diffusion XL C1E1DE52')!.params.model, ImageModel.animeV3);
      expect(read('Stable Diffusion XL 9CC2F394')!.params.model, ImageModel.furryV3);
      // 认不出来的和官网一样当成 V5 Curated，包括直接写模型名的。
      expect(read('Something else')!.params.model, ImageModel.v5Curated);
      expect(read('nai-diffusion-5-full')!.params.model, ImageModel.v5Curated);
      expect(read('Stable Diffusion XL 12345678')!.params.model, ImageModel.v5Curated);
      // 官网已经下架的老模型：按整串哈希认，不换模型。
      final old = read('Stable Diffusion 81274D13')!;
      expect((old.deprecated, old.params.model), (true, ImageModel.v45Full));
      expect(read('Stable Diffusion 12345678')!.deprecated, false);
    });

    group('拆质量词照官网', () {
      ImportedMetadata read(
        String prompt, {
        String source = 'NovelAI Diffusion V5 DB276663',
        Map<String, Object?> comment = const {},
        ImageModel current = ImageModel.v5Curated,
        bool switchModel = true,
      }) => readNaiMetadata(
        readPngText(
          fakePng(
            comment: {'prompt': 'ignored', ...comment},
            itxt: {'Source': source, 'Description': prompt},
          ),
        ),
        GenerationParams(model: current),
        switchModel: switchModel,
      )!;

      test('只认段尾的质量词', () {
        final end = read('1girl, very aesthetic, amazing quality, no text').params;
        expect((end.prompt, end.quality), ('1girl', QualityPreset.light));
        final middle = read('very aesthetic, masterpiece, no text, 1girl').params;
        expect(
          (middle.prompt, middle.quality),
          ('very aesthetic, masterpiece, no text, 1girl', QualityPreset.none),
        );
      });

      test('图里记着档位先试那一档，记着「关闭」就不拆', () {
        final off = read(
          '1girl, very aesthetic, masterpiece, no text',
          comment: {'tag_hint_qt': 0},
        ).params;
        expect(
          (off.prompt, off.quality),
          ('1girl, very aesthetic, masterpiece, no text', QualityPreset.none),
        );
        final light = read(
          'x, very aesthetic, amazing quality, no text',
          comment: {'tag_hint_qt': 3},
        );
        expect(light.params.quality, QualityPreset.light);
      });

      test('透明背景只在图里记了时才拆', () {
        const text = '1girl, transparent background, very aesthetic, masterpiece, no text';
        final hinted = read(text, comment: {'tag_hint_transparent_background': true}).params;
        expect(
          (hinted.prompt, hinted.quality, hinted.transparentBackground),
          ('1girl', QualityPreset.standard, true),
        );
        final plain = read(text).params;
        expect(
          (plain.prompt, plain.transparentBackground),
          ('1girl, transparent background', false),
        );
      });

      test('V3 分段时每段都要有，每段都拆', () {
        const v3 = 'Stable Diffusion XL C1E1DE52';
        const q = 'best quality, amazing quality, very aesthetic, absurdres';
        final both = read('wolf, $q|fox, $q', source: v3, current: ImageModel.animeV3).params;
        expect((both.prompt, both.quality), ('wolf|fox', QualityPreset.standard));
        final one = read('wolf, $q|fox', source: v3, current: ImageModel.animeV3).params;
        expect((one.prompt, one.quality), ('wolf, $q|fox', QualityPreset.none));
      });

      test('V4 以后只拆第一段「text:」前面的部分', () {
        final p = read(
          '1girl, very aesthetic, masterpiece, no text text: Hi|cat, very aesthetic, masterpiece, no text',
        ).params;
        expect(p.prompt, '1girl text: Hi|cat, very aesthetic, masterpiece, no text');
        expect(p.quality, QualityPreset.standard);
      });

      test('自动文字块去掉，再生成时请求一样', () {
        final original = GenerationParams(
          model: ImageModel.v5Curated,
          quality: QualityPreset.standard,
        )..prompt = '1girl, "Hello" sign';
        final sent = buildPrompt(original);
        expect(sent, contains('teXt: Hello'));
        final p = read(sent).params;
        expect(p.prompt, '1girl, "Hello" sign');
        expect(p.quality, QualityPreset.standard);
        expect(buildPrompt(p), sent);
        // 2027 年以前我们生成的图，质量词排在文字块前面的逗号里。
        final old = read('1girl, "Hello" sign,, very aesthetic, masterpiece, no text teXt: Hello')
            .params;
        expect((old.prompt, old.quality), ('1girl, "Hello" sign,', QualityPreset.standard));
        // 自己写的文字块（和引号里的不一样）留着。
        final own = read('1girl, "Hello" sign, teXt: Bye').params;
        expect(own.prompt, '1girl, "Hello" sign, teXt: Bye');
      });

      test('Furry 前缀只认「fur dataset, 」，导入后是 V3 时不拆', () {
        final p = read('fur dataset, wolf, very aesthetic, masterpiece, no text').params;
        expect((p.mode, p.prompt), (PromptMode.furry, 'wolf'));
        final upper = read('Fur dataset, wolf').params;
        expect((upper.mode, upper.prompt), (PromptMode.anime, 'Fur dataset, wolf'));
        final v3 = read(
          'fur dataset, wolf, best quality, amazing quality, very aesthetic, absurdres',
          source: 'Stable Diffusion XL C1E1DE52',
          current: ImageModel.animeV3,
        ).params;
        expect(v3.prompt, 'fur dataset, wolf');
      });

      test('认不出模型时按 V5 Curated 的质量词拆，不看当前模型', () {
        // sakura-nai-web 下载的图：Source 直接写模型名，也没有档位编号。
        const text = '1girl, very aesthetic, amazing quality, no text';
        final switched = read(text, source: 'nai-diffusion-5-full', current: ImageModel.v45Curated);
        expect(
          (switched.params.model, switched.params.prompt, switched.params.quality),
          (ImageModel.v5Curated, '1girl', QualityPreset.light),
        );
        // 没勾「设置」时不换模型，提示词照样拆掉。
        final kept = read(
          text,
          source: 'nai-diffusion-5-full',
          current: ImageModel.v45Curated,
          switchModel: false,
        );
        expect((kept.params.model, kept.params.prompt), (ImageModel.v45Curated, '1girl'));
      });

      test('官网已经下架的老模型拆开头的质量词', () {
        final p = read('masterpiece, best quality, 1girl', source: 'Stable Diffusion 81274D13');
        expect((p.deprecated, p.params.prompt), (true, '1girl'));
      });
    });

    test('没有参数的图返回 null', () {
      expect(readNaiMetadata(readPngText(fakePng()), GenerationParams()), isNull);
    });
  });
}

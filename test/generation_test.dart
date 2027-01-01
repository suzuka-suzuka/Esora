import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:esora/api/generation.dart';
import 'package:esora/core/prompt_chunks.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _params(Map<String, Object?> body) =>
    body['parameters'] as Map<String, Object?>;

void main() {
  group('标签拼接', () {
    test('接在末尾，去掉多余逗号', () {
      expect(appendTags('1girl, solo, ', 'a, b'), '1girl, solo, a, b');
    });

    test('已有的标签不重复加（忽略大小写）', () {
      expect(
        appendTags('1girl, Masterpiece', 'masterpiece, no text'),
        '1girl, Masterpiece, no text',
      );
    });

    test('提示词为空时只剩标签', () {
      expect(appendTags('  ', 'a, b'), 'a, b');
    });

    test('joinTags 跳过空段', () {
      expect(joinTags(['a, b,', '', ' c ']), 'a, b, c');
    });
  });

  group('buildPrompt', () {
    test('V4.5 Full 的质量词', () {
      final p = GenerationParams(model: ImageModel.v45Full, steps: 28, prompt: '1girl');
      expect(buildPrompt(p), '1girl, very aesthetic, masterpiece, no text');
    });

    test('V4.5 Curated 的质量词', () {
      final p = GenerationParams(steps: 28, prompt: '1girl', model: ImageModel.v45Curated);
      expect(
        buildPrompt(p),
        '1girl, very aesthetic, masterpiece, no text, -0.8::feet::, rating:general',
      );
    });

    test('V5 轻量质量词，V4.5 没有轻量就按标准', () {
      final v5 = GenerationParams(
        steps: 28,
        prompt: 'x',
        model: ImageModel.v5Full,
        quality: QualityPreset.light,
      );
      expect(buildPrompt(v5), 'x, very aesthetic, amazing quality, no text');
      final v45 = GenerationParams(
        model: ImageModel.v45Full,
        steps: 28,
        prompt: 'x',
        quality: QualityPreset.light,
      );
      expect(buildPrompt(v45), 'x, very aesthetic, masterpiece, no text');
    });

    test('Furry 模式加前缀；照官网只认开头小写的 fur dataset / background dataset', () {
      final p = GenerationParams(
        model: ImageModel.v45Full,
        steps: 28,
        prompt: 'wolf',
        mode: PromptMode.furry,
        quality: QualityPreset.none,
      );
      expect(buildPrompt(p), 'fur dataset, wolf');
      p.prompt = 'fur dataset, wolf';
      expect(buildPrompt(p), 'fur dataset, wolf');
      p.prompt = 'background dataset, forest';
      expect(buildPrompt(p), 'background dataset, forest');
      p.prompt = 'Fur dataset, wolf';
      expect(buildPrompt(p), 'fur dataset, Fur dataset, wolf');
      p
        ..prompt = ''
        ..quality = QualityPreset.light;
      expect(buildPrompt(p), 'fur dataset, very aesthetic, masterpiece, no text');
    });

    test('V5：透明背景和质量词插在 Text: 文字块前面（照官网原样拼，不补逗号）', () {
      final p = GenerationParams(
        steps: 28,
        prompt: '1girl, sign, Text: Hello, world',
        model: ImageModel.v5Curated,
        transparentBackground: true,
      );
      expect(
        buildPrompt(p),
        '1girl, sign,, transparent background, very aesthetic, masterpiece, no text Text: Hello, world',
      );
    });

    test('V4 和 V3 的质量词；V3 没有模式，Furry 也不加前缀', () {
      String q(ImageModel m) => buildPrompt(GenerationParams(model: m, prompt: 'x'));
      expect(q(ImageModel.v4Full), 'x, no text, best quality, very aesthetic, absurdres');
      expect(q(ImageModel.v4Curated), 'x, rating:general, best quality, very aesthetic, absurdres');
      expect(q(ImageModel.animeV3), 'x, best quality, amazing quality, very aesthetic, absurdres');
      expect(q(ImageModel.furryV3), 'x, {best quality}, {amazing quality}');
      final furry = GenerationParams(
        model: ImageModel.furryV3,
        prompt: 'wolf',
        mode: PromptMode.furry,
        quality: QualityPreset.none,
      );
      expect(buildPrompt(furry), 'wolf');
      furry.model = ImageModel.v4Full;
      expect(buildPrompt(furry), 'fur dataset, wolf');
    });

    test('透明背景只对 V5 生效', () {
      final p = GenerationParams(
        model: ImageModel.v45Full,
        steps: 28,
        prompt: 'x',
        transparentBackground: true,
        quality: QualityPreset.none,
      );
      expect(buildPrompt(p), 'x');
    });
  });

  test('导入时换回片段引用：展开后最长的先换', () {
    const chunks = {
      'hair': 'long hair, red hair',
      'red': 'red hair',
      'both': '!macro:hair!, smile',
    };
    expect(
      collapseToChunks('1girl, long hair, red hair, smile, red hair', chunks),
      '1girl, !macro:both!, !macro:red!',
    );
    expect(collapseToChunks('x', const {}), 'x');
  });

  group('照官网拼提示词', () {
    test('V5 自动文字块：引号里的文字拼成 teXt:，接在第一段最后，照官网排在质量词后面', () {
      final p = GenerationParams(
        model: ImageModel.v5Curated,
        prompt: 'girl holding a sign, "Hello"',
        quality: QualityPreset.none,
        characters: [CharacterPrompt(prompt: 'boy saying “Bye”')],
      );
      expect(buildPrompt(p), 'girl holding a sign, "Hello", teXt: Hello\n\nBye');
      const quality = 'very aesthetic, masterpiece, no text';
      p
        ..prompt = 'sky|tree'
        ..quality = QualityPreset.standard;
      expect(buildPrompt(p), 'sky, $quality, teXt: Bye|tree');
      p
        ..prompt = 'sky'
        ..mode = PromptMode.furry;
      expect(
        buildPrompt(p, enhance: true),
        'fur dataset, sky, $quality, -2::upscaled, blurry::, teXt: Bye',
      );
      p
        ..prompt = ''
        ..mode = PromptMode.anime;
      expect(buildPrompt(p), '$quality, teXt: Bye');
      p.quality = QualityPreset.none;
      // 已经自己写了 text: 就不加；V4.5 没有自动文字块。
      p.prompt = 'sign, text: Hi';
      expect(buildPrompt(p), 'sign, text: Hi');
      p
        ..prompt = 'sign "Hi"'
        ..model = ImageModel.v45Full;
      expect(buildPrompt(p), 'sign "Hi"');
    });

    test('自动文字块：撇号不算引号；中日文为主时每组倒过来', () {
      final p = GenerationParams(
        model: ImageModel.v5Curated,
        prompt: "it's a 'sign' and the dog's bone",
        quality: QualityPreset.none,
      );
      expect(buildPrompt(p), "it's a 'sign' and the dog's bone, teXt: sign");
      p.prompt = '看板「上」「下」';
      expect(buildPrompt(p), '看板「上」「下」, teXt: 下\n\n上');
    });

    test('nsfw：Curated 不加；选了「关闭」不加；正向提示词里有 nsfw 不加', () {
      String uc(ImageModel m, UcPreset u, String prompt) => applyUcPreset(m, u, prompt, '');
      expect(uc(ImageModel.v5Curated, UcPreset.heavy, 'x'), isNot(startsWith('nsfw')));
      expect(uc(ImageModel.v45Curated, UcPreset.heavy, 'x'), isNot(startsWith('nsfw')));
      expect(uc(ImageModel.v4Full, UcPreset.heavy, 'x'), startsWith('nsfw, '));
      expect(uc(ImageModel.animeV3, UcPreset.heavy, 'x'), startsWith('nsfw, '));
      expect(uc(ImageModel.v5Full, UcPreset.none, 'x'), '');
      expect(uc(ImageModel.v5Full, UcPreset.heavy, 'NSFW, x'), isNot(startsWith('nsfw')));
    });

    test('V3 选「关闭」：负面提示词为空时发 lowres，不为空时只发自己写的', () {
      expect(applyUcPreset(ImageModel.animeV3, UcPreset.none, 'x', ''), 'lowres');
      expect(applyUcPreset(ImageModel.animeV3, UcPreset.none, 'x', 'bad'), 'bad');
    });

    test('V3 提示词混合：每段都加质量词，段尾权重留在最后', () {
      final p = GenerationParams(model: ImageModel.furryV3, prompt: 'wolf:0.6|fox');
      expect(
        buildPrompt(p),
        'wolf, {best quality}, {amazing quality}:0.6|fox, {best quality}, {amazing quality}',
      );
    });

    test('增强：V4.5 / V5 加 -2::upscaled, blurry::，放在 text: 前面；V4 不加', () {
      final p = GenerationParams(
        model: ImageModel.v5Full,
        prompt: 'x',
        quality: QualityPreset.none,
      );
      expect(buildPrompt(p, enhance: true), 'x, -2::upscaled, blurry::,');
      p.prompt = 'x, text: Hi';
      expect(buildPrompt(p, enhance: true), 'x,, -2::upscaled, blurry::, text: Hi');
      p.model = ImageModel.v4Full;
      p.prompt = 'x';
      expect(buildPrompt(p, enhance: true), 'x');
    });
  });

  group('buildGenerateRequest', () {
    test('V4.5：和官网一样按 params_version 4 发预设 id 和编号，负面预设和自己写的合在一起', () {
      final body = buildGenerateRequest(
        GenerationParams(
          model: ImageModel.v45Full,
          steps: 28,
          prompt: '1girl',
          negativePrompt: 'blurry',
          ucPreset: UcPreset.light,
        ),
        seed: 42,
      );
      final p = _params(body);
      expect(body['model'], 'nai-diffusion-4-5-full');
      expect(body['action'], 'generate');
      expect(p['params_version'], 4);
      expect(p['seed'], 42);
      expect((p['qualityPresetId'], p['tag_hint_qt']), ('standard', 1));
      expect((p['ucPresetId'], p['tag_hint_uc_preset']), ('light', 3));
      expect(p.containsKey('qualityToggle'), false);
      expect(p.containsKey('ucPreset'), false);
      // 官网：Full 系列在正向提示词没写 nsfw 时，负面提示词前面加「nsfw, 」。
      expect(
        p['negative_prompt'],
        'nsfw, ${ucPresetText(ImageModel.v45Full, UcPreset.light)}, blurry',
      );
      expect(p['sampler'], 'k_euler_ancestral');
      expect(p['noise_schedule'], 'karras');
      expect(p.containsKey('skip_cfg_above_sigma'), false);
      expect(p.containsKey('stream'), false);
    });

    test('多角色：只发启用且不是空字符串的（官网不去空白），自定义位置时 use_coords 为真', () {
      final p = GenerationParams(
        model: ImageModel.v45Full,
        steps: 28,
        prompt: '2girls',
        customPositions: true,
        characters: [
          CharacterPrompt(prompt: 'girl, red hair', uc: 'hat', x: 0.1, y: 0.3),
          CharacterPrompt(prompt: 'girl, off', enabled: false),
          CharacterPrompt(prompt: '  '),
          CharacterPrompt(prompt: 'girl, blue hair', x: 0.9, y: 0.5),
        ],
      );
      final params = _params(buildGenerateRequest(p, seed: 1));
      expect(params['use_coords'], true);
      final caption = (params['v4_prompt'] as Map)['caption'] as Map;
      final chars = caption['char_captions'] as List;
      expect(chars, hasLength(3));
      expect(chars.first, {
        'char_caption': 'girl, red hair',
        'centers': [
          {'x': 0.1, 'y': 0.3},
        ],
      });
      final negChars =
          ((params['v4_negative_prompt'] as Map)['caption'] as Map)['char_captions'] as List;
      expect((negChars.first as Map)['char_caption'], 'hat');
      expect(params['characterPrompts'], hasLength(3));
    });

    test('AI 自动位置时 use_coords 为假', () {
      final p = GenerationParams(
        model: ImageModel.v45Full,
        steps: 28,
        prompt: 'x',
        characters: [CharacterPrompt(prompt: 'girl')],
      );
      expect(_params(buildGenerateRequest(p, seed: 1))['use_coords'], false);
    });

    test('角色数超过模型上限时截掉', () {
      final p = GenerationParams(
        model: ImageModel.v45Full,
        steps: 28,
        prompt: 'x',
        characters: [for (var i = 0; i < 8; i++) CharacterPrompt(prompt: 'girl $i')],
      );
      expect(p.activeCharacters, hasLength(6));
      p.model = ImageModel.v5Full;
      expect(p.activeCharacters, hasLength(8));
    });

    test('Variety+ 只在 V4.5 上发', () {
      final p = GenerationParams(
        model: ImageModel.v45Full,
        steps: 28,
        prompt: 'x',
        varietyPlus: true,
      );
      expect(_params(buildGenerateRequest(p, seed: 1))['skip_cfg_above_sigma'], closeTo(58, 1e-9));
      p
        ..width = 1024
        ..height = 1536;
      expect(
        _params(buildGenerateRequest(p, seed: 1))['skip_cfg_above_sigma'],
        closeTo(58 * sqrt(1024 * 1536 / (832 * 1216)), 1e-9),
      );
      p.model = ImageModel.v5Full;
      expect(_params(buildGenerateRequest(p, seed: 1)).containsKey('skip_cfg_above_sigma'), false);
    });

    test('V5：params_version 4，带预设 id 和提示', () {
      final body = buildGenerateRequest(
        GenerationParams(
          steps: 28,
          prompt: 'x',
          model: ImageModel.v5Curated,
          quality: QualityPreset.light,
          ucPreset: UcPreset.furryFocus,
          transparentBackground: true,
        ),
        seed: 7,
      );
      final p = _params(body);
      expect(body['model'], 'nai-diffusion-5-curated');
      expect(p['params_version'], 4);
      expect(p['qualityPresetId'], 'light');
      expect(p['tag_hint_qt'], 3);
      expect(p['ucPresetId'], 'furryFocus');
      expect(p['tag_hint_uc_preset'], 5);
      expect(p['tag_hint_transparent_background'], true);
      expect(p['image_format'], 'png');
    });

    test('V5 Medium：换模型名，固定步数和采样器，不发自定义负面', () {
      final body = buildGenerateRequest(
        GenerationParams(
          prompt: 'x',
          negativePrompt: 'my uc',
          model: ImageModel.v5Full,
          effort: Effort.medium,
          steps: 40,
          sampler: Sampler.dpmpp2m,
          cfgRescale: 0.5,
          ucPreset: UcPreset.none,
          characters: [CharacterPrompt(prompt: 'girl', uc: 'hat')],
        ),
        seed: 7,
      );
      final p = _params(body);
      expect(body['model'], mediumModelId);
      expect(p['steps'], mediumSteps);
      expect(p['sampler'], 'k_euler_ancestral');
      expect(p['cfg_rescale'], 0);
      expect(p['ucPresetId'], 'heavy');
      expect(p['negative_prompt'], 'nsfw, ${ucPresetText(ImageModel.v5Full, UcPreset.heavy)}');
      expect(((p['characterPrompts'] as List).first as Map)['uc'], '');
    });

    test('V4.5 Curated 没有 Furry 重点，退回重度', () {
      final p = GenerationParams(
        steps: 28,
        model: ImageModel.v45Curated,
        ucPreset: UcPreset.furryFocus,
      );
      expect(p.effectiveUcPreset, UcPreset.heavy);
    });
  });

  group('图生图和局部重绘', () {
    final image = Uint8List.fromList([1, 2, 3]);
    final mask = Uint8List.fromList([4, 5]);

    test('图生图：action 是 img2img，带图、强度、噪声', () {
      final body = buildGenerateRequest(
        GenerationParams(
          model: ImageModel.v45Full,
          steps: 28,
          prompt: 'x',
          strength: 0.5,
          noise: 0.1,
        ),
        seed: 9,
        image: image,
      );
      final p = _params(body);
      expect(body['action'], 'img2img');
      expect(body['model'], 'nai-diffusion-4-5-full');
      expect(p['image'], base64Encode(image));
      expect(p['strength'], 0.5);
      expect(p['noise'], 0.1);
      // 和官网一样：额外噪声种子是种子减一，服务器会把原图叠回去。
      expect(p['extra_noise_seed'], 8);
      expect(p['add_original_image'], true);
      expect(p['color_correct'], false);
      expect(p.containsKey('mask'), false);
    });

    test('局部重绘：换成 inpainting 模型，重绘强度放在 img2img 里', () {
      final body = buildGenerateRequest(
        GenerationParams(
          model: ImageModel.v45Full,
          steps: 28,
          prompt: 'x',
          strength: 0.3,
          noise: 0.2,
          inpaintStrength: 0.6,
        ),
        seed: 9,
        image: image,
        mask: mask,
      );
      final p = _params(body);
      expect(body['action'], 'infill');
      expect(body['model'], 'nai-diffusion-4-5-full-inpainting');
      expect(p['image'], base64Encode(image));
      expect(p['mask'], base64Encode(mask));
      expect(p['img2img'], {'strength': 0.6, 'color_correct': true});
      expect(p['inpaintImg2ImgStrength'], 0.6);
      expect(p['strength'], 0.3);
      expect(p['noise'], 0.2);
      expect(p['extra_noise_seed'], 8);
      // 重绘时不让服务器叠原图（那样会多一层），由本地按柔化蒙版贴回。
      expect(p['add_original_image'], false);
      expect(p['color_correct'], false);
    });

    test('重绘强度是 1 时不带 img2img；种子 0 的额外噪声种子绕回最大值', () {
      final p = _params(
        buildGenerateRequest(
          GenerationParams(model: ImageModel.v45Full, steps: 28, prompt: 'x'),
          seed: 0,
          image: image,
          mask: mask,
        ),
      );
      expect(p.containsKey('img2img'), false);
      expect(p['inpaintImg2ImgStrength'], 1.0);
      expect(p['extra_noise_seed'], 0xFFFFFFFF);
    });

    test('V5 Medium 重绘用 medium-inpainting；V5 Curated 重绘借用 V4.5 Curated', () {
      final medium = GenerationParams(
        steps: 28,
        prompt: 'x',
        model: ImageModel.v5Full,
        effort: Effort.medium,
      );
      expect(
        buildGenerateRequest(medium, seed: 1, image: image, mask: mask)['model'],
        'nai-diffusion-5-full-medium-inpainting',
      );
      final curated = GenerationParams(steps: 28, prompt: 'x', model: ImageModel.v5Curated);
      expect(
        buildGenerateRequest(curated, seed: 1, image: image)['model'],
        'nai-diffusion-5-curated',
      );
      final infill = buildGenerateRequest(curated, seed: 1, image: image, mask: mask);
      expect(infill['model'], 'nai-diffusion-4-5-curated-inpainting');
      expect((infill['parameters'] as Map)['params_version'], 4);
    });

    test('基础图的生成尺寸：保持比例、对齐 64、不超过上限', () {
      expect(generationSizeFor(832, 1216), (832, 1216));
      expect(generationSizeFor(1000, 1500), (1024, 1472));
      final (w, h) = generationSizeFor(4000, 3000);
      expect(w * h, lessThanOrEqualTo(maxPixels));
      expect(w % 64 + h % 64, 0);
      expect(w / h, closeTo(4 / 3, 0.05));
    });
  });

  group('GenerationParams JSON', () {
    test('来回转换不丢东西', () {
      final params = GenerationParams(
        prompt: 'p',
        negativePrompt: 'n',
        model: ImageModel.v5Full,
        effort: Effort.medium,
        mode: PromptMode.furry,
        width: 1216,
        height: 832,
        nSamples: 3,
        steps: 23,
        scale: 6.5,
        cfgRescale: 0.2,
        seed: 123,
        sampler: Sampler.dpmpp2mSde,
        noiseSchedule: NoiseSchedule.exponential,
        varietyPlus: true,
        strength: 0.4,
        noise: 0.2,
        inpaintStrength: 0.8,
        quality: QualityPreset.light,
        ucPreset: UcPreset.humanFocus,
        transparentBackground: true,
        customPositions: true,
        characters: [
          CharacterPrompt(
            gender: CharacterGender.male,
            prompt: 'boy',
            uc: 'u',
            x: 0.3,
            y: 0.7,
            enabled: false,
          ),
        ],
      );
      expect(GenerationParams.fromJson(params.toJson()).toJson(), params.toJson());
    });

    test('默认和官网一样：V5 Curated、23 步、引导 7；换到 V4.5 引导变 5，步数不动', () {
      final p = GenerationParams();
      expect((p.model, p.steps, p.scale), (ImageModel.v5Curated, 23, 7.0));
      p
        ..steps = 30
        ..scale = 6.3;
      p.switchModel(ImageModel.v5Full);
      expect(p.scale, 6.3);
      p.switchModel(ImageModel.v45Full);
      expect((p.model, p.steps, p.scale), (ImageModel.v45Full, 30, 5.0));
      expect(GenerationParams(model: ImageModel.v45Curated).scale, 5.0);
      expect(GenerationParams.fromJson({'model': 'nai-diffusion-4-5-full'}).scale, 5.0);
    });

    test('不认识的值回到默认', () {
      final back = GenerationParams.fromJson({
        'model': 'no-such-model',
        'steps': 999,
        'seed': -5,
        'ucPreset': 'weird',
        'prompt': 3,
        'width': 1000,
      });
      expect(back.model, ImageModel.v5Curated);
      expect(back.scale, 7.0);
      expect(back.steps, 50);
      expect(back.seed, isNull);
      expect(back.ucPreset, UcPreset.heavy);
      expect(back.prompt, '');
      expect(back.width, 1024);
    });

    test('认得第一版保存的旧字段', () {
      final back = GenerationParams.fromJson({
        'model': 'nai-diffusion-5-full-medium',
        'qualityTags': false,
        'negativePreset': 'human',
      });
      expect(back.model, ImageModel.v5Full);
      expect(back.effort, Effort.medium);
      expect(back.quality, QualityPreset.none);
      expect(back.ucPreset, UcPreset.humanFocus);
    });

    test('张数按尺寸限制', () {
      final back = GenerationParams.fromJson({'width': 832, 'height': 1216, 'nSamples': 6});
      expect(back.nSamples, 4);
      final small = GenerationParams.fromJson({'width': 512, 'height': 768, 'nSamples': 6});
      expect(small.nSamples, 6);
      // 官网的表：360,448 以内 8 张，409,600 以内 6 张，其余 4 张。
      expect(maxImagesFor(512, 512), 8);
      expect(maxImagesFor(512, 704), 8);
      expect(maxImagesFor(512, 768), 6);
      expect(maxImagesFor(640, 640), 6);
      expect(maxImagesFor(640, 704), 4);
      expect(GenerationParams.fromJson({'width': 512, 'height': 512, 'nSamples': 8}).nSamples, 8);
      expect(GenerationParams.fromJson({'width': 512, 'height': 768, 'nSamples': 8}).nSamples, 6);
    });
  });

  test('尺寸对齐到 64 的倍数', () {
    expect(snapDimension(1000), 1024);
    expect(snapDimension(10), 64);
    expect(snapDimension(99999), 4096);
  });

  test('随机种子在范围内', () {
    for (var i = 0; i < 100; i++) {
      expect(isValidSeed(randomSeed()), true);
    }
  });

  group('参考图、随机和片段', () {
    final image = Uint8List.fromList([1, 2, 3]);
    final mask = Uint8List.fromList([4, 5, 6]);
    const vibe = VibeInput(encoding: 'ENC', strength: 0.6, informationExtracted: 1);
    const precise = PreciseInput(
      image: 'IMG',
      caption: 'character&style',
      strength: 1,
      secondaryStrength: 0,
    );
    Map<String, Object?> params(Map<String, Object?> request) =>
        request['parameters']! as Map<String, Object?>;

    test('Vibe 字段：V4.5 才发', () {
      final p = GenerationParams(
        model: ImageModel.v45Full,
        steps: 28,
        prompt: 'x',
        normalizeReferenceStrength: true,
      );
      final v45 = params(buildGenerateRequest(p, seed: 1, vibes: [vibe, vibe]));
      expect(v45['reference_image_multiple'], ['ENC', 'ENC']);
      expect(v45['reference_strength_multiple'], [0.6, 0.6]);
      expect(v45['reference_information_extracted_multiple'], [1, 1]);
      expect(v45['normalize_reference_strength_multiple'], true);

      final v5 = params(buildGenerateRequest(p..model = ImageModel.v5Full, seed: 1, vibes: [vibe]));
      expect(v5.containsKey('reference_image_multiple'), false);
    });

    test('精准参考优先于 Vibe；局部重绘照官网：V4.5 带精准参考，不带编码 Vibe', () {
      final p = GenerationParams(model: ImageModel.v45Full, steps: 28, prompt: 'x');
      final both = params(buildGenerateRequest(p, seed: 1, vibes: [vibe], precise: [precise]));
      expect(both['director_reference_images'], ['IMG']);
      expect(both['director_reference_descriptions'], [
        {
          'caption': {'base_caption': 'character&style', 'char_captions': <Object>[]},
          'legacy_uc': false,
        },
      ]);
      expect(both['director_reference_strength_values'], [1]);
      expect(both['director_reference_secondary_strength_values'], [0]);
      expect(both['director_reference_information_extracted'], [1]);
      expect(both.containsKey('reference_image_multiple'), false);

      final infill = params(
        buildGenerateRequest(
          p,
          seed: 1,
          image: image,
          mask: mask,
          vibes: [vibe],
          precise: [precise],
        ),
      );
      // 官网 V4.5 重绘照带精准参考；编码过的 Vibe 不发。
      expect(infill['director_reference_images'], ['IMG']);
      final infillVibe = params(
        buildGenerateRequest(p, seed: 1, image: image, mask: mask, vibes: [vibe]),
      );
      expect(infillVibe.containsKey('reference_image_multiple'), false);
      // V5 Full 重绘不能带精准参考。
      p.model = ImageModel.v5Full;
      final v5 = params(
        buildGenerateRequest(p, seed: 1, image: image, mask: mask, precise: [precise]),
      );
      expect(v5.containsKey('director_reference_images'), false);
    });

    test('精准参考的说明文字：V5 的服装开关', () {
      expect(
        preciseCaption(ReferenceType.character, v5: true, sameOutfit: true),
        'character_mainoutfit',
      );
      expect(preciseCaption(ReferenceType.character, v5: true, sameOutfit: false), 'character');
      expect(
        preciseCaption(ReferenceType.characterAndStyle, v5: true, sameOutfit: false),
        'character&style_anyoutfit',
      );
      expect(
        preciseCaption(ReferenceType.characterAndStyle, v5: false, sameOutfit: false),
        'character&style',
      );
      expect(ReferenceType.costume.availableFor(ImageModel.v45Full), false);
      expect(ReferenceType.costume.availableFor(ImageModel.v5Full), true);
    });

    test('精准参考图尺寸：V4.5 三种大图，V5 约 1MP', () {
      expect(preciseReferenceSize(1600, 900, v5: false), (1536, 1024));
      expect(preciseReferenceSize(900, 1600, v5: false), (1024, 1536));
      expect(preciseReferenceSize(1000, 1000, v5: false), (1472, 1472));
      final (w, h) = preciseReferenceSize(832, 1216, v5: true);
      expect(w % 64 + h % 64, 0);
      expect(w * h, lessThanOrEqualTo(1024 * 1024));
      expect(w / h, closeTo(832 / 1216, 0.05));
    });

    test('V5 增强的 Max 和流式参数', () {
      final p = GenerationParams(steps: 28, prompt: 'x', model: ImageModel.v5Full);
      final enhanced = params(
        buildGenerateRequest(p, seed: 1, image: image, upscaledEnhance: true, stream: true),
      );
      expect(enhanced['upscaled_enhance'], true);
      expect(enhanced['stream'], 'msgpack');
      final plain = params(buildGenerateRequest(p, seed: 1, upscaledEnhance: true));
      expect(plain.containsKey('upscaled_enhance'), false);
      expect(plain.containsKey('stream'), false);
    });

    test('随机段每次挑一个，清掉多余的逗号', () {
      expect(hasRandomizer('a, ||b|c||'), true);
      expect(hasRandomizer('a, b'), false);
      final seen = <String>{};
      final random = Random(1);
      for (var i = 0; i < 40; i++) {
        seen.add(resolveRandomizer('1girl, ||red hair|blue hair||, smile', random));
      }
      expect(seen, {'1girl, red hair, smile', '1girl, blue hair, smile'});
      expect(resolveRandomizer('a, ||||, b'), 'a, b');
    });

    test('片段展开：可以嵌套；和官网一样，不存在的和互相引用的去掉并报出来', () {
      final chunks = {'hair': 'long hair, !macro:color!', 'color': 'silver hair'};
      final e = expandMacrosDetailed('1girl, !macro:hair!, !macro: none !', chunks);
      expect(e.text, '1girl, long hair, silver hair, ');
      expect(e.missing, {'none'});
      // 自己引用自己不会死循环。
      final loop = expandMacrosDetailed('x !macro:a!', {'a': 'y !macro:b!', 'b': '!macro:a!'});
      expect(loop.text, 'x y ');
      expect(loop.circular, {'a'});
    });

    test('片段改名、删除时改写引用', () {
      expect(
        renameChunkReferences('a, !macro:x!, !macro:xy!', 'x', 'z'),
        'a, !macro:z!, !macro:xy!',
      );
      expect(inlineChunkReferences('a, !macro:x!', 'x', 'long hair'), 'a, long hair');
    });
  });

  group('旧版模型 V4 / V3', () {
    test('默认引导：V4 5.5，Anime V3 5，Furry V3 6.2；换模型时跟着换', () {
      expect(GenerationParams(model: ImageModel.v4Full).scale, 5.5);
      expect(GenerationParams(model: ImageModel.animeV3).scale, 5.0);
      expect(GenerationParams(model: ImageModel.furryV3).scale, 6.2);
      final p = GenerationParams(model: ImageModel.v45Full, steps: 30);
      p.switchModel(ImageModel.v4Curated);
      expect((p.scale, p.steps), (5.5, 30));
      p.switchModel(ImageModel.furryV3);
      expect(p.scale, 6.2);
    });

    test('负面预设：V4 只有重度、轻度、关闭；V3 选关闭也加 lowres', () {
      expect(ucPresetsFor(ImageModel.v4Full), [UcPreset.heavy, UcPreset.light, UcPreset.none]);
      expect(ucPresetsFor(ImageModel.furryV3), [UcPreset.heavy, UcPreset.light, UcPreset.none]);
      expect(ucPresetsFor(ImageModel.animeV3), contains(UcPreset.humanFocus));
      expect(ucPresetText(ImageModel.animeV3, UcPreset.none), 'lowres');
      expect(ucPresetText(ImageModel.v4Full, UcPreset.none), '');
      expect(
        ucPresetText(ImageModel.v4Curated, UcPreset.heavy),
        startsWith('blurry, lowres, error'),
      );
      expect(ucPresetText(ImageModel.furryV3, UcPreset.light), startsWith('{worst quality}'));
      expect(
        ucPresetText(ImageModel.animeV3, UcPreset.humanFocus),
        endsWith('heart-shaped pupils, glowing eyes'),
      );
      // 没有的预设回到重度。
      final p = GenerationParams(model: ImageModel.v4Full, ucPreset: UcPreset.furryFocus);
      expect(p.effectiveUcPreset, UcPreset.heavy);
    });

    test('V4：结构和 V4.5 一样，带旧版提示词调节开关；Variety+ 用 19', () {
      final p = GenerationParams(
        model: ImageModel.v4Curated,
        prompt: 'x',
        width: 1024,
        height: 1024,
        varietyPlus: true,
        legacyUc: true,
        characters: [CharacterPrompt(prompt: 'girl')],
      );
      final body = buildGenerateRequest(p, seed: 1, stream: true);
      final params = _params(body);
      expect(body['model'], 'nai-diffusion-4-curated-preview');
      expect(params['params_version'], 4);
      expect(params['legacy_uc'], true);
      expect((params['v4_negative_prompt'] as Map)['legacy_uc'], true);
      expect((params['characterPrompts'] as List).length, 1);
      expect(params['skip_cfg_above_sigma'], closeTo(19 * sqrt(1024 * 1024 / (832 * 1216)), 1e-9));
      expect(params['stream'], 'msgpack');
      expect(params.containsKey('sm'), false);
      // 旧版开关只对 V4 有效。
      p.model = ImageModel.v45Full;
      expect(_params(buildGenerateRequest(p, seed: 1))['legacy_uc'], false);
    });

    test('V4 Curated 的重绘模型名没有 preview', () {
      final body = buildGenerateRequest(
        GenerationParams(model: ImageModel.v4Curated, prompt: 'x'),
        seed: 1,
        image: Uint8List(1),
        mask: Uint8List(1),
      );
      expect(body['model'], 'nai-diffusion-4-curated-inpainting');
      expect(
        inpaintingModelFor(GenerationParams(model: ImageModel.furryV3)),
        'nai-diffusion-furry-3-inpainting',
      );
    });

    test('V3：没有 v4_prompt 和角色，不流式；SMEA 自动看图大小', () {
      final p = GenerationParams(
        model: ImageModel.animeV3,
        prompt: 'x',
        decrisper: true,
        smeaDyn: true,
        characters: [CharacterPrompt(prompt: 'girl')],
      );
      var body = buildGenerateRequest(p, seed: 1, stream: true);
      var params = _params(body);
      expect(body['model'], 'nai-diffusion-3');
      expect(params.containsKey('v4_prompt'), false);
      expect(params.containsKey('characterPrompts'), false);
      expect(params.containsKey('legacy_uc'), false);
      expect(params.containsKey('stream'), false);
      expect(params['dynamic_thresholding'], true);
      // 832×1216 不够大，自动时不开 SMEA。
      expect((params['sm'], params['sm_dyn']), (false, false));

      p
        ..width = 1536
        ..height = 1472;
      params = _params(buildGenerateRequest(p, seed: 1));
      expect((params['sm'], params['sm_dyn']), (true, true));

      p
        ..width = 832
        ..height = 1216
        ..autoSmea = false
        ..smea = true;
      params = _params(buildGenerateRequest(p, seed: 1));
      expect((params['sm'], params['sm_dyn']), (true, true));
      // 官网图生图也照发 DYN（只是不按 SMEA 加价）。
      params = _params(buildGenerateRequest(p, seed: 1, image: Uint8List(1)));
      expect((params['sm'], params['sm_dyn']), (true, true));
    });

    test('V3：DDIM 不发噪声调度、不开 SMEA；重绘换回 Euler Ancestral，也没有重绘强度', () {
      final p = GenerationParams(
        model: ImageModel.furryV3,
        prompt: 'x',
        sampler: Sampler.ddim,
        autoSmea: false,
        smea: true,
        inpaintStrength: 0.5,
      );
      var params = _params(buildGenerateRequest(p, seed: 1));
      expect(params['sampler'], 'ddim_v3');
      expect(params.containsKey('noise_schedule'), false);
      expect(params.containsKey('prefer_brownian'), false);
      expect(params['sm'], false);

      params = _params(buildGenerateRequest(p, seed: 1, image: Uint8List(1), mask: Uint8List(1)));
      expect(params['sampler'], 'k_euler_ancestral');
      expect(params['noise_schedule'], 'karras');
      expect(params.containsKey('inpaintImg2ImgStrength'), false);
      expect(params.containsKey('img2img'), false);

      // DDIM 只有 V3 有；换到别的模型按 Euler Ancestral 发。
      p.model = ImageModel.v4Full;
      expect(p.effectiveSampler, Sampler.eulerAncestral);
    });

    test('Native 噪声调度只有 V3 有；V5 固定 Karras', () {
      final p = GenerationParams(model: ImageModel.animeV3, noiseSchedule: NoiseSchedule.native);
      var params = _params(buildGenerateRequest(p..prompt = 'x', seed: 1));
      expect(params['noise_schedule'], 'native');
      expect(params.containsKey('prefer_brownian'), false);
      p.model = ImageModel.v45Full;
      expect(_params(buildGenerateRequest(p, seed: 1))['noise_schedule'], 'karras');
      p
        ..model = ImageModel.v5Full
        ..noiseSchedule = NoiseSchedule.exponential;
      expect(p.effectiveNoiseSchedule, NoiseSchedule.karras);
    });

    test('V3 的 Vibe 发原图，不带标准化；V4 没有精准参考', () {
      const vibe = VibeInput(encoding: 'RAW', strength: 0.6, informationExtracted: 0.8);
      const precise = PreciseInput(
        image: 'IMG',
        caption: 'character',
        strength: 1,
        secondaryStrength: 0,
      );
      var params = _params(
        buildGenerateRequest(
          GenerationParams(model: ImageModel.animeV3, prompt: 'x'),
          seed: 1,
          vibes: [vibe],
        ),
      );
      expect(params['reference_image_multiple'], ['RAW']);
      expect(params['reference_information_extracted_multiple'], [0.8]);
      expect(params.containsKey('normalize_reference_strength_multiple'), false);
      // V3 重绘照发原图 Vibe。
      params = _params(
        buildGenerateRequest(
          GenerationParams(model: ImageModel.animeV3, prompt: 'x'),
          seed: 1,
          image: Uint8List(1),
          mask: Uint8List(1),
          vibes: [vibe],
        ),
      );
      expect(params['reference_image_multiple'], ['RAW']);

      params = _params(
        buildGenerateRequest(
          GenerationParams(model: ImageModel.v4Full, prompt: 'x'),
          seed: 1,
          vibes: [vibe],
          precise: [precise],
        ),
      );
      expect(params.containsKey('director_reference_images'), false);
      expect(params['reference_image_multiple'], ['RAW']);
    });

    test('保存和读回 V3 / V4 的开关', () {
      final p = GenerationParams(
        model: ImageModel.furryV3,
        autoSmea: false,
        smea: true,
        smeaDyn: true,
        decrisper: true,
        legacyUc: true,
      );
      final back = GenerationParams.fromJson(jsonDecode(jsonEncode(p.toJson())));
      expect(back.model, ImageModel.furryV3);
      expect(
        (back.autoSmea, back.smea, back.smeaDyn, back.decrisper, back.legacyUc),
        (false, true, true, true, true),
      );
      expect(GenerationParams.fromJson({}).autoSmea, true);
    });
  });
}

import 'dart:typed_data';

import '../core/png_metadata.dart';
import '../l10n/language.dart';
import 'generation.dart';
import 'references.dart';

/// 从 NovelAI 生成的图里读出来的参数。官网「导入元数据」用。
class ImportedMetadata {
  ImportedMetadata({
    required this.params,
    required this.seed,
    required this.vibes,
    required this.hasCharacters,
    this.deprecated = false,
    this.notReproducible,
    this.hasActualPrompts = false,
    this.vibesNormalized,
  });

  /// 按图里的参数填好的一份参数（基于当前参数，没写到的项保持不变）。
  final GenerationParams params;
  final int? seed;

  /// 图里带的 Vibe 编码。
  final List<VibeReference> vibes;
  final bool hasCharacters;

  /// 官网已经下架的老模型（SD 1.x / 2.x 时代）画的图：官网不让导入设置和种子。
  final bool deprecated;

  /// 这张图为什么单靠参数复现不出来（图生图、局部重绘、Vibe 没带编码、精准参考），能复现时为空。
  final String? notReproducible;

  /// 提示词里有随机段，图里记了实际抽到的内容（官网的「Actual Prompt」）。
  final bool hasActualPrompts;

  /// 按图里几张 Vibe 的强度推出来的「标准化参考强度」：强度加起来约等于 1 时是开着的，
  /// 大于 1 时是关着的，推不出来时为空。
  final bool? vibesNormalized;
}

/// 图里有没有 NovelAI 的生成参数。
bool hasNaiMetadata(Uint8List bytes) => _naiComment(bytes) != null;

/// 和官网一样：Software 写着 NovelAI、Comment 能读、不是导演工具的结果（带 req_type）才算。
Map<String, Object?>? _naiComment(Uint8List bytes) {
  final text = readPngText(bytes);
  if (!(text['Software'] ?? '').contains('NovelAI')) return null;
  final comment = readNovelAiComment(bytes);
  if (comment == null || comment.containsKey('req_type')) return null;
  return comment;
}

/// 官网「清理导入」：去掉 [] {}，逗号后面补空格。
String cleanImportedPrompt(String text) => text
    .replaceAll(RegExp(r'[\[\]{}]'), '')
    .replaceAll(RegExp(r',(?=[^ ])'), ', ')
    .replaceAll(' ,', ',');

/// 读图里的生成参数，没有时返回 null。[current] 提供图里没写的项。
/// [actual] 为真时提示词用图里记的实际抽到的内容（图里有的话）。
/// [switchModel] 是导入时会不会换成图的模型（官网：勾了「设置」或导入 Vibe 才换）；
/// 拆 Furry 前缀、只拆第一段的质量词这些看的是导入后的模型，所以要先知道。
ImportedMetadata? readNaiMetadata(
  Uint8List bytes,
  GenerationParams current, {
  bool actual = false,
  bool switchModel = true,
}) {
  final comment = _naiComment(bytes);
  if (comment == null) return null;
  final text = readPngText(bytes);
  final source = sourceModelOf(text['Source'] ?? '');
  final p = current.copy();
  // 导入后用的模型：换的话是图的模型，不换（或者是官网已经下架的老模型）就是当前模型。
  if (switchModel && source.model != null) {
    p.model = source.model!;
    if (p.model.hasEffort) p.effort = source.medium ? Effort.medium : Effort.high;
  }
  final target = p.model;

  T? get<T>(String key) => comment[key] is T ? comment[key] as T : null;
  Map<String, Object?>? caption(String key) {
    final outer = comment[key];
    final inner = outer is Map ? outer['caption'] : null;
    return inner is Map ? inner.cast<String, Object?>() : null;
  }

  final actualPrompts = comment['actual_prompts'] is Map ? comment['actual_prompts'] as Map : null;
  final useActual = actual && actualPrompts != null;
  Map<String, Object?>? actualCaption(String key) {
    final v = actualPrompts?[key];
    return v is Map ? v.cast<String, Object?>() : null;
  }

  // 角色（拆自动文字块时也要用）。
  final positive = useActual ? actualCaption('prompt') : caption('v4_prompt');
  final negativeCaption = useActual
      ? actualCaption('negative_prompt')
      : caption('v4_negative_prompt');
  final chars = positive?['char_captions'];
  final negChars = negativeCaption?['char_captions'];
  final characters = <CharacterPrompt>[];
  if (chars is List) {
    for (final (i, c) in chars.indexed) {
      if (c is! Map) continue;
      final text = c['char_caption'] is String ? c['char_caption'] as String : '';
      final centers = c['centers'];
      final center = centers is List && centers.isNotEmpty && centers.first is Map
          ? centers.first as Map
          : const {};
      final uc = negChars is List && i < negChars.length && negChars[i] is Map
          ? (negChars[i] as Map)['char_caption']
          : null;
      final lower = text.trimLeft().toLowerCase();
      characters.add(
        CharacterPrompt(
          gender: lower.startsWith('girl')
              ? CharacterGender.female
              : lower.startsWith('boy')
              ? CharacterGender.male
              : CharacterGender.other,
          prompt: text,
          uc: uc is String ? uc : '',
          x: (center['x'] as num?)?.toDouble().clamp(0.0, 1.0) ?? 0.5,
          y: (center['y'] as num?)?.toDouble().clamp(0.0, 1.0) ?? 0.5,
        ),
      );
    }
  }
  final v4 = comment['v4_prompt'];
  final useCoords = v4 is Map && v4['use_coords'] == true;

  // 正向：Furry 前缀、自动文字块、质量词、透明背景是生成时加上去的，照官网拆掉，换成对应的开关。
  var prompt = useActual
      ? (positive?['base_caption'] as String?) ?? text['Description'] ?? ''
      : text['Description'] ??
            (positive?['base_caption'] as String?) ??
            get<String>('prompt') ??
            '';
  if (target.hasModeToggle) {
    p.mode = prompt.startsWith('fur dataset, ') ? PromptMode.furry : PromptMode.anime;
    prompt = prompt.replaceFirst('fur dataset, ', '');
  }
  prompt = removeAutoText(prompt, characters, useCoords: useCoords);
  final quality = _stripQuality(prompt, source, target, comment);
  p
    ..prompt = quality.prompt
    ..quality = quality.preset
    ..transparentBackground = quality.transparent;

  // 负面：V3 选「关闭」时官网也会发 lowres，读回来是空的；开头的 nsfw 先拿掉再认预设，
  // 认不出预设时再放回去。预设按图的模型认。
  var negative =
      (negativeCaption?['base_caption'] as String?) ??
      get<String>('uc') ??
      get<String>('negative_prompt') ??
      '';
  var nsfw = '';
  if (negative == 'lowres') {
    negative = '';
  } else if (negative.startsWith('nsfw')) {
    negative = negative.substring(4);
    nsfw = 'nsfw';
    if (negative.startsWith(', ')) {
      negative = negative.substring(2);
      nsfw += ', ';
    }
  }
  p.ucPreset = UcPreset.none;
  final ucModel = source.model;
  if (ucModel != null && negative.isNotEmpty) {
    final presets = ucPresetsFor(ucModel);
    final hint = comment['tag_hint_uc_preset'];
    final hinted = presets.where((u) => u.tagHint == hint).firstOrNull;
    // 图里记着「关闭」时不拆。
    if (hinted != UcPreset.none) {
      final ordered = [
        ?hinted,
        ...presets.where((u) => u != hinted).toList()
          ..sort((a, b) => ucPresetText(ucModel, b).length - ucPresetText(ucModel, a).length),
      ];
      for (final preset in ordered) {
        final presetText = ucPresetText(ucModel, preset);
        if (preset != UcPreset.none && presetText.isNotEmpty && negative.startsWith(presetText)) {
          p.ucPreset = preset;
          negative = negative.substring(presetText.length).replaceFirst(RegExp(r'^[,\s]+'), '');
          break;
        }
      }
    }
  }
  if (p.ucPreset == UcPreset.none) negative = nsfw + negative;
  p.negativePrompt = negative;

  p
    ..characters = characters
    ..customPositions = useCoords && characters.isNotEmpty;

  // 设置。
  final width = get<num>('width')?.toInt();
  final height = get<num>('height')?.toInt();
  if (width != null && height != null) {
    p
      ..width = snapDimension(width)
      ..height = snapDimension(height);
  }
  final steps = get<num>('steps')?.toInt();
  if (steps != null) p.steps = steps.clamp(1, 50);
  final scale = get<num>('scale')?.toDouble();
  if (scale != null) p.scale = scale.clamp(1.0, 10.0);
  final rescale = get<num>('cfg_rescale')?.toDouble();
  if (rescale != null) p.cfgRescale = rescale.clamp(0.0, 1.0);
  // 很老的图采样器写成 nai_smea / nai_smea_dyn，官网换成 Euler Ancestral 加 SMEA。
  final samplerId = comment['sampler'];
  final legacySmea = samplerId == 'nai_smea' || samplerId == 'nai_smea_dyn';
  final sampler = legacySmea ? Sampler.eulerAncestral : Sampler.byId(samplerId);
  if (sampler != null) p.sampler = sampler;
  var schedule = NoiseSchedule.byId(comment['noise_schedule']);
  // V4 没有 Native，官网换成 Karras。
  if (schedule == NoiseSchedule.native && !p.model.isV3) schedule = NoiseSchedule.karras;
  if (schedule != null) p.noiseSchedule = schedule;
  final samples = get<num>('n_samples')?.toInt();
  if (samples != null) p.nSamples = samples.clamp(1, maxImagesFor(p.width, p.height));
  p.varietyPlus = comment['skip_cfg_above_sigma'] is num;
  if (p.model.isV3) {
    final smeaDyn = comment['sm_dyn'] == true || samplerId == 'nai_smea_dyn';
    final smea = comment['sm'] == true || legacySmea || smeaDyn;
    // 官网：自动 SMEA 跟着当前的开关，但和图里的 SMEA、尺寸对不上时关掉。
    final big = p.width * p.height >= autoSmeaPixels;
    p
      ..smea = smea
      ..smeaDyn = smeaDyn
      ..autoSmea = current.autoSmea && smea == big
      ..decrisper = comment['dynamic_thresholding'] == true;
  }
  if (p.model.hasLegacyUc) {
    final negativeV4 = comment['v4_negative_prompt'];
    p.legacyUc = negativeV4 is Map && negativeV4['legacy_uc'] == true;
  }
  final strength = get<num>('strength')?.toDouble();
  if (strength != null && strength > 0 && strength < 1) p.strength = strength;
  final noise = get<num>('noise')?.toDouble();
  if (noise != null && noise >= 0 && noise < 1) p.noise = noise;

  // 为什么复现不出来（官网导入框里的提示）。
  final refs = comment['reference_image_multiple'];
  final refStrengths = comment['reference_strength_multiple'];
  final director = comment['director_reference_strengths'];
  final notReproducible = switch (comment['request_type']) {
    'Img2ImgRequest' => tr.imageToImage,
    'NativeInfillingRequest' => tr.inpaint,
    _ when refStrengths is List && refStrengths.isNotEmpty && (refs is! List || refs.isEmpty) =>
      tr.vibeWithoutEncoding,
    _ when director is List && director.isNotEmpty => tr.preciseReference,
    _ => null,
  };

  bool? normalized;
  if (refStrengths is List && refStrengths.length > 1) {
    final sum = refStrengths.fold<double>(0, (a, b) => a + (b is num ? b.abs().toDouble() : 0));
    if (sum >= 0.99 && sum <= 1.01) {
      normalized = true;
    } else if (sum > 1) {
      normalized = false;
    }
  }

  final seed = get<num>('seed')?.toInt();
  return ImportedMetadata(
    params: p,
    seed: seed != null && isValidSeed(seed) ? seed : null,
    vibes: vibesFromComment(comment, p.model.id),
    hasCharacters: p.characters.isNotEmpty,
    deprecated: source.deprecated,
    notReproducible: notReproducible,
    hasActualPrompts: actualPrompts != null,
    vibesNormalized: normalized,
  );
}

/// 一种可能加在提示词上的质量词。
typedef _QualityTags = ({QualityPreset preset, String? prefix, String? suffix, bool transparent});

/// 照官网拆质量词（和透明背景）：
/// - 按图的模型的质量词认，只认段尾（老模型是段首）正好是这串的；
/// - 图里记了档位就先试那一档，记的是「关闭」就不拆；记了透明背景才拆透明背景；
/// - 导入后是 V3：每段都要有，每段都拆；V4 以后只拆第一段（「text:」前面那部分）。
({String prompt, QualityPreset preset, bool transparent}) _stripQuality(
  String prompt,
  SourceModel source,
  ImageModel target,
  Map<String, Object?> comment,
) {
  final m = source.model;
  final presets = <_QualityTags>[
    if (m == null)
      (
        preset: QualityPreset.standard,
        prefix: source.legacyQualityPrefix,
        suffix: null,
        transparent: false,
      )
    else ...[
      (
        preset: QualityPreset.standard,
        prefix: null,
        suffix: qualityTagsFor(m, QualityPreset.standard),
        transparent: false,
      ),
      if (m.hasLightQuality)
        (
          preset: QualityPreset.light,
          prefix: null,
          suffix: qualityTagsFor(m, QualityPreset.light),
          transparent: false,
        ),
    ],
  ];
  const transparentTag = 'transparent background';
  _QualityTags withTransparent(_QualityTags? q) => (
    preset: q?.preset ?? QualityPreset.none,
    prefix: q?.prefix,
    suffix: q?.suffix == null ? transparentTag : '$transparentTag, ${q!.suffix}',
    transparent: true,
  );
  final transparent = comment['tag_hint_transparent_background'] == true;
  var candidates = [
    if (transparent) ...[for (final q in presets) withTransparent(q), withTransparent(null)],
    ...presets,
  ];
  final hint = comment['tag_hint_qt'];
  if (hint is num) {
    if (hint == QualityPreset.none.tagHint) {
      candidates = [if (transparent) withTransparent(null)];
    } else {
      final hinted = presets.where((q) => q.preset.tagHint == hint).firstOrNull;
      if (hinted != null) {
        candidates = [if (transparent) withTransparent(hinted), hinted, ...candidates];
      }
    }
  }

  var preset = QualityPreset.none;
  var transparentOn = false;
  var out = prompt;
  final parts = splitPromptParts(prompt);
  if (!target.hasCharacters) {
    for (final q in candidates) {
      final stripped = [for (final part in parts) _stripTags(part, q)];
      if (stripped.every((s) => s != null)) {
        preset = q.preset;
        transparentOn = q.transparent;
        out = stripped.join('|');
        break;
      }
    }
    return (prompt: out, preset: preset, transparent: transparentOn);
  }
  final first = parts[0];
  final marker = textMarker.firstMatch(first);
  var head = marker == null ? first : first.substring(0, marker.start);
  final tail = marker == null ? '' : first.substring(marker.start);
  for (final q in candidates) {
    final stripped = _stripTags(head, q);
    if (stripped != null) {
      preset = q.preset;
      transparentOn = q.transparent;
      head = stripped;
      break;
    }
  }
  parts[0] = head + tail;
  return (prompt: parts.join('|'), preset: preset, transparent: transparentOn);
}

/// 官网的拆法：段尾是「, 质量词」（或整段就是质量词）才拆，段首同理；对不上返回 null。
String? _stripTags(String text, _QualityTags q) {
  final prefix = q.prefix ?? '';
  final suffix = q.suffix ?? '';
  if (prefix.isEmpty && suffix.isEmpty) return null;
  var out = text;
  if (suffix.isNotEmpty) {
    if (out == suffix) {
      out = '';
    } else if (out.endsWith(', $suffix')) {
      out = out.substring(0, out.length - suffix.length - 2);
    } else {
      return null;
    }
  }
  if (prefix.isNotEmpty) {
    if (out == prefix) {
      out = '';
    } else if (out.startsWith('$prefix, ')) {
      out = out.substring(prefix.length + 2);
    } else {
      return null;
    }
  }
  return out;
}

/// 图是哪个模型画的。
class SourceModel {
  const SourceModel(this.model, {this.medium = false, this.legacyQualityPrefix});

  /// Esora 里对应的模型；官网已经下架的老模型（SD 1.x / 2.x 时代）为空。
  final ImageModel? model;

  /// V5 Full 的节省档（Medium）。
  final bool medium;

  /// 老模型的质量词，加在提示词开头。
  final String? legacyQualityPrefix;

  /// 官网已经下架的老模型画的，官网不让导入设置和种子。
  bool get deprecated => model == null;
}

/// 照官网前端按 PNG 的 Source 认模型（如「NovelAI Diffusion V5 81E2A1BD」，按整串对照）。
/// 认不出的（包括直接写模型名的）和官网一样当成 V5 Curated。
SourceModel sourceModelOf(String source) {
  bool any(String head, String hashes) => hashes.split(' ').any((h) => source == '$head $h');
  if (source.contains('NovelAI Diffusion V5')) {
    const v5 = 'NovelAI Diffusion V5';
    if (any(v5, '81E2A1BD 657484A5 0ADF9AB7')) return const SourceModel(ImageModel.v5Full);
    if (any(v5, '93F4BD30 70AB5786')) return const SourceModel(ImageModel.v5Full, medium: true);
    return const SourceModel(ImageModel.v5Curated);
  }
  if (source.contains('NovelAI Diffusion V4') ||
      source.contains('DiffusionModelMetaName.NAIv4next')) {
    const next = 'DiffusionModelMetaName.NAIv4next';
    const v45 = 'NovelAI Diffusion V4.5';
    const v4 = 'NovelAI Diffusion V4';
    if (any(next, '4BDE2A90') || any(v45, '4BDE2A90 1229B44F B9F340FD F3D95188')) {
      return const SourceModel(ImageModel.v45Full);
    }
    if (any(next, 'C02D4F98') ||
        any(v45, 'C02D4F98 5AB81C7C B5A2A797') ||
        any(v4, '5AB81C7C B5A2A797')) {
      return const SourceModel(ImageModel.v45Curated);
    }
    if (any(v4, '37442FCA 4F49EC75 CA4B7203 79F47848 F6302A9D')) {
      return const SourceModel(ImageModel.v4Full);
    }
    if (any(v4, '7ABFFA2A C1CCBA86 770A9E12')) return const SourceModel(ImageModel.v4Curated);
    return SourceModel(source.contains('V4.5') ? ImageModel.v45Curated : ImageModel.v4Curated);
  }
  const sd = 'Stable Diffusion';
  const sdxl = 'Stable Diffusion XL';
  // SD 2.x 时代的 V2 质量词是「very aesthetic, best quality, absurdres」，更早的是「masterpiece, best quality」。
  if (any(sd, '49BFAF6A F1022D28')) {
    return const SourceModel(null, legacyQualityPrefix: 'very aesthetic, best quality, absurdres');
  }
  if (any(sd, '1D44365E F4D50568 81274D13 3B3287AF 4CC42576 1D09C008 1D09D794 F64BA557')) {
    return const SourceModel(null, legacyQualityPrefix: 'masterpiece, best quality');
  }
  if (any(sdxl, 'B0BDF6C1 C1E1DE52 7BCCAA2C 1120E6A9 8BA2AF87')) {
    return const SourceModel(ImageModel.animeV3);
  }
  if (any(sdxl, '4BE8C60C C8704949 37C2B166 F306816B 9CC2F394')) {
    return const SourceModel(ImageModel.furryV3);
  }
  return const SourceModel(ImageModel.v5Curated);
}

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../l10n/language.dart';
import 'models.dart';

export 'models.dart';

enum CharacterGender {
  female('girl, '),
  male('boy, '),
  other('');

  const CharacterGender(this.starter);

  String get label => switch (this) {
    CharacterGender.female => tr.female,
    CharacterGender.male => tr.male,
    CharacterGender.other => tr.other,
  };

  /// 新建角色时预填的提示词。
  final String starter;
}

/// 一个角色的提示词和位置（位置是画面上的相对坐标，0 到 1）。
/// V4.5 的角色位置吸附到 5 × 5 格子的中心（0.1、0.3 … 0.9）。
double snapToCharacterGrid(double v) => ((v * 5).floor().clamp(0, 4) * 2 + 1) / 10;

/// 官网给新角色找位置的顺序：先中间一排（中、左、右、最左、最右），再按离中心由近到远。
final List<(double, double)> characterSpots = [
  for (final x in const [0.5, 0.3, 0.7, 0.1, 0.9]) (x, 0.5),
  ...() {
    final rest = [
      for (final y in const [0.1, 0.3, 0.7, 0.9])
        for (final x in const [0.1, 0.3, 0.5, 0.7, 0.9]) (x, y),
    ];
    double d((double, double) p) => sqrt(pow(p.$1 - 0.5, 2) + pow(p.$2 - 0.5, 2));
    rest.sort((a, b) {
      final c = d(a).compareTo(d(b));
      if (c != 0) return c;
      final cy = (a.$2 - 0.5).abs().compareTo((b.$2 - 0.5).abs());
      if (cy != 0) return cy;
      final cx = a.$1.compareTo(b.$1);
      return cx != 0 ? cx : a.$2.compareTo(b.$2);
    });
    return rest;
  }(),
];

/// 第一个没被占的位置。[freeform]（V5）时离已有角色不到 0.1 算占了，否则按格子算。
(double, double) freeCharacterSpot(List<CharacterPrompt> existing, {required bool freeform}) {
  for (final spot in characterSpots) {
    final taken = existing.any(
      (c) => freeform
          ? sqrt(pow(c.x - spot.$1, 2) + pow(c.y - spot.$2, 2)) < 0.1
          : snapToCharacterGrid(c.x) == spot.$1 && snapToCharacterGrid(c.y) == spot.$2,
    );
    if (!taken) return spot;
  }
  return (0.5, 0.5);
}

/// 叠在一起的角色（下标）。[freeform]（V5）时两个角色中心距离不到 0.1 算重叠，否则在同一格算。
Set<int> overlappingCharacters(List<CharacterPrompt> chars, {required bool freeform}) {
  final out = <int>{};
  for (var i = 0; i < chars.length; i++) {
    for (var j = i + 1; j < chars.length; j++) {
      final a = chars[i], b = chars[j];
      final hit = freeform
          ? sqrt(pow(a.x - b.x, 2) + pow(a.y - b.y, 2)) < 0.1
          : snapToCharacterGrid(a.x) == snapToCharacterGrid(b.x) &&
                snapToCharacterGrid(a.y) == snapToCharacterGrid(b.y);
      if (hit) out.addAll([i, j]);
    }
  }
  return out;
}

class CharacterPrompt {
  CharacterPrompt({
    this.gender = CharacterGender.female,
    String? prompt,
    this.uc = '',
    this.x = 0.5,
    this.y = 0.5,
    this.enabled = true,
  }) : prompt = prompt ?? gender.starter;

  CharacterGender gender;
  String prompt;
  String uc;
  double x;
  double y;
  bool enabled;

  Map<String, Object?> toJson() => {
    'gender': gender.name,
    'prompt': prompt,
    'uc': uc,
    'x': x,
    'y': y,
    'enabled': enabled,
  };

  factory CharacterPrompt.fromJson(Map<String, Object?> json) {
    double coord(Object? v) => v is num ? v.toDouble().clamp(0.0, 1.0) : 0.5;
    return CharacterPrompt(
      gender: CharacterGender.values.asNameMap()[json['gender']] ?? CharacterGender.other,
      prompt: json['prompt'] is String ? json['prompt'] as String : '',
      uc: json['uc'] is String ? json['uc'] as String : '',
      x: coord(json['x']),
      y: coord(json['y']),
      enabled: json['enabled'] != false,
    );
  }
}

/// 生成方式：文生图、图生图（有基础图）、局部重绘（基础图加蒙版）。
enum GenerateAction {
  generate,
  img2img,
  infill;

  String get label => switch (this) {
    GenerateAction.generate => tr.textToImage,
    GenerateAction.img2img => tr.imageToImage,
    GenerateAction.infill => tr.inpaint,
  };
}

/// 图生图强度的默认值，和官网一样。
const defaultStrength = 0.7;

/// 一次生成的全部参数。界面直接改这里的字段。
/// 基础图和蒙版不在这里：它们只在这次打开程序时有效，不保存，复用参数时也不带。
class GenerationParams {
  GenerationParams({
    this.prompt = '',
    this.negativePrompt = '',
    this.model = ImageModel.v5Curated,
    this.effort = Effort.medium,
    this.mode = PromptMode.anime,
    this.width = 832,
    this.height = 1216,
    this.nSamples = 1,
    this.steps = defaultSteps,
    double? scale,
    this.cfgRescale = 0.0,
    this.seed,
    this.sampler = Sampler.eulerAncestral,
    this.noiseSchedule = NoiseSchedule.karras,
    this.varietyPlus = false,
    this.quality = QualityPreset.standard,
    this.ucPreset = UcPreset.heavy,
    this.transparentBackground = false,
    this.customPositions = false,
    this.strength = defaultStrength,
    this.noise = 0.0,
    this.inpaintStrength = 1.0,
    this.normalizeReferenceStrength = true,
    this.autoSmea = true,
    this.smea = false,
    this.smeaDyn = false,
    this.decrisper = false,
    this.legacyUc = false,
    List<CharacterPrompt>? characters,
  }) : scale = scale ?? model.defaultScale,
       characters = characters ?? [];

  /// 官网的默认步数（各模型都是 23）。
  static const defaultSteps = 23;

  String prompt;
  String negativePrompt;
  ImageModel model;
  Effort effort;
  PromptMode mode;
  int width;
  int height;
  int nSamples;
  int steps;
  double scale;
  double cfgRescale;

  /// 为空表示每次随机。
  int? seed;
  Sampler sampler;
  NoiseSchedule noiseSchedule;
  bool varietyPlus;
  QualityPreset quality;
  UcPreset ucPreset;
  bool transparentBackground;

  /// false 是「AI 自动」安排角色位置。
  bool customPositions;
  List<CharacterPrompt> characters;

  /// 图生图：AI 能改动基础图多少，越高越不像原图。
  double strength;

  /// 图生图：加进基础图的噪声，越高越容易长出新细节。
  double noise;

  /// 局部重绘：蒙版里的部分改动多少，1 是完全重画。
  double inpaintStrength;

  /// Vibe：把各张的参考强度按比例缩到总和为 1。官网默认开。
  bool normalizeReferenceStrength;

  /// V3：开着时只在大图上用 SMEA（官网默认开），关掉后看 [smea]。
  bool autoSmea;

  /// V3：SMEA，大图更稳。
  bool smea;

  /// V3：SMEA 的 DYN 变体。
  bool smeaDyn;

  /// V3：Decrisp，减少引导值高时的瑕疵（接口里是 dynamic_thresholding）。
  bool decrisper;

  /// V4：旧版提示词调节模式（官网标着不推荐）。
  bool legacyUc;

  /// 有精准参考图时只能用标准档（官网规定）。不保存，由控制器按参考图设置。
  bool highEffortOnly = false;

  /// 实际用的是不是节省档（Medium）。官网 V5 Full 默认是节省档。
  bool get isMedium => model.hasEffort && effort == Effort.medium && !highEffortOnly;

  /// 官网按模型分开存的设置（`imagegen-params-模型名`）。提示词、负面提示词、角色、
  /// 动漫 / Furry 模式、档位是各模型共用的。
  static const modelKeys = [
    'width',
    'height',
    'nSamples',
    'steps',
    'scale',
    'cfgRescale',
    'seed',
    'sampler',
    'noiseSchedule',
    'varietyPlus',
    'quality',
    'ucPreset',
    'transparentBackground',
    'customPositions',
    'strength',
    'noise',
    'inpaintStrength',
    'normalizeReferenceStrength',
    'autoSmea',
    'smea',
    'smeaDyn',
    'decrisper',
    'legacyUc',
  ];

  /// 当前模型的那一套设置。
  Map<String, Object?> modelSettings() {
    final json = toJson();
    return {for (final k in modelKeys) k: json[k]};
  }

  /// 换模型。和官网一样，先把当前模型的设置存进 [store]，再换成新模型上次用的设置；
  /// 新模型没用过时用它的默认设置。没给 [store] 时只换模型和（默认值不同时的）引导值。
  void switchModel(ImageModel to, {Map<String, Map<String, Object?>>? store}) {
    if (to == model) return;
    if (store == null) {
      if (to.defaultScale != model.defaultScale) scale = to.defaultScale;
      model = to;
      return;
    }
    store[model.id] = modelSettings();
    final saved = store[to.id] ?? GenerationParams(model: to).modelSettings();
    final next = GenerationParams.fromJson({...toJson(), ...saved, 'model': to.id});
    model = to;
    width = next.width;
    height = next.height;
    nSamples = next.nSamples;
    steps = next.steps;
    scale = next.scale;
    cfgRescale = next.cfgRescale;
    seed = next.seed;
    sampler = next.sampler;
    noiseSchedule = next.noiseSchedule;
    varietyPlus = next.varietyPlus;
    quality = next.quality;
    ucPreset = next.ucPreset;
    transparentBackground = next.transparentBackground;
    customPositions = next.customPositions;
    strength = next.strength;
    noise = next.noise;
    inpaintStrength = next.inpaintStrength;
    normalizeReferenceStrength = next.normalizeReferenceStrength;
    autoSmea = next.autoSmea;
    smea = next.smea;
    smeaDyn = next.smeaDyn;
    decrisper = next.decrisper;
    legacyUc = next.legacyUc;
  }

  /// 接口里实际用的模型名。
  String get wireModel => isMedium ? mediumModelId : model.id;

  int get effectiveSteps => isMedium ? mediumSteps : steps;
  Sampler get effectiveSampler =>
      isMedium || !samplersFor(model).contains(sampler) ? Sampler.eulerAncestral : sampler;
  double get effectiveCfgRescale => isMedium ? 0 : cfgRescale;

  /// 实际用的噪声调度：V5 固定 Karras，当前模型没有的回到 Karras。DDIM 不发这一项。
  NoiseSchedule get effectiveNoiseSchedule {
    if (model.isV5 || !noiseSchedulesFor(model).contains(noiseSchedule)) {
      return NoiseSchedule.karras;
    }
    return noiseSchedule;
  }

  /// V3 实际开没开 SMEA：开着「自动」时看图够不够大；DDIM 不能用。
  bool get effectiveSmea {
    if (!model.hasSmea || effectiveSampler == Sampler.ddim) return false;
    return autoSmea ? width * height >= autoSmeaPixels : smea;
  }

  bool get effectiveSmeaDyn => effectiveSmea && smeaDyn;
  bool get effectiveDecrisper => model.hasDecrisper && decrisper;
  bool get effectiveLegacyUc => model.hasLegacyUc && legacyUc;

  /// V3 没有模式切换，按动漫处理（不加 Furry 前缀）。
  PromptMode get effectiveMode => model.hasModeToggle ? mode : PromptMode.anime;

  /// Medium 固定用重度预设；当前模型没有的预设也回到重度。
  UcPreset get effectiveUcPreset =>
      isMedium || !ucPresetsFor(model).contains(ucPreset) ? UcPreset.heavy : ucPreset;

  QualityPreset get effectiveQuality =>
      !model.hasLightQuality && quality == QualityPreset.light ? QualityPreset.standard : quality;

  bool get effectiveTransparentBackground =>
      model.hasTransparentBackground && transparentBackground;
  bool get effectiveVarietyPlus => model.hasVarietyPlus && varietyPlus;

  /// 会发给服务器的角色：已启用、有内容，不超过模型上限。
  List<CharacterPrompt> get activeCharacters =>
      characters.where((c) => c.enabled && c.prompt.isNotEmpty).take(model.maxCharacters).toList();

  GenerationParams copy() => GenerationParams.fromJson(toJson());

  Map<String, Object?> toJson() => {
    'prompt': prompt,
    'negativePrompt': negativePrompt,
    'model': model.id,
    'effort': effort.name,
    'mode': mode.name,
    'width': width,
    'height': height,
    'nSamples': nSamples,
    'steps': steps,
    'scale': scale,
    'cfgRescale': cfgRescale,
    'seed': seed,
    'sampler': sampler.id,
    'noiseSchedule': noiseSchedule.id,
    'varietyPlus': varietyPlus,
    'quality': quality.name,
    'ucPreset': ucPreset.id,
    'transparentBackground': transparentBackground,
    'customPositions': customPositions,
    'strength': strength,
    'noise': noise,
    'inpaintStrength': inpaintStrength,
    'normalizeReferenceStrength': normalizeReferenceStrength,
    'autoSmea': autoSmea,
    'smea': smea,
    'smeaDyn': smeaDyn,
    'decrisper': decrisper,
    'legacyUc': legacyUc,
    'characters': [for (final c in characters) c.toJson()],
  };

  /// 读取保存过的参数；缺的、不合法的项用默认值。也认第一版的旧字段。
  factory GenerationParams.fromJson(Map<String, Object?> json) {
    final d = GenerationParams();
    T pick<T>(String key, T fallback) {
      final value = json[key];
      return value is T ? value : fallback;
    }

    int dimension(String key, int fallback) {
      final v = json[key];
      return v is num ? snapDimension(v.toInt()) : fallback;
    }

    final modelId = json['model'];
    final medium = modelId == mediumModelId;
    final model = medium ? ImageModel.v5Full : ImageModel.byId(modelId) ?? d.model;
    final width = dimension('width', d.width);
    final height = dimension('height', d.height);
    final seed = json['seed'];
    final characters = json['characters'];
    // 第一版用 qualityTags（开关）和 negativePreset（预设 id）。
    final oldQuality = json['qualityTags'];
    final quality =
        QualityPreset.values.asNameMap()[json['quality']] ??
        (oldQuality == false ? QualityPreset.none : d.quality);

    return GenerationParams(
      prompt: pick('prompt', d.prompt),
      negativePrompt: pick('negativePrompt', d.negativePrompt),
      model: model,
      effort: medium ? Effort.medium : Effort.values.asNameMap()[json['effort']] ?? d.effort,
      mode: PromptMode.values.asNameMap()[json['mode']] ?? d.mode,
      width: width,
      height: height,
      nSamples: pick<num>('nSamples', d.nSamples).toInt().clamp(1, maxImagesFor(width, height)),
      steps: pick<num>('steps', d.steps).toInt().clamp(1, 50),
      scale: pick<num>('scale', model.defaultScale).toDouble().clamp(1.0, 10.0),
      cfgRescale: pick<num>('cfgRescale', d.cfgRescale).toDouble().clamp(0.0, 1.0),
      seed: seed is num && isValidSeed(seed.toInt()) ? seed.toInt() : null,
      sampler: Sampler.byId(json['sampler']) ?? d.sampler,
      noiseSchedule: NoiseSchedule.byId(json['noiseSchedule']) ?? d.noiseSchedule,
      varietyPlus: pick('varietyPlus', d.varietyPlus),
      quality: quality,
      ucPreset: UcPreset.byId(json['ucPreset'] ?? json['negativePreset']) ?? d.ucPreset,
      transparentBackground: pick('transparentBackground', d.transparentBackground),
      customPositions: pick('customPositions', d.customPositions),
      strength: pick<num>('strength', d.strength).toDouble().clamp(0.01, 0.99),
      noise: pick<num>('noise', d.noise).toDouble().clamp(0.0, 0.99),
      inpaintStrength: pick<num>('inpaintStrength', d.inpaintStrength).toDouble().clamp(0.01, 1.0),
      normalizeReferenceStrength: pick('normalizeReferenceStrength', d.normalizeReferenceStrength),
      autoSmea: pick('autoSmea', d.autoSmea),
      smea: pick('smea', d.smea),
      smeaDyn: pick('smeaDyn', d.smeaDyn),
      decrisper: pick('decrisper', d.decrisper),
      legacyUc: pick('legacyUc', d.legacyUc),
      characters: characters is List
          ? [
              for (final c in characters.whereType<Map<String, Object?>>())
                CharacterPrompt.fromJson(c),
            ]
          : [],
    );
  }
}

const maxSeed = 4294967295;

bool isValidSeed(int seed) => seed >= 0 && seed <= maxSeed;

int randomSeed([Random? random]) => (random ?? Random()).nextInt(maxSeed);

/// 去掉首尾空白和多余的逗号。
String _cleanTags(String text) =>
    text.trim().replaceFirst(RegExp(r'^[,\s]+'), '').replaceFirst(RegExp(r'[,\s]+$'), '');

/// 把 [tags] 里提示词还没有的标签接到末尾。
String appendTags(String prompt, String tags) {
  final base = _cleanTags(prompt);
  final existing = base.split(',').map((t) => t.trim().toLowerCase()).toSet();
  final added = tags
      .split(',')
      .map((t) => t.trim())
      .where((t) => t.isNotEmpty && !existing.contains(t.toLowerCase()));
  return [if (base.isNotEmpty) base, ...added].join(', ');
}

/// 用逗号拼接几段提示词，跳过空的。
String joinTags(Iterable<String> parts) =>
    parts.map(_cleanTags).where((p) => p.isNotEmpty).join(', ');

/// 官网认「text:」文字块的写法（前面是开头、空白或标点，后面不能再跟冒号）。
final textMarker = RegExp(r'(?:^|\s|[,.:[\]{}、。])text:(?!:)', caseSensitive: false);

/// 官网的提示词分段：按 `|` 拆开，`||…||` 随机段里的 `|` 不算；前 5 段各算一段，
/// 后面的合成第 6 段。
List<String> splitPromptParts(String text) {
  final hidden = text
      .split('||')
      .indexed
      .map((e) => e.$1.isOdd ? e.$2.split('|').join('\u{103b9}') : e.$2)
      .join('\u{12137}');
  final parts = hidden.split('|');
  final out = [...parts.take(5), if (parts.length > 5) parts.skip(5).join('|')];
  return [for (final p in out) p.replaceAll('\u{103b9}', '|').replaceAll('\u{12137}', '||')];
}

/// 质量词（和透明背景）要接在提示词后面的那一串。官网把透明背景放在质量词前面。
String qualitySuffix(GenerationParams p) {
  final q = qualityTagsFor(p.model, p.effectiveQuality);
  if (!p.effectiveTransparentBackground) return q;
  return q.isEmpty ? 'transparent background' : 'transparent background, $q';
}

/// 官网接后缀的方式：直接用「, 」接上，不去重也不清理。
String withSuffix(String text, String suffix) =>
    suffix.isEmpty ? text : (text.isEmpty ? suffix : '$text, $suffix');

/// 照官网把质量词加进提示词：V4 以后只加在第一段，第一段里有「text:」时加在它前面；
/// V3 每段都加，段尾的混合权重 `:0.5` 留在最后。
String applyQualitySuffix(ImageModel model, String text, String suffix) {
  if (suffix.isEmpty) return text;
  if (model.hasCharacters) {
    final parts = splitPromptParts(text);
    final first = parts[0];
    final marker = textMarker.firstMatch(first);
    if (marker == null) {
      parts[0] = withSuffix(first, suffix);
    } else {
      final segments = first.split(textMarker);
      segments[0] = withSuffix(segments[0], suffix);
      parts[0] = segments.join(marker[0]!);
    }
    return parts.join('|');
  }
  return text
      .split('|')
      .map((part) {
        final weight = RegExp(r':[\d.]+$').firstMatch(part)?[0] ?? '';
        return withSuffix(part.substring(0, part.length - weight.length), suffix) + weight;
      })
      .join('|');
}

/// 官网 V5 的自动文字块：提示词和角色提示词里用引号括起来的文字，自动拼成
/// 「teXt: …」接在第一段后面。已经自己写了「text:」时不加。
String addAutoText(String text, List<CharacterPrompt> characters, {required bool useCoords}) {
  final chars = [
    for (final c in characters)
      if (c.enabled && c.prompt.isNotEmpty) c,
  ];
  if (textMarker.hasMatch(text) || chars.any((c) => textMarker.hasMatch(c.prompt))) return text;
  final parts = splitPromptParts(text);
  final quotes = _autoTextQuotes(parts[0], chars, useCoords);
  if (quotes.isEmpty) return text;
  final block = 'teXt: ${quotes.join('\n\n')}';
  final head = parts[0].replaceFirst(RegExp(r'[\s,]+$'), '');
  parts[0] = head.isNotEmpty ? '$head, $block' : block;
  return parts.join('|');
}

/// 自动文字块的写法：和「text:」一样，只是区分大小写的「teXt:」。
final _autoTextMarker = RegExp(r'(?:^|\s|[,.:[\]{}、。])teXt:(?!:)');

/// 官网导入图片参数时去掉自动文字块：每段里「teXt:」后面正好是按引号拼出来的内容时，
/// 去掉这块和前面多余的逗号空白；自己写的文字块留着。
String removeAutoText(String text, List<CharacterPrompt> characters, {required bool useCoords}) {
  final chars = [
    for (final c in characters)
      if (c.enabled && c.prompt.isNotEmpty) c,
  ];
  return splitPromptParts(text)
      .map((part) {
        final m = _autoTextMarker.firstMatch(part);
        if (m == null) return part;
        final head = part.substring(0, m.start);
        final block = part.substring(m.end).trim();
        if (block != _autoTextQuotes(head, chars, useCoords).join('\n\n')) return part;
        return head.replaceFirst(RegExp(r'[\s,]+$'), '');
      })
      .join('|');
}

List<String> _autoTextQuotes(String prompt, List<CharacterPrompt> chars, bool useCoords) {
  // 自定义位置时按画面上从上到下、从左到右的顺序（官网按纵向间隔把角色分成几行）。
  List<List<CharacterPrompt>> rows(List<CharacterPrompt> list) {
    if (list.length <= 1) return [list];
    final spread = list.last.y - list.first.y;
    var at = 1;
    var gap = -1.0;
    for (var i = 1; i < list.length; i++) {
      final d = list[i].y - list[i - 1].y;
      if (d > gap) {
        gap = d;
        at = i;
      }
    }
    if (spread <= .15 && gap <= .1) return [list];
    return [...rows(list.sublist(0, at)), ...rows(list.sublist(at))];
  }

  final ordered = useCoords
      ? rows(_stableSorted(chars, (a, b) => a.y.compareTo(b.y)))
            .expand((row) => _stableSorted(row, (a, b) => a.x.compareTo(b.x)))
            .toList()
      : chars;
  final groups = [_quotedTexts(prompt), for (final c in ordered) _quotedTexts(c.prompt)];
  final all = groups.expand((g) => g).join();
  final cjk = RegExp(r'[　-〿぀-ゟ゠-ヿ＀-ﾟ一-龯㐀-䶿]', unicode: true).allMatches(all).length;
  // 中日文为主时（竖排从右往左读）每组倒过来。
  if (cjk > 0 && cjk / all.length > .3) {
    return [for (final g in groups) ...g.reversed];
  }
  return [for (final g in groups) ...g];
}

List<T> _stableSorted<T>(List<T> list, int Function(T a, T b) compare) {
  final out = [...list];
  for (var i = 1; i < out.length; i++) {
    final v = out[i];
    var j = i - 1;
    while (j >= 0 && compare(out[j], v) > 0) {
      out[j + 1] = out[j];
      j--;
    }
    out[j + 1] = v;
  }
  return out;
}

/// 照官网找引号里的文字：英文双引号、弯引号、「」，单引号前面要是空白或标点，
/// 结尾的单引号后面紧跟字母数字时当成撇号。
List<String> _quotedTexts(String text) {
  const pairs = {'"': '"', '“': '”', '「': '」', "'": "'", '‘': '’'};
  final letter = RegExp(r'[\p{L}\p{N}]', unicode: true);
  final out = <String>[];
  var i = 0;
  while (i < text.length) {
    final close = pairs[text[i]];
    final opens =
        close != null && (text[i] != "'" || i == 0 || RegExp(r'[\s,.]').hasMatch(text[i - 1]));
    if (!opens) {
      i++;
      continue;
    }
    final apostrophe = close == "'" || close == '’';
    var j = i + 1;
    while (j < text.length &&
        (text[j] != close || (apostrophe && j + 1 < text.length && letter.hasMatch(text[j + 1])))) {
      j++;
    }
    if (j >= text.length) {
      i++;
      continue;
    }
    final content = text.substring(i + 1, j).trim();
    if (content.isNotEmpty) out.add(content);
    i = j + 1;
  }
  return out;
}

/// 官网增强时（非 Max）给 V4.5 / V5 加的一段，放在「text:」前面或最后。
String addEnhanceTags(String text) {
  if (text.contains('upscaled, blurry')) return text;
  const add = ', -2::upscaled, blurry::,';
  final m = textMarker.firstMatch(text);
  return m == null ? '$text$add' : text.substring(0, m.start) + add + text.substring(m.start);
}

/// 实际发出的正向提示词，照官网的顺序：Furry 前缀 → V5 自动文字块 → 质量词和透明背景。
/// [enhance] 是非 Max 的增强。
String buildPrompt(GenerationParams p, {bool enhance = false}) {
  var text = p.prompt;
  if (p.effectiveMode == PromptMode.furry &&
      !text.startsWith('fur dataset') &&
      !text.startsWith('background dataset')) {
    text = 'fur dataset, $text';
  }
  if (p.model.isV5) text = addAutoText(text, p.characters, useCoords: p.customPositions);
  text = applyQualitySuffix(p.model, text, qualitySuffix(p));
  if (enhance && p.model.addsEnhanceTags) text = addEnhanceTags(text);
  return text;
}

/// 照官网把负面预设加进负面提示词：预设放在最前面（V4 以后只加在第一段）；
/// V3 选「关闭」时只在负面提示词为空时发 lowres。Full 系列和 V3 在正向提示词里
/// 没写 nsfw 时，前面再加「nsfw, 」。
String applyUcPreset(ImageModel model, UcPreset preset, String prompt, String negative) {
  final prefix = ucPresetText(model, preset);
  final nsfw =
      model.addsNsfwToUc &&
      preset != UcPreset.none &&
      prefix.isNotEmpty &&
      !prompt.toLowerCase().contains('nsfw');
  if (model.hasCharacters) {
    final parts = negative.split('|');
    if (prefix.isNotEmpty) parts[0] = parts[0].isEmpty ? prefix : '$prefix, ${parts[0]}';
    final out = parts.join('|');
    return nsfw ? 'nsfw, $out' : out;
  }
  var out = prefix;
  if (negative.isNotEmpty) {
    final head = preset == UcPreset.none ? '' : prefix;
    out = head.isEmpty ? negative : '$head, $negative';
  }
  if (nsfw) out = out.isEmpty ? 'nsfw' : 'nsfw, $out';
  return out;
}

/// 实际发出的负面提示词。[prompt] 是实际发出的正向提示词（看里面有没有 nsfw）。
/// Medium 固定用重度预设，不能自定义。
String buildNegativePrompt(GenerationParams p, [String? prompt]) => applyUcPreset(
  p.model,
  p.effectiveUcPreset,
  prompt ?? buildPrompt(p),
  p.isMedium ? '' : p.negativePrompt,
);

/// 局部重绘用的模型名。
String inpaintingModelFor(GenerationParams p) =>
    p.isMedium ? '$mediumModelId-inpainting' : p.model.inpaintingId;

/// 一张 Vibe 参考：要发的数据和两个强度。
class VibeInput {
  const VibeInput({
    required this.encoding,
    required this.strength,
    required this.informationExtracted,
  });

  /// V4 / V4.5 是 /ai/encode-vibe 返回的数据；V3 是缩到 448×448 的原图 PNG。都是 base64。
  final String encoding;
  final double strength;
  final double informationExtracted;
}

/// 一张精准参考：已经缩放好的 PNG（base64）和设置。
class PreciseInput {
  const PreciseInput({
    required this.image,
    required this.caption,
    required this.strength,
    required this.secondaryStrength,
  });

  final String image;
  final String caption;
  final double strength;

  /// 官网接口里存的是「1 - 保真度」（V4.5）；V5 固定 0。
  final double secondaryStrength;
}

final _randomizer = RegExp(r'\|\|(.*?)\|\|', dotAll: true);

/// 提示词里有没有 `||a|b||` 这样的随机段。
bool hasRandomizer(String text) => _randomizer.hasMatch(text);

/// 官网的提示词随机：`||红发|蓝发||` 每次生成随机挑一个，多出来的逗号顺手清掉。
String resolveRandomizer(String text, [Random? random]) {
  if (!hasRandomizer(text)) return text;
  final r = random ?? Random();
  final picked = text.replaceAllMapped(_randomizer, (m) {
    final options = m[1]!.split('|');
    return options[r.nextInt(options.length)];
  });
  return picked.replaceAll(RegExp(r',(\s*,)+'), ',');
}

/// 这次请求的生成方式。
GenerateAction actionFor({required bool hasImage, required bool hasMask}) => !hasImage
    ? GenerateAction.generate
    : hasMask
    ? GenerateAction.infill
    : GenerateAction.img2img;

/// 生成 `/ai/generate-image` 的请求体。
///
/// 给了 [image] 就是图生图，再给 [mask] 就是局部重绘。两张图都必须已经是
/// [GenerationParams.width] × [GenerationParams.height] 的 PNG；蒙版白色是要重画的部分。
Map<String, Object?> buildGenerateRequest(
  GenerationParams p, {
  required int seed,
  Uint8List? image,
  Uint8List? mask,
  List<VibeInput> vibes = const [],
  List<PreciseInput> precise = const [],
  bool upscaledEnhance = false,
  bool enhance = false,
  bool stream = false,
  bool straightAlpha = true,
}) {
  assert(mask == null || image != null, tr.maskNeedsImage);
  // 官网的 V5 Curated 局部重绘借用 V4.5 Curated 的重绘模型，参数也按 V4.5 发。
  if (mask != null && p.model == ImageModel.v5Curated) p = p.copy()..model = ImageModel.v45Curated;
  final model = p.model;
  final action = actionFor(hasImage: image != null, hasMask: mask != null);
  final input = buildPrompt(p, enhance: enhance && !upscaledEnhance);
  final negative = buildNegativePrompt(p, input);
  var sampler = p.effectiveSampler;
  // 官网：V3 重绘不能用 DDIM，换成 Euler Ancestral。
  if (action == GenerateAction.infill && sampler == Sampler.ddim) sampler = Sampler.eulerAncestral;
  final schedule = sampler == Sampler.ddim ? null : p.effectiveNoiseSchedule;

  final common = <String, Object?>{
    'width': p.width,
    'height': p.height,
    'scale': p.scale,
    'steps': p.effectiveSteps,
    'seed': seed,
    'n_samples': p.nSamples,
    'sampler': sampler.id,
    'noise_schedule': ?schedule?.id,
    'cfg_rescale': p.effectiveCfgRescale,
    'dynamic_thresholding': p.effectiveDecrisper,
    'legacy': false,
    'legacy_v3_extend': false,
    'negative_prompt': negative,
    if (model.hasSmea) ...{'sm': p.effectiveSmea, 'sm_dyn': p.effectiveSmeaDyn},
    if (!model.isV3) ..._v4Prompts(p, input, negative),
    if (sampler == Sampler.eulerAncestral && schedule != NoiseSchedule.native) ...{
      'deliberate_euler_ancestral_bug': false,
      'prefer_brownian': true,
    },
  };

  final quality = p.effectiveQuality;
  final uc = p.effectiveUcPreset;
  // 和官网一样，所有模型都按 params_version 4 发预设 id 和编号。
  final parameters = <String, Object?>{
    'params_version': 4,
    'qualityPresetId': quality.name,
    'ucPresetId': uc.id,
    'tag_hint_qt': quality.tagHint,
    'tag_hint_uc_preset': uc.tagHint,
    ...common,
    if (p.effectiveVarietyPlus)
      'skip_cfg_above_sigma': model.varietyPlusSigma * sqrt(p.width * p.height / (832 * 1216)),
    'add_original_image': true,
    if (model.isV5) ...{
      'straight_alpha': straightAlpha,
      if (p.effectiveTransparentBackground) 'tag_hint_transparent_background': true,
      'image_format': 'png',
    },
  };

  if (action != GenerateAction.generate) {
    // 和官网一样：额外噪声种子是种子减一；重绘时不让服务器把原图叠回去，由本地按柔化蒙版贴回。
    parameters.addAll({
      'image': base64Encode(image!),
      'strength': p.strength,
      'noise': p.noise,
      'extra_noise_seed': (seed - 1) & 0xFFFFFFFF,
      'add_original_image': action != GenerateAction.infill,
      'color_correct': false,
    });
  }
  if (action == GenerateAction.infill) {
    parameters['mask'] = base64Encode(mask!);
    if (model.hasInpaintStrength) {
      parameters['inpaintImg2ImgStrength'] = p.inpaintStrength;
      if (p.inpaintStrength != 1) {
        parameters['img2img'] = {'strength': p.inpaintStrength, 'color_correct': true};
      }
    }
  }

  // 精准参考和 Vibe 只能二选一；V5 没有 Vibe，V4 和 V3 没有精准参考。
  // 局部重绘：V4.5 照带精准参考；V3 的 Vibe 是原图，照发；编码过的 Vibe 不发。
  final infill = action == GenerateAction.infill;
  if (precise.isNotEmpty && model.hasPreciseReference && (!infill || model.hasPreciseInInpaint)) {
    parameters.addAll({
      'director_reference_images': [for (final r in precise) r.image],
      'director_reference_descriptions': [
        for (final r in precise)
          {
            'caption': {'base_caption': r.caption, 'char_captions': <Object>[]},
            'legacy_uc': false,
          },
      ],
      'director_reference_strength_values': [for (final r in precise) r.strength],
      'director_reference_secondary_strength_values': [
        for (final r in precise) r.secondaryStrength,
      ],
      'director_reference_information_extracted': [for (final _ in precise) 1],
    });
  } else if (vibes.isNotEmpty && model.hasVibes && (!infill || !model.encodesVibes)) {
    parameters.addAll({
      'reference_image_multiple': [for (final v in vibes) v.encoding],
      'reference_strength_multiple': [for (final v in vibes) v.strength],
      'reference_information_extracted_multiple': [for (final v in vibes) v.informationExtracted],
      if (model.encodesVibes) 'normalize_reference_strength_multiple': p.normalizeReferenceStrength,
    });
  }
  if (upscaledEnhance && action == GenerateAction.img2img && model.isV5) {
    parameters['upscaled_enhance'] = true;
  }
  if (stream && model.hasStreaming) parameters['stream'] = 'msgpack';

  final name = action == GenerateAction.infill ? inpaintingModelFor(p) : p.wireModel;
  return {'input': input, 'model': name, 'action': action.name, 'parameters': parameters};
}

/// V4 以后的提示词结构：角色提示词和位置。
Map<String, Object?> _v4Prompts(GenerationParams p, String input, String negative) {
  final characters = p.activeCharacters;
  final useCoords = p.customPositions && characters.isNotEmpty;
  final legacyUc = p.effectiveLegacyUc;
  String charUc(CharacterPrompt c) => p.isMedium ? '' : c.uc;
  Map<String, double> center(CharacterPrompt c) => {'x': c.x, 'y': c.y};
  return {
    'legacy_uc': legacyUc,
    'use_coords': useCoords,
    'characterPrompts': [
      for (final c in characters)
        {'prompt': c.prompt, 'uc': charUc(c), 'center': center(c), 'enabled': true},
    ],
    'v4_prompt': {
      'caption': {
        'base_caption': input,
        'char_captions': [
          for (final c in characters)
            {
              'char_caption': c.prompt,
              'centers': [center(c)],
            },
        ],
      },
      'use_coords': useCoords,
      'use_order': true,
    },
    'v4_negative_prompt': {
      'caption': {
        'base_caption': negative,
        'char_captions': [
          for (final c in characters)
            {
              'char_caption': charUc(c),
              'centers': [center(c)],
            },
        ],
      },
      'legacy_uc': legacyUc,
    },
  };
}

final _macro = RegExp(r'!macro:([^!]+)!');

/// 展开结果，和两种问题：引用了不存在的片段、片段互相引用（这两种引用都会被去掉）。
typedef MacroExpansion = ({String text, Set<String> missing, Set<String> circular});

/// 照官网展开提示词片段 `!macro:名字!`：片段里还能再引用片段；不存在的、互相引用的去掉。
MacroExpansion expandMacrosDetailed(String text, Map<String, String> chunks) {
  final missing = <String>{}, circular = <String>{};
  String expand(String s, Set<String> visiting) => s.replaceAllMapped(_macro, (m) {
    final name = m[1]!.trim();
    if (visiting.contains(name)) {
      circular.add(name);
      return '';
    }
    final expansion = chunks[name];
    if (expansion == null) {
      missing.add(name);
      return '';
    }
    return expand(expansion, {...visiting, name});
  });
  if (!text.contains('!macro:')) return (text: text, missing: missing, circular: circular);
  return (text: expand(text, {}), missing: missing, circular: circular);
}

String expandMacros(String text, Map<String, String> chunks) =>
    expandMacrosDetailed(text, chunks).text;

/// 官网导入参数时的做法：提示词里和某个片段展开后一模一样的文字换回 `!macro:名字!`，
/// 展开后最长的片段先换。
String collapseToChunks(String text, Map<String, String> chunks) {
  if (chunks.isEmpty) return text;
  final resolved = _stableSorted([
    for (final e in chunks.entries) (label: e.key, text: expandMacros(e.value, chunks)),
  ], (a, b) => b.text.length - a.text.length);
  var out = text;
  for (final r in resolved) {
    if (r.text.isEmpty) continue;
    out = out.split(r.text).join('!macro:${r.label}!');
  }
  return out;
}

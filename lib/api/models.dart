import 'dart:math';

import '../core/tokenizers.dart';
import '../l10n/language.dart';

// 和官网一致的选项：模型、档位、质量词、负面预设、采样器、尺寸。
// 预设文字来自官网前端代码（2026-12-08 核对）。

/// 模型的代，决定请求格式和能用的功能。
enum ModelFamily { v3, v4, v45, v5 }

/// 顺序和官网下拉菜单一致；官网打开时默认选 V5 Curated。
enum ImageModel {
  v5Curated('nai-diffusion-5-curated', 'V5 Curated', ModelFamily.v5),
  v5Full('nai-diffusion-5-full', 'V5 Full', ModelFamily.v5),
  v45Curated('nai-diffusion-4-5-curated', 'V4.5 Curated', ModelFamily.v45),
  v45Full('nai-diffusion-4-5-full', 'V4.5 Full', ModelFamily.v45),
  v4Curated('nai-diffusion-4-curated-preview', 'V4 Curated', ModelFamily.v4),
  v4Full('nai-diffusion-4-full', 'V4 Full', ModelFamily.v4),
  animeV3('nai-diffusion-3', 'Anime V3', ModelFamily.v3),
  furryV3('nai-diffusion-furry-3', 'Furry V3', ModelFamily.v3);

  const ImageModel(this.id, this.label, this.family);

  final String id;
  final String label;
  final ModelFamily family;

  bool get isV5 => family == ModelFamily.v5;
  bool get isV3 => family == ModelFamily.v3;

  /// 下拉菜单里的全名。
  String get fullName => 'NAI Diffusion $label';

  /// 局部重绘用的模型名。V5 Curated 没有自己的重绘模型，官网借用 V4.5 Curated 的。
  String get inpaintingId => switch (this) {
    v5Curated => 'nai-diffusion-4-5-curated-inpainting',
    v4Curated => 'nai-diffusion-4-curated-inpainting',
    _ => '$id-inpainting',
  };

  /// 官网点「恢复默认」或换模型时用的引导值。
  double get defaultScale => switch (this) {
    v5Curated || v5Full => 7.0,
    v4Curated || v4Full => 5.5,
    furryV3 => 6.2,
    _ => 5.0,
  };

  /// 角色提示词的上限。V3 没有角色提示词。
  int get maxCharacters => switch (family) {
    ModelFamily.v5 => 32,
    ModelFamily.v3 => 0,
    _ => 6,
  };

  bool get hasCharacters => maxCharacters > 0;

  /// 官网：负面预设生效、正向提示词里没写 nsfw 时，负面提示词前面加「nsfw, 」。
  /// 几个 Curated 模型不加。
  bool get addsNsfwToUc => !(this == v4Curated || this == v45Curated || this == v5Curated);

  /// 官网增强（非 Max）时在提示词里加「-2::upscaled, blurry::」的模型。
  bool get addsEnhanceTags => family == ModelFamily.v45 || isV5;

  /// 数词元用的分词器：V5 是 Qwen 3.5，V4 / V4.5 是 T5，V3 是 CLIP。
  TokenizerKind get tokenizer => switch (family) {
    ModelFamily.v5 => TokenizerKind.qwen,
    ModelFamily.v3 => TokenizerKind.clip,
    _ => TokenizerKind.t5,
  };

  /// 官网的词元上限，超出的部分会被截掉。
  int get tokenLimit => switch (this) {
    v5Curated => 703,
    v5Full => 1471,
    animeV3 || furryV3 => 225,
    _ => 512,
  };

  /// V4 以后才有 Anime / Furry 模式；V3 的 Furry 是单独的模型。
  bool get hasModeToggle => !isV3;

  /// 只有 V5 Full 有档位（节省 / 标准，接口里是 Medium / High）。
  bool get hasEffort => this == v5Full;

  /// V5 的质量词分标准和轻量；其他模型只有开关。
  bool get hasLightQuality => isV5;

  bool get hasTransparentBackground => isV5;

  /// V5 不支持 Variety+。
  bool get hasVarietyPlus => !isV5;

  /// Variety+ 在 832×1216 下的 sigma（官网：V4.5 是 58，V4 和 V3 是 19）。
  double get varietyPlusSigma => family == ModelFamily.v45 ? 58 : 19;

  /// V4 和 V4.5 的角色位置只能放在 5×5 格子上。
  bool get snapsPositionsToGrid => !isV5;

  /// V5 没有 Vibe。
  bool get hasVibes => !isV5;

  /// V4 和 V4.5 的 Vibe 要先编码；V3 直接发缩小的原图。
  bool get encodesVibes => family == ModelFamily.v4 || family == ModelFamily.v45;

  /// 精准参考只有 V4.5 和 V5 有。
  bool get hasPreciseReference => family == ModelFamily.v45 || isV5;

  /// 局部重绘时能不能带精准参考：官网 V4.5 可以；V5 Curated 重绘借用 V4.5 Curated，也可以；
  /// V5 Full 不行。
  bool get hasPreciseInInpaint => family == ModelFamily.v45 || this == v5Curated;

  /// 官网的推荐引导范围，超出时提醒。V4.5 和 V5 没有限制。
  (double, double)? get recommendedScale => switch (family) {
    ModelFamily.v3 => (2, 8),
    ModelFamily.v4 => (2, 6),
    _ => null,
  };

  /// 加 Vibe 或精准参考时当前模型不支持，官网会自动换成的模型。
  ImageModel get referenceFallback => this == v5Full ? v45Full : v45Curated;

  /// V3 才有的 SMEA、DYN 和 Decrisp。
  bool get hasSmea => isV3;
  bool get hasDecrisper => isV3;

  /// V4 才有的「旧版提示词调节模式」。
  bool get hasLegacyUc => family == ModelFamily.v4;

  /// V3 不认 `1.5::文字::` 这种数字权重。
  bool get hasNumericEmphasis => !isV3;

  /// V3 没有实时预览。
  bool get hasStreaming => !isV3;

  /// V3 的局部重绘没有「重绘强度」。
  bool get hasInpaintStrength => !isV3;

  static ImageModel? byId(Object? id) {
    for (final m in values) {
      if (m.id == id) return m;
    }
    return null;
  }
}

/// 官网：DDIM 配这几个步数已知会出错，生成前拦下。
const ddimBadSteps = {3, 9, 27, 36, 37};

/// V3 开着「自动」时，宽 × 高到这个数就用 SMEA（官网的门槛）。
const autoSmeaPixels = 2166785;

/// V5 Full 的 Medium 档实际用的模型名。
const mediumModelId = 'nai-diffusion-5-full-medium';

/// Medium 档固定的步数。
const mediumSteps = 14;

enum Effort {
  // 官网日文版也是按作用意译：Medium =「節約」，High =「通常」。
  high,
  medium;

  String get label => switch (this) {
    Effort.high => tr.economyStandard,
    Effort.medium => tr.economy,
  };
}

enum PromptMode {
  anime,
  furry;

  String get label => switch (this) {
    PromptMode.anime => tr.anime,
    PromptMode.furry => 'Furry',
  };
}

/// 质量词预设。name 就是官网请求里的 qualityPresetId。
enum QualityPreset {
  standard(1),
  light(3),
  none(0);

  const QualityPreset(this.tagHint);

  String get label => switch (this) {
    QualityPreset.standard => tr.standard,
    QualityPreset.light => tr.lightQuality,
    QualityPreset.none => tr.offOption,
  };

  /// 请求里的 tag_hint_qt（官网的预设编号表）。
  final int tagHint;
}

/// 质量词，开启时接在提示词末尾。
String qualityTagsFor(ImageModel model, QualityPreset preset) {
  if (preset == QualityPreset.none) return '';
  return switch (model) {
    ImageModel.v5Full || ImageModel.v5Curated =>
      preset == QualityPreset.light
          ? 'very aesthetic, amazing quality, no text'
          : 'very aesthetic, masterpiece, no text',
    ImageModel.v45Full => 'very aesthetic, masterpiece, no text',
    ImageModel.v45Curated => 'very aesthetic, masterpiece, no text, -0.8::feet::, rating:general',
    ImageModel.v4Full => 'no text, best quality, very aesthetic, absurdres',
    ImageModel.v4Curated => 'rating:general, best quality, very aesthetic, absurdres',
    ImageModel.animeV3 => 'best quality, amazing quality, very aesthetic, absurdres',
    ImageModel.furryV3 => '{best quality}, {amazing quality}',
  };
}

enum UcPreset {
  heavy('heavy', 2),
  light('light', 3),
  furryFocus('furryFocus', 5),
  humanFocus('humanFocus', 4),
  none('none', 0);

  const UcPreset(this.id, this.tagHint);

  String get label => switch (this) {
    UcPreset.heavy => tr.heavy,
    UcPreset.light => tr.light,
    UcPreset.furryFocus => tr.furryFocus,
    UcPreset.humanFocus => tr.humanFocus,
    UcPreset.none => tr.offOption,
  };

  /// 官网请求里的 ucPresetId，也用来保存设置。
  final String id;

  /// 请求里的 tag_hint_uc_preset（官网的预设编号表）。
  final int tagHint;

  /// 也认以前保存的 furry / human。
  static UcPreset? byId(Object? id) {
    if (id == 'furry') return furryFocus;
    if (id == 'human') return humanFocus;
    for (final p in values) {
      if (p.id == id) return p;
    }
    return null;
  }
}

/// 各模型能选的负面预设，和官网菜单一致。
List<UcPreset> ucPresetsFor(ImageModel model) => switch (model) {
  ImageModel.v45Curated ||
  ImageModel.animeV3 => const [UcPreset.heavy, UcPreset.light, UcPreset.humanFocus, UcPreset.none],
  ImageModel.v4Full ||
  ImageModel.v4Curated ||
  ImageModel.furryV3 => const [UcPreset.heavy, UcPreset.light, UcPreset.none],
  _ => UcPreset.values,
};

const _heavy =
    'lowres, artistic error, film grain, scan artifacts, worst quality, bad quality, '
    'jpeg artifacts, very displeasing, chromatic aberration, dithering, halftone, screentone, '
    'multiple views, logo, too many watermarks, negative space, blank page';
const _human = '$_heavy, @_@, mismatched pupils, glowing eyes, bad anatomy';
const _furry =
    '{worst quality}, distracting watermark, unfinished, bad quality, {widescreen}, upscale, '
    '{sequence}, {{grandfathered content}}, blurred foreground, chromatic aberration, sketch, '
    'everyone, [sketch background], simple, [flat colors], ych (character), outline, '
    'multiple scenes, [[horror (theme)]], comic';
const _lightV5 =
    'lowres, bad hands, bad anatomy, artistic error, sepia, white haze, worst quality, '
    'very displeasing, jpeg artifacts, 0::ai-generated::';
const _lightV45Full =
    'lowres, artistic error, scan artifacts, worst quality, bad quality, jpeg artifacts, '
    'multiple views, very displeasing, too many watermarks, negative space, blank page';
const _heavyV45Curated =
    'blurry, lowres, upscaled, artistic error, film grain, scan artifacts, worst quality, '
    'bad quality, jpeg artifacts, very displeasing, chromatic aberration, halftone, '
    'multiple views, logo, too many watermarks, negative space, blank page';
const _lightV45Curated =
    'blurry, lowres, upscaled, artistic error, scan artifacts, jpeg artifacts, logo, '
    'too many watermarks, negative space, blank page';
const _humanV45Curated =
    'blurry, lowres, upscaled, artistic error, film grain, scan artifacts, bad anatomy, '
    'bad hands, worst quality, bad quality, jpeg artifacts, very displeasing, '
    'chromatic aberration, halftone, multiple views, logo, too many watermarks, @_@, '
    'mismatched pupils, glowing eyes, negative space, blank page';

const _heavyV4Full =
    'blurry, lowres, error, film grain, scan artifacts, worst quality, bad quality, '
    'jpeg artifacts, very displeasing, chromatic aberration, multiple views, logo, '
    'too many watermarks, white blank page, blank page';
const _lightV4Full =
    'blurry, lowres, error, worst quality, bad quality, jpeg artifacts, very displeasing, '
    'white blank page, blank page';
const _heavyV4Curated =
    'blurry, lowres, error, film grain, scan artifacts, worst quality, bad quality, '
    'jpeg artifacts, very displeasing, chromatic aberration, logo, dated, signature, '
    'multiple views, gigantic breasts, white blank page, blank page';
const _lightV4Curated =
    'blurry, lowres, error, worst quality, bad quality, jpeg artifacts, very displeasing, '
    'logo, dated, signature, white blank page, blank page';
const _heavyV3 =
    'lowres, {bad}, error, fewer, extra, missing, worst quality, jpeg artifacts, bad quality, '
    'watermark, unfinished, displeasing, chromatic aberration, signature, extra digits, '
    'artistic error, username, scan, [abstract]';
const _lightV3 = 'lowres, jpeg artifacts, worst quality, watermark, blurry, very displeasing';
const _humanV3 =
    '$_heavyV3, bad anatomy, bad hands, @_@, mismatched pupils, heart-shaped pupils, glowing eyes';
const _heavyFurryV3 =
    '{{worst quality}}, [displeasing], {unusual pupils}, guide lines, {{unfinished}}, {bad}, url, '
    'artist name, {{tall image}}, mosaic, {sketch page}, comic panel, impact (font), [dated], '
    '{logo}, ych, {what}, {where is your god now}, {distorted text}, repeated text, '
    '{floating head}, {1994}, {widescreen}, absolutely everyone, sequence, '
    '{compression artifacts}, hard translated, {cropped}, {commissioner name}, unknown text, '
    'high contrast';
const _lightFurryV3 =
    '{worst quality}, guide lines, unfinished, bad, url, tall image, widescreen, '
    'compression artifacts, unknown text';

/// 负面预设加进负面提示词的文字。V3 选「关闭」时官网也会加上 lowres。
String ucPresetText(ImageModel model, UcPreset preset) {
  if (preset == UcPreset.none) return model.isV3 ? 'lowres' : '';
  switch (model) {
    case ImageModel.v4Full:
      return preset == UcPreset.light ? _lightV4Full : _heavyV4Full;
    case ImageModel.v4Curated:
      return preset == UcPreset.light ? _lightV4Curated : _heavyV4Curated;
    case ImageModel.animeV3:
      return switch (preset) {
        UcPreset.light => _lightV3,
        UcPreset.humanFocus => _humanV3,
        _ => _heavyV3,
      };
    case ImageModel.furryV3:
      return preset == UcPreset.light ? _lightFurryV3 : _heavyFurryV3;
    default:
  }
  if (model == ImageModel.v45Curated) {
    return switch (preset) {
      UcPreset.light => _lightV45Curated,
      UcPreset.humanFocus => _humanV45Curated,
      _ => _heavyV45Curated,
    };
  }
  return switch (preset) {
    UcPreset.light => model.isV5 ? _lightV5 : _lightV45Full,
    UcPreset.furryFocus => _furry,
    UcPreset.humanFocus => _human,
    _ => _heavy,
  };
}

enum Sampler {
  eulerAncestral('k_euler_ancestral', 'Euler Ancestral'),
  dpmpp2sAncestral('k_dpmpp_2s_ancestral', 'DPM++ 2S Ancestral'),
  dpmpp2mSde('k_dpmpp_2m_sde', 'DPM++ 2M SDE'),
  euler('k_euler', 'Euler'),
  dpmpp2m('k_dpmpp_2m', 'DPM++ 2M'),
  dpmppSde('k_dpmpp_sde', 'DPM++ SDE'),

  /// 只有 V3 能用；不能开 SMEA，也没有噪声调度。
  ddim('ddim_v3', 'DDIM');

  const Sampler(this.id, this.label);

  final String id;
  final String label;

  /// 官网换到这个采样器（之前没用过）时用的噪声调度。
  NoiseSchedule get defaultNoise => switch (this) {
    dpmpp2m => NoiseSchedule.exponential,
    ddim => NoiseSchedule.native,
    _ => NoiseSchedule.karras,
  };

  static Sampler? byId(Object? id) {
    for (final s in values) {
      if (s.id == id) return s;
    }
    return null;
  }
}

/// 当前模型能选的采样器。
List<Sampler> samplersFor(ImageModel model) =>
    model.isV3 ? Sampler.values : Sampler.values.where((s) => s != Sampler.ddim).toList();

enum NoiseSchedule {
  /// 只有 V3 能用。
  native('native', 'Native'),
  karras('karras', 'Karras'),
  exponential('exponential', 'Exponential'),
  polyexponential('polyexponential', 'Polyexponential');

  const NoiseSchedule(this.id, this.label);

  final String id;
  final String label;

  static NoiseSchedule? byId(Object? id) {
    for (final n in values) {
      if (n.id == id) return n;
    }
    return null;
  }
}

/// 当前模型能选的噪声调度。V5 固定用 Karras，界面不显示。
List<NoiseSchedule> noiseSchedulesFor(ImageModel model) => model.isV3
    ? NoiseSchedule.values
    : NoiseSchedule.values.where((n) => n != NoiseSchedule.native).toList();

enum SizeGroup {
  normal,
  large,
  wallpaper,
  small,
  custom;

  String get label => switch (this) {
    normal => tr.normalSize,
    large => tr.largeSize,
    wallpaper => tr.wallpaper,
    small => tr.smallSize,
    custom => tr.custom,
  };
}

enum ImageShape {
  portrait,
  landscape,
  square;

  String get label => switch (this) {
    portrait => tr.portrait,
    landscape => tr.landscape,
    square => tr.square,
  };
}

class SizePreset {
  const SizePreset(this.group, this.shape, this.width, this.height);

  final SizeGroup group;
  final ImageShape shape;
  final int width;
  final int height;

  String get label => '${group.label} · ${shape.label}';
}

/// 官网的尺寸预设。常规及以下的尺寸 Opus 可以免费生成。
const sizePresets = [
  SizePreset(SizeGroup.normal, ImageShape.portrait, 832, 1216),
  SizePreset(SizeGroup.normal, ImageShape.landscape, 1216, 832),
  SizePreset(SizeGroup.normal, ImageShape.square, 1024, 1024),
  SizePreset(SizeGroup.large, ImageShape.portrait, 1024, 1536),
  SizePreset(SizeGroup.large, ImageShape.landscape, 1536, 1024),
  SizePreset(SizeGroup.large, ImageShape.square, 1472, 1472),
  SizePreset(SizeGroup.wallpaper, ImageShape.portrait, 1088, 1920),
  SizePreset(SizeGroup.wallpaper, ImageShape.landscape, 1920, 1088),
  SizePreset(SizeGroup.small, ImageShape.portrait, 512, 768),
  SizePreset(SizeGroup.small, ImageShape.landscape, 768, 512),
  SizePreset(SizeGroup.small, ImageShape.square, 640, 640),
];

SizePreset? sizePresetFor(int width, int height) {
  for (final p in sizePresets) {
    if (p.width == width && p.height == height) return p;
  }
  return null;
}

/// 单张图最多的像素数。
const maxPixels = 3145728;

/// 官网按面积限制一次最多几张：360,448 像素以内（如 512×512、512×704）8 张，
/// 409,600 以内（如 640×640）6 张，其余 4 张。
int maxImagesFor(int width, int height) {
  final area = width * height;
  return area <= 360448
      ? 8
      : area <= 409600
      ? 6
      : 4;
}

/// 宽高必须是 64 的倍数。
int snapDimension(int value) => ((value / 64).round() * 64).clamp(64, 4096);

/// 离 [value] 最近的 [step] 的倍数（一样近时取大的），不到一个 [step] 时取 [step]。官网的取整。
int nearestMultiple(double value, int step) {
  final low = (value / step).floor() * step, high = (value / step).ceil() * step;
  final n = value - low < high - value ? low : high;
  return n <= 0 ? step : n;
}

/// 官网设基础图时的画布尺寸。当前画布 [canvasWidth] × [canvasHeight] 和图一样比例、又装得下时不变；
/// 否则图的宽高都是 64 的倍数、又不超过上限时就用图的尺寸；再不然在「长边 1216」和
/// 「短边 896」两种里挑比例更接近的。（照抄官网，横图时先转成竖的比再转回来。）
(int, int) baseImageCanvasSize(int width, int height, int canvasWidth, int canvasHeight) {
  final ratio = width / height;
  var w = width, h = height;
  final landscape = ratio > 1;
  if (landscape) (w, h) = (h, w);
  final e = w / h;
  if (canvasWidth / canvasHeight == ratio && w <= canvasWidth && h <= canvasHeight) {
    return (canvasWidth, canvasHeight);
  }
  if (!(w % 64 == 0 && h % 64 == 0 && w * h <= maxPixels)) {
    const long = 1216, short = 896;
    final a = nearestMultiple(long * e, 64);
    final b = nearestMultiple(short / e, 64);
    if ((a / long - e).abs() < (short / b - e).abs() && a * long <= maxPixels) {
      (w, h) = (a, long);
    } else if (short * b <= maxPixels) {
      (w, h) = (short, b);
    } else {
      (w, h) = (512, 512);
    }
  }
  return landscape ? (h, w) : (w, h);
}

/// 图片对应的生成尺寸：保持比例，对齐到 64 的倍数，不超过像素上限（增强放大用）。
(int, int) generationSizeFor(int width, int height) {
  final area = width * height;
  final scale = area > maxPixels ? sqrt(maxPixels / area) : 1.0;
  var w = snapDimension((width * scale).round());
  var h = snapDimension((height * scale).round());
  while (w * h > maxPixels) {
    if (w >= h) {
      w -= 64;
    } else {
      h -= 64;
    }
  }
  return (w, h);
}

/// 精准参考的类型。服装参考只有 V5 有。
enum ReferenceType {
  character('character'),
  style('style'),
  characterAndStyle('character&style'),
  costume('costume');

  const ReferenceType(this.id);

  String get label => switch (this) {
    ReferenceType.character => tr.character,
    ReferenceType.style => tr.style,
    ReferenceType.characterAndStyle => tr.characterAndStyle,
    ReferenceType.costume => tr.clothing,
  };
  final String id;

  bool availableFor(ImageModel model) => this != costume || model.isV5;

  /// 官网：「角色和风格」默认保留原服装，「角色」默认不保留。
  bool get defaultSameOutfit => this == characterAndStyle;

  /// V5 的「保留原服装」开关只对这两种有效。
  bool get hasOutfitOption => this == character || this == characterAndStyle;

  /// 官网保存参考类型用的名字（连同服装开关），打包导出精准参考时写进 metadata.json。
  String wireName({required bool sameOutfit}) =>
      preciseCaption(this, v5: true, sameOutfit: sameOutfit);

  /// [wireName] 反过来：类型和「保留原服装」。认不出时是「角色和风格」。
  static (ReferenceType, bool) fromWire(Object? name) => switch (name) {
    'character' => (character, false),
    'character_mainoutfit' => (character, true),
    'style' => (style, false),
    'character&style_anyoutfit' => (characterAndStyle, false),
    'costume' => (costume, false),
    _ => (characterAndStyle, true),
  };
}

/// 精准参考在请求里的说明文字。
String preciseCaption(ReferenceType type, {required bool v5, required bool sameOutfit}) {
  if (v5 && type == ReferenceType.character && sameOutfit) return 'character_mainoutfit';
  if (v5 && type == ReferenceType.characterAndStyle && !sameOutfit) {
    return 'character&style_anyoutfit';
  }
  return type.id;
}

/// 精准参考强度的上限：V5 到 5，V4.5 到 1。V4 和 V3 没有精准参考。
double maxPreciseStrength(ImageModel model) => model.isV5 ? 5 : 1;

/// Vibe 最多 16 张，超过 4 张后每张每图加收 2 点。
const maxVibes = 16;

/// 导演工具，顺序照官网导演工具页的工具栏。
enum DirectorTool {
  removeBackground('bg-removal'),
  lineArt('lineart'),
  sketch('sketch'),
  colorize('colorize'),
  emotion('emotion'),
  declutter('declutter'),

  /// 官网的 Pixel Snap：在本机算，不花点数。
  pixelSnap('pixel-snap');

  const DirectorTool(this.id);

  String get label => switch (this) {
    DirectorTool.removeBackground => tr.removeBackground,
    DirectorTool.lineArt => tr.lineArt,
    DirectorTool.sketch => tr.sketch,
    DirectorTool.colorize => tr.colorize,
    DirectorTool.emotion => tr.emotion,
    DirectorTool.declutter => tr.declutter,
    DirectorTool.pixelSnap => tr.pixelSnap,
  };
  final String id;
  String get description => switch (this) {
    DirectorTool.removeBackground => tr.removeBackgroundHint,
    DirectorTool.lineArt => tr.lineArtHint,
    DirectorTool.sketch => tr.sketchHint,
    DirectorTool.colorize => tr.colorizeHint,
    DirectorTool.emotion => tr.emotionHint,
    DirectorTool.declutter => tr.declutterHint,
    DirectorTool.pixelSnap => tr.pixelSnapHint,
  };

  /// 要不要连服务器（像素修整在本机算）。
  bool get remote => this != pixelSnap;

  /// 移除背景一次返回三张：蒙版、生成、混合（官网结果上方的三个标签）。
  List<String>? get variantIds =>
      this == removeBackground ? const ['mask', 'generated', 'blend'] : null;
}

/// 是不是导演工具的结果。它是重新画的，没有自己的种子，文件名里也不写。
bool isDirectorResult(String? tool) {
  final id = imageToolId(tool);
  return DirectorTool.values.any((t) => t.id == id);
}

/// 历史和图库旧索引用简体中文记工具名。读取时兼容旧值，新记录只保存稳定的 ID。
String? imageToolId(String? value) => switch (value) {
  '增强' => 'enhanced',
  '变体' => 'variations',
  '放大' => 'upscale',
  '聚焦重绘' => 'focused-inpaint',
  '移除背景' => DirectorTool.removeBackground.id,
  '线稿' => DirectorTool.lineArt.id,
  '草图' => DirectorTool.sketch.id,
  '上色' => DirectorTool.colorize.id,
  '表情' => DirectorTool.emotion.id,
  '去杂物' => DirectorTool.declutter.id,
  '像素修整' => DirectorTool.pixelSnap.id,
  _ => value,
};

String? imageToolLabel(String? id) => switch (id) {
  null => null,
  'enhanced' => tr.enhance,
  'variations' => tr.variations,
  'upscale' => tr.upscale,
  'focused-inpaint' => tr.focusedInpaint,
  _ => DirectorTool.values.where((t) => t.id == id).firstOrNull?.label ?? id,
};

/// 官网导演工具请求的尺寸：先缩到不超过 3145728 - 2000 像素，再不到 1011712 像素就放大到约 1MP。
(int, int) augmentRequestSize(int width, int height) {
  var w = width, h = height;
  const cap = 3145728 - 2000;
  if (w * h > cap) {
    final s = sqrt(cap / (w * h));
    (w, h) = ((w * s).floor(), (h * s).floor());
  }
  if (w * h < 1011712) {
    final s = sqrt(1048576 / (w * h));
    (w, h) = ((w * s).floor(), (h * s).floor());
  }
  return (w, h);
}

/// 「表情」的强度（官网 defry 0–5）。
List<String> get emotionStrengths => [
  tr.normalStrength,
  tr.slightlyWeaker,
  tr.weak,
  tr.weaker,
  tr.veryWeak,
  tr.weakest,
];

/// 导演工具「表情」的选项。
enum Emotion {
  neutral,
  happy,
  sad,
  angry,
  scared,
  surprised,
  tired,
  excited,
  nervous,
  thinking,
  confused,
  shy,
  disgusted,
  smug,
  bored,
  laughing,
  irritated,
  aroused,
  embarrassed,
  worried,
  love,
  determined,
  hurt,
  playful;

  String get label => switch (this) {
    Emotion.neutral => tr.calm,
    Emotion.happy => tr.happy,
    Emotion.sad => tr.sad,
    Emotion.angry => tr.angry,
    Emotion.scared => tr.scared,
    Emotion.surprised => tr.surprised,
    Emotion.tired => tr.tired,
    Emotion.excited => tr.excited,
    Emotion.nervous => tr.nervous,
    Emotion.thinking => tr.thinking,
    Emotion.confused => tr.confused,
    Emotion.shy => tr.shy,
    Emotion.disgusted => tr.disgusted,
    Emotion.smug => tr.smug,
    Emotion.bored => tr.bored,
    Emotion.laughing => tr.laughing,
    Emotion.irritated => tr.irritated,
    Emotion.aroused => tr.flustered,
    Emotion.embarrassed => tr.embarrassed,
    Emotion.worried => tr.worried,
    Emotion.love => tr.inLove,
    Emotion.determined => tr.determined,
    Emotion.hurt => tr.hurt,
    Emotion.playful => tr.playful,
  };
}

/// 增强的「幅度」：每档对应的强度和噪声。
const enhanceMagnitudes = <(double, double)>[(0.2, 0), (0.4, 0), (0.5, 0), (0.6, 0), (0.7, 0.1)];

/// V5 的 Max 增强按这个尺寸算点数（照官网的计价代码）：原图宽高各取 16 的倍数再放大 2 倍，
/// 超过 3,145,728 像素就等比缩小，宽高取最近的 32 的倍数（这样还超的话改成向下取）。
(int, int) maxEnhanceSize(int width, int height) {
  final w = width ~/ 16 * 16 * 2, h = height ~/ 16 * 16 * 2;
  if (w <= 0 || h <= 0) return (w, h);
  final k = min(1.0, sqrt(maxPixels / (w * h)));
  var mw = 32 * (w * k / 32).round(), mh = 32 * (h * k / 32).round();
  if (mw * mh > maxPixels) {
    mw = 32 * (w * k / 32).floor();
    mh = 32 * (h * k / 32).floor();
  }
  return (mw, mh);
}

/// 精准参考图要缩放到的尺寸。V4.5 是三种大图之一（留黑边），V5 是最接近比例的约 1MP 尺寸（裁切）。
(int, int) preciseReferenceSize(int width, int height, {required bool v5}) {
  final ratio = width / height;
  if (!v5) {
    return ratio > 1.2
        ? (1536, 1024)
        : ratio < 0.8
        ? (1024, 1536)
        : (1472, 1472);
  }
  (int, int)? best;
  var bestDistance = double.infinity;
  for (var long = 1024; long <= 4096; long += 64) {
    final short = (1024 * 1024 / long / 64).floor() * 64;
    for (final size in [(short, long), (long, short)]) {
      final d = (log(ratio) - log(size.$1 / size.$2)).abs();
      if (d < bestDistance) {
        bestDistance = d;
        best = size;
      }
    }
  }
  return best!;
}

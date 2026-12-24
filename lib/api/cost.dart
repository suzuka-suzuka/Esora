import 'dart:math';

import '../l10n/language.dart';
import 'generation.dart';
import 'nai_client.dart';

// 点数估算，照官网前端的计价代码（2026-12-11 核对 novelai.net/image）：
// 生成、图生图、局部重绘、增强、变体按同一个公式；Vibe、精准参考另算；放大按面积分档；
// 导演工具按 V3、28 步算。

/// 预计消耗。最终扣多少以服务器为准。
class CostEstimate {
  const CostEstimate({required this.anlas, required this.usesStamina, this.tooLong = false});

  final int anlas;

  /// 第一张图用 V5 体力抵扣（Opus 或中转会员 Key）。
  final bool usesStamina;

  /// 单张超过 [maxAnlasPerImage] 点。官网这时显示「生成时间太长」，不让生成。
  final bool tooLong;
}

/// 官网单张图的点数上限，超过就算参数无效。
const maxAnlasPerImage = 140;

/// 超过上限时官网生成按钮上的字（These settings would take too long to generate.）。
String get tooLongMessage => tr.generationTooLong;

/// 订阅有效的 Opus（官网是等级 ≥ 3）。
bool _opus(AccountInfo account) => account.active && account.tier >= 3;

/// 官网按实际请求的模型算价：局部重绘用对应的重绘模型。V5 Curated 的重绘借用
/// V4.5 Curated 的重绘模型，所以按 V4.5 算（不贵一半，也不看 V5 免费额度）。
bool _pricedAsV5(GenerationParams p, GenerateAction action) =>
    p.model.isV5 && !(action == GenerateAction.infill && p.model == ImageModel.v5Curated);

/// 生成的点数估算，公式照官网：
/// 每张 = 面积和步数的公式（Medium 档按 23 步再除以 1.75）× SMEA 加价（V3 文生图开 SMEA 贵 20%，
/// DYN 贵 40%）× V5 贵一半 × 强度（图生图按强度、重绘按重绘强度），向上取整，最少 2 点；
/// Opus 的第一张在 1MP、28 步以内免费（V5 还要免费额度没用完）。
/// 另加：精准参考每张每图 5 点；V4 / V4.5 的 Vibe 超过 4 张后每张每图 2 点，
/// 没编码过的每张再收 2 点编码费（V3 的 Vibe 不收费）。
/// [p] 的宽高要是实际请求的尺寸（聚焦重绘、增强按算好的尺寸传进来）。
/// 不知道账户情况时返回 null。
CostEstimate? estimateCost(
  GenerationParams p,
  AccountInfo? account, {
  GenerateAction action = GenerateAction.generate,
  int preciseRefs = 0,
  int vibes = 0,
  int uncachedVibes = 0,
}) {
  if (account == null) return null;
  final v5 = _pricedAsV5(p, action);
  final area = p.width * p.height;
  // V5 首张抵扣可以使用常规体力或额外体力。
  final allowance = !v5 || account.v5Allowance || (p.isMedium && account.v5MediumOnly);
  final free = _opus(account) && allowance && area <= 1048576 && p.effectiveSteps <= 28;

  final raw =
      2.951823174884865e-6 * area +
      5.753298233447344e-7 * area * (p.isMedium ? 23 : p.effectiveSteps);
  final modelBase = p.isMedium ? raw / 1.75 : raw.ceilToDouble();
  final strength = switch (action) {
    GenerateAction.generate => 1.0,
    GenerateAction.img2img => p.strength,
    GenerateAction.infill => p.model.hasInpaintStrength ? p.inpaintStrength : 1.0,
  };
  final smea = action == GenerateAction.generate && p.effectiveSmea;
  final smeaFactor = smea ? (p.effectiveSmeaDyn ? 1.4 : 1.2) : 1.0;
  final perImage = max(2, (modelBase * smeaFactor * (v5 ? 1.5 : 1) * strength).ceil());
  final billed = max(0, p.nSamples - (free ? 1 : 0));

  // 局部重绘：V4.5 的精准参考照样收费；编码过的 Vibe 不发。
  final infill = action == GenerateAction.infill;
  final precise = p.model.hasPreciseReference && (!infill || p.model.hasPreciseInInpaint)
      ? preciseRefs
      : 0;
  final useVibes = !infill && precise == 0 && p.model.encodesVibes;
  final references = (precise * 5 + (useVibes ? max(0, vibes - 4) * 2 : 0)) * p.nSamples;
  final encoding = useVibes ? uncachedVibes * 2 : 0;
  return CostEstimate(
    anlas: perImage * billed + references + encoding,
    usesStamina: free && v5,
    tooLong: perImage > maxAnlasPerImage,
  );
}

/// 放大的点数：按原图面积分档，1MP 以内 1 点，最多 4 点。
/// 和官网、中转一致，Opus 也照扣、不用体力。超过像素上限时返回 null。
int? upscaleCost(int width, int height) {
  final area = width * height;
  if (area <= 0 || area > maxPixels) return null;
  return area <= 1048576
      ? 1
      : area <= 1747627
      ? 2
      : area <= 2446678
      ? 3
      : 4;
}

/// 导演工具的点数，照官网：输入图先等比缩到 3MP 以内、再放大到至少 1MP（都向下取整），
/// 按 V3、28 步、一张算。移除背景 = 3 倍再加 5 点，Opus 也不免费；其余的 Opus 在 1MP 以内免费。
int augmentCost(int width, int height, {required bool backgroundRemoval, AccountInfo? account}) {
  var (w, h) = width > 0 && height > 0 ? (width, height) : (1024, 1024);
  if (w * h > maxPixels) {
    final r = sqrt(maxPixels / (w * h));
    (w, h) = ((w * r).floor(), (h * r).floor());
  }
  if (w * h < 1048576) {
    final r = sqrt(1048576 / (w * h));
    (w, h) = ((w * r).floor(), (h * r).floor());
  }
  final area = w * h;
  final base = max(2, (2.951823174884865e-6 * area + 5.753298233447344e-7 * area * 28).ceil());
  if (backgroundRemoval) return base * 3 + 5;
  return account != null && _opus(account) && area <= 1048576 ? 0 : base;
}

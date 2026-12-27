import 'package:esora/api/cost.dart';
import 'package:esora/api/generation.dart';
import 'package:esora/api/nai_client.dart';
import 'package:flutter_test/flutter_test.dart';

const _opus = AccountInfo(anlas: 100, tier: 3, active: true, v5Allowance: true);
const _opusNoV5 = AccountInfo(anlas: 100, tier: 3, active: true);
const _tablet = AccountInfo(anlas: 100, tier: 1, active: true);

void main() {
  test('不知道账户时不估算', () {
    expect(estimateCost(GenerationParams(model: ImageModel.v45Full, steps: 28), null), isNull);
  });

  test('Opus：常规尺寸、28 步以内、一张，免费', () {
    final cost = estimateCost(GenerationParams(model: ImageModel.v45Full, steps: 28), _opus)!;
    expect(cost.anlas, 0);
    expect(cost.usesStamina, false);
  });

  test('Opus 一次两张：第一张免费，第二张收费', () {
    expect(
      estimateCost(
        GenerationParams(model: ImageModel.v45Full, steps: 28, nSamples: 2),
        _opus,
      )!.anlas,
      20,
    );
  });

  test('非 Opus 按面积和步数收费', () {
    expect(
      estimateCost(GenerationParams(model: ImageModel.v45Full, steps: 28), _tablet)!.anlas,
      20,
    );
    expect(estimateCost(GenerationParams(model: ImageModel.v45Full, steps: 29), _opus)!.anlas, 20);
  });

  test('V5 贵一半；Opus 有 V5 额度时第一张用体力', () {
    final v5 = GenerationParams(steps: 28, model: ImageModel.v5Full, effort: Effort.high);
    expect(estimateCost(v5, _tablet)!.anlas, 30);
    expect(estimateCost(v5, _opusNoV5)!.anlas, 30);
    final free = estimateCost(v5, _opus)!;
    expect(free.anlas, 0);
    expect(free.usesStamina, true);
  });

  test('储备电池可抵扣 High 和 Medium 首张，其他图片、参考费和超规格仍收费', () {
    const battery = AccountInfo(anlas: 0, tier: 3, active: true, purchasedPercent: 100);
    for (final effort in [Effort.high, Effort.medium]) {
      final p = GenerationParams(steps: 28, model: ImageModel.v5Full, effort: effort);
      expect(estimateCost(p, battery)!.anlas, 0);
      expect(estimateCost(p, battery)!.usesStamina, true);
      p.nSamples = 2;
      expect(estimateCost(p, battery)!.anlas, effort == Effort.high ? 30 : 15);
      p.width = 1536;
      expect(estimateCost(p, battery)!.usesStamina, false);
    }
    final high = GenerationParams(model: ImageModel.v5Full, effort: Effort.high);
    expect(estimateCost(high, battery, preciseRefs: 1)!.anlas, 5);
    const expired = AccountInfo(anlas: 0, tier: 3, purchasedPercent: 100);
    expect(estimateCost(high, expired)!.usesStamina, false);
  });

  test('V5 额度耗尽时 Medium 和 High 都按点数估算', () {
    const empty = AccountInfo(anlas: 0, tier: 3, active: true, usagePercent: 0);
    for (final effort in [Effort.medium, Effort.high]) {
      final p = GenerationParams(model: ImageModel.v5Full, effort: effort);
      final cost = estimateCost(p, empty)!;
      expect(cost.anlas, greaterThan(0));
      expect(cost.usesStamina, isFalse);
    }
  });

  test('V5 Medium 更便宜', () {
    final medium = GenerationParams(steps: 28, model: ImageModel.v5Full, effort: Effort.medium);
    expect(estimateCost(medium, _tablet)!.anlas, 15);
  });

  test('图生图按强度打折，局部重绘按重绘强度打折', () {
    // 中转 README 的例子：832×1216、V5、28 步、强度 0.2、普通 Key 是 6 点。
    final v5 = GenerationParams(
      steps: 28,
      model: ImageModel.v5Full,
      strength: 0.2,
      effort: Effort.high,
    );
    expect(estimateCost(v5, _tablet, action: GenerateAction.img2img)!.anlas, 6);
    expect(estimateCost(v5, _opus, action: GenerateAction.img2img)!.anlas, 0);
    final infill = GenerationParams(
      model: ImageModel.v45Full,
      steps: 28,
      strength: 0.2,
      inpaintStrength: 0.5,
    );
    expect(estimateCost(infill, _tablet, action: GenerateAction.infill)!.anlas, 10);
    final weak = GenerationParams(model: ImageModel.v45Full, steps: 28, strength: 0.01);
    expect(estimateCost(weak, _tablet, action: GenerateAction.img2img)!.anlas, 2);
  });

  test('大图 Opus 也收费', () {
    final large = GenerationParams(model: ImageModel.v45Full, steps: 28, width: 1024, height: 1536);
    expect(estimateCost(large, _opus)!.anlas, greaterThan(0));
  });

  test('精准参考每张每图 5 点', () {
    final p = GenerationParams(model: ImageModel.v45Full, steps: 28, nSamples: 2);
    // 第一张免费（Opus），第二张 20，加上 2 张参考 × 2 张图 × 5。
    expect(estimateCost(p, _opus, preciseRefs: 2)!.anlas, 20 + 20);
  });

  test('Vibe：超过 4 张后每张每图 2 点，没编码的每张 2 点', () {
    final p = GenerationParams(model: ImageModel.v45Full, steps: 28);
    expect(estimateCost(p, _opus, vibes: 4)!.anlas, 0);
    expect(estimateCost(p, _opus, vibes: 6)!.anlas, 4);
    expect(estimateCost(p, _opus, vibes: 6, uncachedVibes: 3)!.anlas, 10);
    // V5 不发 Vibe，不收钱；有精准参考时 Vibe 不发。
    expect(
      estimateCost(
        GenerationParams(steps: 28, model: ImageModel.v5Full, effort: Effort.high),
        _tablet,
        vibes: 6,
      )!.anlas,
      30,
    );
    expect(estimateCost(p, _opus, vibes: 6, preciseRefs: 1)!.anlas, 5);
  });

  test('局部重绘：V4.5 的精准参考照收 5 点一张，Vibe 不发不收；V5 Full 重绘不带精准参考', () {
    final p = GenerationParams(model: ImageModel.v45Full, steps: 28, inpaintStrength: 1);
    int infill({int precise = 0, int vibes = 0}) => estimateCost(
      p,
      _tablet,
      action: GenerateAction.infill,
      preciseRefs: precise,
      vibes: vibes,
      uncachedVibes: vibes,
    )!.anlas;
    expect(infill(precise: 2), 30);
    expect(infill(vibes: 8), 20);
    p
      ..model = ImageModel.v5Full
      ..effort = Effort.high;
    expect(infill(precise: 2), infill());
  });

  test('V5 Max 增强的计价尺寸照官网：16 对齐放大 2 倍，缩到 3MP 内，32 对齐', () {
    // 832×1216 → 1664×2432 → 取整到 1472×2144 超了 3MP，改成向下取 1440×2144。
    expect(maxEnhanceSize(832, 1216), (1440, 2144));
    expect(maxEnhanceSize(1024, 1024), (1760, 1760));
    // 小图放大 2 倍还不到 3MP 时就是 2 倍。
    expect(maxEnhanceSize(512, 768), (1024, 1536));
    final p = GenerationParams(
      steps: 28,
      model: ImageModel.v5Full,
      strength: 0.5,
      effort: Effort.high,
      width: 1440,
      height: 2144,
    );
    expect(estimateCost(p, _tablet, action: GenerateAction.img2img)!.anlas, 45);
  });

  test('V5 Curated 局部重绘借用 V4.5 Curated 的模型，照 V4.5 收费', () {
    final p = GenerationParams(model: ImageModel.v5Curated, steps: 28, inpaintStrength: 1);
    expect(estimateCost(p, _tablet)!.anlas, 30);
    expect(estimateCost(p, _tablet, action: GenerateAction.infill)!.anlas, 20);
    // 不看 V5 免费额度：额度用完了 Opus 照样免费；也不算用体力。
    final opus = estimateCost(p, _opusNoV5, action: GenerateAction.infill)!;
    expect(opus.anlas, 0);
    expect(opus.usesStamina, false);
    // V5 Full 有自己的重绘模型，照 V5 收。
    p
      ..model = ImageModel.v5Full
      ..effort = Effort.high;
    expect(estimateCost(p, _tablet, action: GenerateAction.infill)!.anlas, 30);
    expect(estimateCost(p, _opusNoV5, action: GenerateAction.infill)!.anlas, 30);
  });

  test('等级 3 以上都算 Opus', () {
    const higher = AccountInfo(anlas: 100, tier: 4, active: true, v5Allowance: true);
    expect(estimateCost(GenerationParams(model: ImageModel.v45Full, steps: 28), higher)!.anlas, 0);
    const expired = AccountInfo(anlas: 100, tier: 3, v5Allowance: true);
    expect(
      estimateCost(GenerationParams(model: ImageModel.v45Full, steps: 28), expired)!.anlas,
      20,
    );
  });

  test('单张超过 140 点时官网不让生成', () {
    final v5 = GenerationParams(
      model: ImageModel.v5Full,
      effort: Effort.high,
      width: 1024,
      height: 3072,
      steps: 50,
    );
    final big = estimateCost(v5, _tablet)!;
    expect(big.tooLong, true);
    expect(estimateCost(v5..steps = 28, _tablet)!.tooLong, false);
    // 正好 140 点还可以。
    final v3 = GenerationParams(model: ImageModel.animeV3, width: 1024, height: 3072, steps: 50)
      ..autoSmea = false
      ..smea = true
      ..smeaDyn = true;
    final edge = estimateCost(v3, _tablet)!;
    expect(edge.anlas, 140);
    expect(edge.tooLong, false);
  });

  test('放大：按原图面积分档（和中转一致，Opus 也收费），太大不能放大', () {
    // 档位边界照中转 billing.test.mjs。
    for (final (w, h, cost) in [
      (448, 768, 1),
      (512, 512, 1),
      (640, 640, 1),
      (1024, 1024, 1),
      (1024, 1025, 2),
      (1024, 1706, 2),
      (1024, 1707, 3),
      (1024, 2389, 3),
      (1024, 2390, 4),
      (1024, 3072, 4),
    ]) {
      expect(upscaleCost(w, h), cost, reason: '$w×$h');
    }
    expect(upscaleCost(1024, 3073), isNull);
    expect(upscaleCost(4096, 4096), isNull);
  });

  test('导演工具：移除背景贵，其余 Opus 1MP 内免费', () {
    final bg = augmentCost(832, 1216, backgroundRemoval: true, account: _opus);
    final line = augmentCost(832, 1216, backgroundRemoval: false, account: _tablet);
    expect(bg, line * 3 + 5);
    expect(augmentCost(832, 1216, backgroundRemoval: false, account: _opus), 0);
    // 小图按放大到约 1MP 算，大图按缩到 3MP 内算；Opus 的大图不免费。
    expect(augmentCost(512, 512, backgroundRemoval: false, account: _tablet), 20);
    expect(augmentCost(2048, 2048, backgroundRemoval: false, account: _opus), 60);
    expect(augmentCost(2048, 2048, backgroundRemoval: true, account: _opus), 185);
  });

  test('V3 文生图开 SMEA 贵 20%，DYN 贵 40%；图生图不加价', () {
    int cost(GenerationParams p, [GenerateAction action = GenerateAction.generate]) =>
        estimateCost(p, _tablet, action: action)!.anlas;
    final p = GenerationParams(model: ImageModel.animeV3);
    expect(cost(p), 17);
    p
      ..autoSmea = false
      ..smea = true;
    expect(cost(p), 21);
    p.smeaDyn = true;
    expect(cost(p), 24);
    expect(cost(p, GenerateAction.img2img), 12);
    // 自动时看图大小：常规尺寸不开。
    p.autoSmea = true;
    expect(cost(p), 17);
  });

  test('V3 的 Vibe 不收费；V4 照 V4.5 收；V4 和 V3 没有精准参考', () {
    int cost(ImageModel m) => estimateCost(
      GenerationParams(model: m),
      _tablet,
      vibes: 6,
      uncachedVibes: 3,
      preciseRefs: 0,
    )!.anlas;
    expect(cost(ImageModel.animeV3), 17);
    expect(cost(ImageModel.v4Full), 17 + 4 + 6);
    expect(
      estimateCost(GenerationParams(model: ImageModel.v4Full), _tablet, preciseRefs: 1)!.anlas,
      17,
    );
  });

  test('V3 重绘没有重绘强度，按完整价格算', () {
    final p = GenerationParams(model: ImageModel.furryV3, inpaintStrength: 0.5);
    expect(estimateCost(p, _tablet, action: GenerateAction.infill)!.anlas, 17);
  });
}

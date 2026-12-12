import 'dart:math';

/// 图片区顶部进度条的状态（照官网）：流式按收到的步数走，非流式按估计时间走，出完图走满。
sealed class GenerationProgress {
  const GenerationProgress();
}

/// 流式生成：[value] 是整批的进度（0 到 1）。
final class StreamingProgress extends GenerationProgress {
  const StreamingProgress(this.value);

  final double value;
}

/// 非流式生成：在 [estimateMs] 毫秒里慢慢走到 92%。
final class EstimatingProgress extends GenerationProgress {
  const EstimatingProgress(this.estimateMs);

  final int estimateMs;
}

/// 图出来了：走满，停一下再消失。
final class DoneProgress extends GenerationProgress {
  const DoneProgress();
}

/// 官网默认丢掉的前几步（太糊，不显示也不算进度）；开了「不处理预览」时不丢。
int skippedSteps({required bool raw}) => raw ? 0 : 5;

/// 官网算流式进度的方法：每张图记最新一步（减去丢掉的步数），加起来除以整批的有效步数。
/// 一步要算两次的采样器总步数减半，图生图、重绘按强度缩短。
class StreamProgressTracker {
  StreamProgressTracker._(this._steps, this._samples, this._total, this._skip);

  /// 从发出去的请求体算（字段和官网一样）。
  factory StreamProgressTracker.fromRequest(Map<String, Object?> body, {required bool raw}) {
    final parameters = body['parameters'] as Map? ?? const {};
    final steps = (parameters['steps'] as num?)?.toInt() ?? 28;
    final samples = max(1, (parameters['n_samples'] as num?)?.toInt() ?? 1);
    var total = (steps * samples).toDouble();
    if (_doubleStepSamplers.contains(parameters['sampler'])) total /= 2;
    final strength = parameters['strength'] as num?;
    final img2img = parameters['img2img'];
    final inpaintStrength = img2img is Map ? img2img['strength'] as num? : null;
    switch (body['action']) {
      case 'img2img' when strength != null && strength != 0:
        total = (total * strength).ceilToDouble();
      case 'infill' when inpaintStrength != null && inpaintStrength != 0:
        total = (total * inpaintStrength).ceilToDouble();
    }
    return StreamProgressTracker._(steps, samples, total, skippedSteps(raw: raw));
  }

  static const _doubleStepSamplers = {'k_dpmpp_2s_ancestral', 'k_dpmpp_sde'};

  final int _steps;
  final int _samples;
  final double _total;
  final int _skip;
  final _done = <int, int>{};

  /// 收到第 [sample] 张的第 [step] 步。返回 false 表示这一步不用（太早或乱序），预览也别换。
  bool intermediate(int sample, int step) {
    if (step < _skip) return false;
    final prev = _done[sample];
    // 官网就是这么比的（拿步数和减过的值比），照抄。
    if (prev != null && prev != 0 && step <= prev) return false;
    _done[sample] = step - _skip;
    return true;
  }

  /// 第 [sample] 张出完了。
  void finished(int sample) => _done[sample] = _steps - _skip;

  /// 整批进度，官网四舍五入到百分之一；还不到 0.01 时为空（进度条先不动）。
  double? get value {
    final sum = _done.values.fold(0, (a, b) => a + b);
    final raw = sum / (_total - _samples * _skip);
    if (raw.isNaN) return null;
    if (raw.isInfinite) return raw > 0 ? 1 : null;
    final rounded = (raw * 100).round() / 100;
    return rounded > 0 ? min(1.0, rounded) : null;
  }
}

/// 官网估计非流式生成要多久：每百万像素每步多少毫秒（学出来的，默认 300），至少 400 毫秒。
int estimateGenerationMs(int steps, int width, int height, double msPerStepMegapixel) =>
    max(400, _work(steps, width, height) * _validRate(msPerStepMegapixel)).round();

/// 生成完记一下这次用了多久，返回新的「每百万像素每步毫秒数」（和官网一样新的占三成）。
double learnGenerationRate(
  int steps,
  int width,
  int height,
  int elapsedMs,
  double msPerStepMegapixel,
) {
  final rate = (elapsedMs / _work(steps, width, height)).clamp(20.0, 5000.0);
  return 0.3 * rate + 0.7 * _validRate(msPerStepMegapixel);
}

double _work(int steps, int width, int height) => max(1.0, width * height / 1e6 * steps);

double _validRate(double v) => v.isFinite && v > 0 ? v : 300;

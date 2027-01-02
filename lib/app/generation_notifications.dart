import 'dart:async';

import '../core/android_bridge.dart';
import '../features/generate/generate_controller.dart';
import '../features/generate/generation_progress.dart';
import '../l10n/language.dart';

typedef _Notice = ({String title, String text, int? progress});

/// 一轮批次共用一个前台服务。进度更新不依赖 Flutter 帧，锁屏后也能继续。
class GenerationNotifications {
  GenerationNotifications(this.onUnavailable);

  final void Function() onUnavailable;
  _Notice? _sent, _latest;
  Timer? _throttle;
  int? _historyAtStart;
  bool _batched = false, _stopping = false;

  void sync(GenerateController c, {required bool background}) {
    if (!c.hasTransfers) {
      stop();
    } else if (!c.runningBatches || c.busy || c.cooldownLeft != null || c.batchStopping) {
      // 单批结束和更新已完成数之间有一次空闲通知，不让进度条在这时倒退。
      _latest = _progress(c);
      if (_throttle == null) _publish();
    }

    // 单独编码 Vibe 也需要前台服务，但不能算成一次出图。
    if (c.busy || c.runningBatches) {
      _historyAtStart ??= c.historyAdded;
      _batched = c.runningBatches;
      _stopping = c.batchStopping;
    } else if (_historyAtStart case final before?) {
      _historyAtStart = null;
      if (!background) return;
      final total = _batched ? c.batchTotal : 1;
      final done = _batched ? c.completedBatches : (c.historyAdded > before ? 1 : 0);
      final title = c.error != null
          ? tr.backgroundFailed
          : done == total
          ? tr.backgroundComplete
          : _stopping
          ? tr.backgroundStopped
          : tr.backgroundFailed;
      final text = _batched ? tr.backgroundBatches(done, total) : tr.backgroundResultText;
      unawaited(AndroidBridge.generationResult(tr.backgroundResults, title, text));
    }
  }

  _Notice _progress(GenerateController c) {
    final stage = c.busyLabel ?? tr.encodingVibe;
    // 非流式的时间估算只用于画布动画。流式即使走满，也要等保存完成才算成功。
    final step = switch (c.generationProgress) {
      StreamingProgress(:final value) when c.busy => (value * 100).round().clamp(0, 99),
      _ when c.busy && !c.awaitingImages => 99,
      _ => null,
    };
    final i = c.batchIndex;
    if (i == null) {
      return (
        title: step == null ? stage : '$stage · $step%',
        text: tr.backgroundText,
        progress: step,
      );
    }
    final total = c.batchTotal;
    final done = c.completedBatches;
    final left = c.cooldownLeft;
    final title = c.batchStopping
        ? tr.stopAfterBatch
        : left != null
        ? tr.cooldownStatus(left, i + 1, total)
        : tr.batchProgress(c.busyLabel ?? tr.generating, i, total);
    final progress = (done * 100 + (left == null ? step ?? 0 : 0)) ~/ total;
    return (title: title, text: tr.backgroundBatches(done, total), progress: progress);
  }

  // 流式预览一秒能来几十帧。合并更新并保留最后一次，避免系统丢弃通知。
  void _publish() {
    final notice = _latest;
    if (notice == null || notice == _sent) return;
    final update = _sent != null;
    _sent = notice;
    _throttle = Timer(const Duration(seconds: 1), () {
      _throttle = null;
      _publish();
    });
    unawaited(_send(notice, update: update));
  }

  Future<void> _send(_Notice notice, {required bool update}) async {
    final ok = await AndroidBridge.generationService(
      channelName: tr.backgroundTitle,
      title: notice.title,
      text: notice.text,
      progress: notice.progress,
      update: update,
    );
    if (!ok && !update && _sent != null) onUnavailable();
  }

  void stop() {
    if (_sent == null) return;
    _throttle?.cancel();
    _throttle = null;
    _sent = _latest = null;
    unawaited(AndroidBridge.generationService());
  }
}

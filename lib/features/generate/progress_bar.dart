import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import 'generation_progress.dart';

/// 官网图片区顶部那条细进度条：14 高，半透明底色的胶囊里一条 4 高的轨道。
/// 流式按进度走，非流式在估计时间里走到 92%，出完图走满再淡出；还没有进度时一小段来回滑。
class GenerationProgressBar extends StatefulWidget {
  const GenerationProgressBar({super.key, required this.progress, required this.generating});

  final GenerationProgress? progress;
  final bool generating;

  @override
  State<GenerationProgressBar> createState() => _GenerationProgressBarState();
}

class _GenerationProgressBarState extends State<GenerationProgressBar>
    with TickerProviderStateMixin {
  // 官网用的缓动 cubic-bezier(0.25, 0.46, 0.45, 0.94)。
  static const _curve = Cubic(0.25, 0.46, 0.45, 0.94);

  late final _fill = AnimationController(vsync: this);
  late final _slide = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  bool get _indeterminate => widget.progress == null && widget.generating;
  bool get _idle => widget.progress == null && !widget.generating;

  @override
  void initState() {
    super.initState();
    _apply();
  }

  @override
  void didUpdateWidget(GenerationProgressBar old) {
    super.didUpdateWidget(old);
    if (!identical(old.progress, widget.progress) || old.generating != widget.generating) _apply();
  }

  void _apply() {
    switch (widget.progress) {
      case StreamingProgress(:final value):
        _fill.animateTo(value.clamp(0.0, 1.0), duration: const Duration(milliseconds: 250), curve: _curve);
      case EstimatingProgress(:final estimateMs):
        _fill.value = 0;
        _fill.animateTo(0.92, duration: Duration(milliseconds: estimateMs), curve: _curve);
      case DoneProgress():
        _fill.animateTo(1, duration: const Duration(milliseconds: 180), curve: _curve);
      case null:
        _fill.value = 0;
    }
    if (_indeterminate) {
      if (!_slide.isAnimating) _slide.repeat();
    } else {
      _slide
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _fill.dispose();
    _slide.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final indeterminate = _indeterminate;
    final track = SizedBox(
      height: 4,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: LayoutBuilder(
          builder: (context, box) {
            final width = box.maxWidth;
            return AnimatedBuilder(
              animation: Listenable.merge([_fill, _slide]),
              builder: (context, _) {
                // 来回滑的那段是轨道的 35% 宽，从左边外面（-100%）滑到 290%。
                final slide = Curves.easeInOut.transform(_slide.value);
                return Stack(
                  children: [
                    const Positioned.fill(child: ColoredBox(color: Palette.raised)),
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: width * _fill.value,
                      child: const _Bar(),
                    ),
                    if (indeterminate)
                      Positioned(
                        left: width * 0.35 * (-1 + 3.9 * slide),
                        top: 0,
                        bottom: 0,
                        width: width * 0.35,
                        child: const _Bar(),
                      ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
    return IgnorePointer(
      child: SizedBox(
        height: 14,
        child: Row(
          children: [
            Expanded(
              child: AnimatedOpacity(
                opacity: _idle ? 0 : 1,
                duration: const Duration(milliseconds: 200),
                curve: Curves.ease,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                  decoration: BoxDecoration(
                    color: Palette.background.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: track,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Bar extends StatelessWidget {
  const _Bar();

  @override
  Widget build(BuildContext context) => const DecoratedBox(
    decoration: BoxDecoration(
      color: Palette.accent,
      borderRadius: BorderRadius.all(Radius.circular(2)),
    ),
  );
}

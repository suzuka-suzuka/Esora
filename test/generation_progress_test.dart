import 'package:esora/app/palette.dart';
import 'package:esora/features/generate/generation_progress.dart';
import 'package:esora/features/generate/progress_bar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Map<String, Object?> _body({
  String action = 'generate',
  int steps = 28,
  int samples = 1,
  String sampler = 'k_euler_ancestral',
  Map<String, Object?> extra = const {},
}) => {
  'action': action,
  'parameters': {'steps': steps, 'n_samples': samples, 'sampler': sampler, ...extra},
};

void main() {
  group('流式进度（照官网）', () {
    test('丢掉前 5 步，从第 5 步开始算', () {
      final t = StreamProgressTracker.fromRequest(_body(), raw: false);
      expect(t.intermediate(0, 3), isFalse);
      expect(t.value, isNull);
      expect(t.intermediate(0, 5), isTrue);
      expect(t.value, isNull); // 0 / 23
      expect(t.intermediate(0, 13), isTrue);
      expect(t.value, 0.35); // 8 / 23
      t.finished(0);
      expect(t.value, 1);
    });

    test('不处理预览时每一步都算', () {
      final t = StreamProgressTracker.fromRequest(_body(), raw: true);
      expect(t.intermediate(0, 0), isTrue);
      expect(t.intermediate(0, 13), isTrue);
      expect(t.value, 0.46); // 13 / 28
    });

    test('一步算两次的采样器总步数减半', () {
      final t = StreamProgressTracker.fromRequest(
        _body(sampler: 'k_dpmpp_2s_ancestral'),
        raw: false,
      );
      t.intermediate(0, 9);
      expect(t.value, 0.44); // 4 / (14 - 5)
    });

    test('图生图按强度缩短，出完超过 1 也只到 1', () {
      final t = StreamProgressTracker.fromRequest(
        _body(action: 'img2img', extra: {'strength': 0.7}),
        raw: false,
      );
      t.intermediate(0, 12);
      expect(t.value, 0.47); // 7 / (ceil(19.6) - 5)
      t.finished(0);
      expect(t.value, 1);
    });

    test('重绘只看 img2img 里的强度', () {
      final withStrength = StreamProgressTracker.fromRequest(
        _body(
          action: 'infill',
          extra: {
            'strength': 0.7,
            'img2img': {'strength': 0.5, 'color_correct': true},
          },
        ),
        raw: false,
      );
      withStrength.intermediate(0, 9);
      expect(withStrength.value, 0.44); // 4 / (14 - 5)

      final plain = StreamProgressTracker.fromRequest(
        _body(action: 'infill', extra: {'strength': 0.7}),
        raw: false,
      );
      plain.intermediate(0, 13);
      expect(plain.value, 0.35); // 8 / (28 - 5)
    });

    test('一次出好几张时算整批的进度', () {
      final t = StreamProgressTracker.fromRequest(_body(samples: 2), raw: false);
      t.intermediate(0, 13);
      expect(t.value, 0.17); // 8 / 46
      t.intermediate(1, 13);
      expect(t.value, 0.35); // 16 / 46
    });

    test('乱序到的旧步数不要', () {
      final t = StreamProgressTracker.fromRequest(_body(), raw: false);
      t.intermediate(0, 13);
      expect(t.intermediate(0, 8), isFalse);
      expect(t.value, 0.35);
    });

    test('步数太少分母为零时不出进度', () {
      final t = StreamProgressTracker.fromRequest(_body(steps: 5), raw: false);
      t.intermediate(0, 5);
      t.finished(0);
      expect(t.value, isNull);
    });
  });

  group('非流式估时（照官网）', () {
    test('每百万像素每步 300 毫秒，至少 400 毫秒', () {
      expect(estimateGenerationMs(28, 1024, 1024, 300), 8808);
      expect(estimateGenerationMs(1, 64, 64, 300), 400);
      expect(estimateGenerationMs(28, 1024, 1024, double.nan), 8808);
    });

    test('按这次的用时更新，新的占三成', () {
      expect(learnGenerationRate(28, 1024, 1024, 5000, 300), closeTo(261.09, 0.01));
      // 太快、太慢都有上下限（20 到 5000）。
      expect(learnGenerationRate(28, 1024, 1024, 0, 300), closeTo(216, 1e-9));
      expect(learnGenerationRate(1, 64, 64, 60000, 300), closeTo(1710, 1e-9));
    });
  });

  group('进度条', () {
    Future<void> pump(WidgetTester tester, GenerationProgress? progress, bool generating) =>
        tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                width: 408,
                child: GenerationProgressBar(progress: progress, generating: generating),
              ),
            ),
          ),
        );

    double opacity(WidgetTester tester) =>
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;

    List<Rect> bars(WidgetTester tester) => [
      for (final e in find
          .byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                (w.decoration as BoxDecoration?)?.color == Palette.accent,
          )
          .evaluate())
        if (e.renderObject case final RenderBox box)
          box.localToGlobal(Offset.zero) & box.size,
    ];

    testWidgets('没在生成时看不见', (tester) async {
      await pump(tester, null, false);
      expect(opacity(tester), 0);
      expect(tester.getSize(find.byType(GenerationProgressBar)).height, 14);
    });

    testWidgets('流式按进度走，出完走满', (tester) async {
      await pump(tester, null, true);
      expect(opacity(tester), 1);
      await pump(tester, const StreamingProgress(0.5), true);
      await tester.pump(const Duration(milliseconds: 300));
      // 轨道宽 408 - 左右各 4 = 400。
      expect(bars(tester).single.width, closeTo(200, 0.5));
      await pump(tester, const DoneProgress(), false);
      await tester.pump(const Duration(milliseconds: 200));
      expect(bars(tester).single.width, closeTo(400, 0.5));
      await pump(tester, null, false);
      await tester.pumpAndSettle();
      expect(opacity(tester), 0);
    });

    testWidgets('非流式在估计时间里走到 92%', (tester) async {
      await pump(tester, const EstimatingProgress(1000), true);
      await tester.pump(const Duration(milliseconds: 1000));
      expect(bars(tester).single.width, closeTo(368, 0.5));
      await tester.pump(const Duration(seconds: 5));
      expect(bars(tester).single.width, closeTo(368, 0.5));
    });

    testWidgets('还没有进度时有一段来回滑', (tester) async {
      await pump(tester, null, true);
      await tester.pump(const Duration(milliseconds: 550));
      final rects = bars(tester);
      expect(rects, hasLength(2));
      expect(rects.last.width, closeTo(140, 0.5));
      await pump(tester, const StreamingProgress(0.2), true);
      await tester.pump();
      expect(bars(tester), hasLength(1));
    });
  });
}

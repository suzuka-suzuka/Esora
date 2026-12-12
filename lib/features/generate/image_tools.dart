import 'package:material_ui/material_ui.dart';

import '../../api/cost.dart';
import '../../api/generation.dart';
import '../../app/palette.dart';
import 'generate_controller.dart';
import 'widgets.dart';

String _costText(CostEstimate? cost) => cost == null
    ? '点数未知'
    : cost.tooLong
    ? tooLongMessage
    : cost.anlas == 0
    ? (cost.usesStamina ? '免费（用 V5 体力）' : '免费')
    : '${cost.anlas} 点';

String _anlasText(int? anlas) => anlas == null
    ? '点数未知'
    : anlas == 0
    ? '免费'
    : '$anlas 点';

class _CostLine extends StatelessWidget {
  const _CostLine(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Text('预计消耗', style: TextStyle(fontSize: 14, color: Palette.muted)),
        const Spacer(),
        Text(
          text,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Palette.accent),
        ),
      ],
    );
  }
}

/// 官网的「增强」对话框。
Future<void> showEnhanceDialog(
  BuildContext context,
  GenerateController c,
  HistoryEntry entry,
) async {
  final run = await showDialog<Future<void> Function()>(
    context: context,
    builder: (_) => _EnhanceDialog(controller: c, entry: entry),
  );
  await run?.call();
}

class _EnhanceDialog extends StatefulWidget {
  const _EnhanceDialog({required this.controller, required this.entry});

  final GenerateController controller;
  final HistoryEntry entry;

  @override
  State<_EnhanceDialog> createState() => _EnhanceDialogState();
}

enum _Scale {
  x1(1, '1×'),
  x15(1.5, '1.5×'),
  x2(2, '2×'),
  max(1, 'Max');

  const _Scale(this.factor, this.label);

  final double factor;
  final String label;
}

/// 每种图片面积上次选的放大倍数（官网也按面积记）。
final _lastScale = <int, _Scale>{};

class _EnhanceDialogState extends State<_EnhanceDialog> {
  int _magnitude = 3;
  bool _custom = false;
  late double _strength = enhanceMagnitudes[_magnitude - 1].$1;
  late double _noise = enhanceMagnitudes[_magnitude - 1].$2;
  _Scale? _scale;

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final e = widget.entry;
    // 官网：能选的倍数看图的尺寸和当前模型，从小到大排，Max 在最后。
    final scales = [
      for (final s in _Scale.values)
        if (s == _Scale.max ? c.canMaxEnhance(e) : c.enhanceFactors(e).contains(s.factor)) s,
    ];
    final area = e.width * e.height;
    // 默认用这个尺寸上次选的，没选过就用最大的（官网也是先 Max，再 2×、1.5×）。
    if (!scales.contains(_scale)) {
      final last = _lastScale[area];
      _scale = scales.contains(last) ? last : scales.lastOrNull;
    }
    final scale = _scale;
    final factor = scale?.factor ?? 1;
    final isMax = scale == _Scale.max;
    final (w, h) = c.enhanceSize(e, factor);
    final cost = scale == null
        ? null
        : c.enhanceCost(e, strength: _strength, scale: factor, max: isMax);
    final sizeText = scale == null
        ? '这张图不能增强'
        : isMax
        ? '约 3MP'
        : '$w × $h';

    return AlertDialog(
      title: const Text('增强'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            NumberSlider(
              label: '幅度',
              value: _magnitude.toDouble(),
              min: 1,
              max: 5,
              step: 1,
              onChanged: _custom
                  ? null
                  : (v) => setState(() {
                      _magnitude = v.round();
                      final (strength, noise) = enhanceMagnitudes[_magnitude - 1];
                      _strength = strength;
                      _noise = noise;
                    }),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: CheckRow(
                label: '单独设置强度和噪声',
                value: _custom,
                onChanged: (v) => setState(() => _custom = v),
              ),
            ),
            if (_custom) ...[
              const SizedBox(height: 8),
              NumberSlider(
                label: '强度',
                value: _strength,
                min: 0.01,
                max: 0.99,
                step: 0.01,
                onChanged: (v) => setState(() => _strength = v),
              ),
              const SizedBox(height: 12),
              NumberSlider(
                label: '噪声',
                value: _noise,
                min: 0,
                max: 0.99,
                step: 0.01,
                onChanged: (v) => setState(() => _noise = v),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                const Text('放大', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                const Spacer(),
                if (scales.isNotEmpty)
                  SizedBox(
                    width: 70.0 * scales.length,
                    child: Segmented<_Scale>(
                      values: scales,
                      selected: scale,
                      label: (s) => s.label,
                      height: 36,
                      onChanged: (s) => setState(() {
                        _scale = s;
                        _lastScale[area] = s;
                      }),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                const Text('尺寸', style: TextStyle(fontSize: 14, color: Palette.muted)),
                const Spacer(),
                Text('${e.width} × ${e.height} → $sizeText', style: const TextStyle(fontSize: 14)),
              ],
            ),
            if (scale != null) ...[const SizedBox(height: 6), _CostLine(_costText(cost))],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
        FilledButton(
          onPressed: scale == null || (cost?.tooLong ?? false)
              ? null
              : () => Navigator.of(context).pop(
                  () => c.enhance(e, strength: _strength, noise: _noise, scale: factor, max: isMax),
                ),
          child: const Text('增强'),
        ),
      ],
    );
  }
}

/// 「变体」：先确认张数和点数。
Future<void> confirmVariations(BuildContext context, GenerateController c, HistoryEntry e) async {
  final cost = c.variationsCost(e);
  final (w, h) = generationSizeFor(e.width, e.height);
  final count = GenerateController.variationCount(w, h);
  final ok = await _confirm(
    context,
    title: '生成变体',
    body: '生成 $count 张变体（$w × $h）',
    cost: _costText(cost),
    action: cost?.tooLong ?? false ? null : '生成',
  );
  if (ok) await c.variations(e);
}

/// 「放大」：先确认尺寸和点数。
Future<void> confirmUpscale(BuildContext context, GenerateController c, HistoryEntry e) async {
  final cost = c.upscaleCostFor(e);
  if (cost == null) {
    await _confirm(
      context,
      title: '放大',
      body: '${e.width} × ${e.height} 太大了，不能再放大。',
      cost: null,
      action: null,
    );
    return;
  }
  final ok = await _confirm(
    context,
    title: '放大',
    body: '${e.width} × ${e.height} → ${e.width * 4} × ${e.height * 4}',
    cost: _anlasText(cost),
    action: '放大',
  );
  if (ok) await c.upscale(e);
}

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String body,
  required String? cost,
  required String? action,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(body),
            if (cost != null) ...[const SizedBox(height: 12), _CostLine(cost)],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(action == null ? '知道了' : '取消'),
        ),
        if (action != null)
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: Text(action)),
      ],
    ),
  );
  return ok ?? false;
}

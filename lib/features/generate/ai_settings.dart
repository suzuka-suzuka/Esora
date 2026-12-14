import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/generation.dart';
import '../../app/palette.dart';
import '../../core/settings.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
import 'layout/layout_view.dart';
import 'widgets.dart';

IconData _shapeIcon(ImageShape shape) => switch (shape) {
  ImageShape.portrait => Icons.crop_portrait,
  ImageShape.landscape => Icons.crop_landscape,
  ImageShape.square => Icons.crop_square,
};

SizePreset? _presetOf(SizeGroup group, ImageShape shape) {
  for (final s in sizePresets) {
    if (s.group == group && s.shape == shape) return s;
  }
  return null;
}

const _titleStyle = TextStyle(fontSize: 16, fontWeight: FontWeight.w600);

/// 左栏「图片设置」：分辨率和张数（布局里是两个元素）。
class ImageSettingsSection extends StatelessWidget {
  const ImageSettingsSection({super.key, required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ResolutionSetting(controller: controller),
        const SizedBox(height: 14),
        ImageCountSetting(controller: controller),
      ],
    );
  }
}

/// 布局元素「分辨率」：尺寸、分组和方向。
class ResolutionSetting extends StatelessWidget {
  const ResolutionSetting({super.key, required this.controller});

  final GenerateController controller;

  void _apply(SizePreset s) => controller.update((p) {
    p.width = s.width;
    p.height = s.height;
  });

  @override
  Widget build(BuildContext context) {
    final p = controller.params;
    final preset = sizePresetFor(p.width, p.height);
    final group = preset?.group ?? SizeGroup.custom;
    final shapeGroup = group == SizeGroup.custom ? SizeGroup.normal : group;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(context.l10n.resolution, style: _titleStyle),
            const Spacer(),
            _ResolutionBox(controller: controller),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            SizedBox(
              width: 114,
              child: NaiDropdown<SizeGroup>(
                value: group,
                items: SizeGroup.values,
                itemLabel: (g) => g.label,
                height: 40,
                radius: 8,
                fontSize: 15,
                expand: true,
                onSelected: (g) {
                  if (g == SizeGroup.custom) return;
                  final s =
                      _presetOf(g, preset?.shape ?? ImageShape.portrait) ??
                      _presetOf(g, ImageShape.portrait);
                  if (s != null) _apply(s);
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Segmented<ImageShape>(
                values: ImageShape.values,
                selected: preset?.shape,
                icon: _shapeIcon,
                tooltip: (s) {
                  final x = _presetOf(shapeGroup, s);
                  return x == null ? s.label : '${s.label}  ${x.width} × ${x.height}';
                },
                enabled: (s) => _presetOf(shapeGroup, s) != null,
                onChanged: (s) => _apply(_presetOf(shapeGroup, s)!),
              ),
            ),
          ],
        ),
        if (p.width * p.height > maxPixels) ...[
          const SizedBox(height: 6),
          Text(
            context.l10n.pixelLimit(maxPixels),
            style: const TextStyle(fontSize: 12, color: Palette.danger),
          ),
        ],
      ],
    );
  }
}

/// 布局元素「生成张数」：每次生成几张。点标题换成「生成批次」：点一次生成连着跑几批、
/// 每批之间冷却几秒（官网没有）。两个互不影响，切换只是换着显示，张数和批次一直都有效。
class ImageCountSetting extends StatelessWidget {
  const ImageCountSetting({super.key, required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final s = c.settings;
    final p = c.params;
    final batches = s.showBatchCount;
    final maxImages = maxImagesFor(p.width, p.height);
    // 另一个也在起作用，标题右边提一句。
    final hint = batches
        ? context.l10n.imagesPerBatch(p.nSamples)
        : s.batchCount > 1
        ? context.l10n.totalBatches(s.batchCount)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Tooltip(
              message: batches ? context.l10n.switchToImages : context.l10n.switchToBatches,
              child: InkWell(
                borderRadius: BorderRadius.circular(4),
                onTap: () {
                  s.showBatchCount = !batches;
                  c.settingsChanged();
                },
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      batches ? context.l10n.batchCount : context.l10n.imagesToGenerate,
                      style: _titleStyle,
                    ),
                    const SizedBox(width: 4),
                    const Icon(Icons.swap_horiz, size: 16, color: Palette.muted),
                  ],
                ),
              ),
            ),
            const Spacer(),
            if (hint != null)
              Text(hint, style: const TextStyle(fontSize: 13, color: Palette.muted)),
          ],
        ),
        const SizedBox(height: 8),
        if (batches)
          _BatchBox(controller: c)
        else
          Segmented<int>(
            values: [for (var i = 1; i <= maxImages; i++) i],
            selected: p.nSamples,
            label: (i) => '$i',
            onChanged: (i) => c.update((p) => p.nSamples = i),
          ),
      ],
    );
  }
}

/// 「生成批次」那一栏：批次数（带加减）和每批之间冷却的秒数。改了下次点生成时生效。
class _BatchBox extends StatelessWidget {
  const _BatchBox({required this.controller});

  final GenerateController controller;

  static const _labelStyle = TextStyle(fontSize: 14, color: Palette.muted);

  void _setCount(int v) {
    controller.settings.batchCount = v.clamp(1, AppSettings.maxBatchCount);
    controller.settingsChanged();
  }

  static String _seconds(num v) => v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final s = controller.settings;
    final count = s.batchCount;
    return LayoutBuilder(
      builder: (context, bounds) {
        final stacked = bounds.maxWidth < 345 || MediaQuery.textScalerOf(context).scale(14) > 16;
        final buttonSize = stacked ? 42.0 : 26.0;
        const fieldWidth = 56.0;

        Widget label(String text) => FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(text, style: _labelStyle),
        );

        Widget rowLabel(String text) =>
            stacked ? Expanded(child: label(text)) : Flexible(child: label(text));

        return Container(
          height: stacked ? 96 : 40,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: Palette.panel,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Palette.border, width: 0.8),
          ),
          child: Flex(
            direction: stacked ? Axis.vertical : Axis.horizontal,
            children: [
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    rowLabel(context.l10n.batch),
                    if (!stacked) const SizedBox(width: 6),
                    FlatIconButton(
                      icon: Icons.remove,
                      tooltip: context.l10n.fewerBatches,
                      size: buttonSize,
                      iconSize: 16,
                      onPressed: count > 1 ? () => _setCount(s.batchCount - 1) : null,
                    ),
                    NumberBox(
                      key: const ValueKey('batch-count'),
                      value: count,
                      width: stacked ? fieldWidth : 52,
                      format: (v) => '$v',
                      parse: (t) => int.tryParse(t)?.clamp(1, AppSettings.maxBatchCount),
                      onCommit: (v) => _setCount(v.toInt()),
                    ),
                    FlatIconButton(
                      icon: Icons.add,
                      tooltip: context.l10n.moreBatches,
                      size: buttonSize,
                      iconSize: 16,
                      onPressed: count < AppSettings.maxBatchCount
                          ? () => _setCount(s.batchCount + 1)
                          : null,
                    ),
                  ],
                ),
              ),
              if (stacked)
                const Divider()
              else
                const SizedBox(
                  height: 22,
                  child: VerticalDivider(width: 12, color: Palette.border),
                ),
              Expanded(
                child: Tooltip(
                  message: context.l10n.cooldownHint,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      rowLabel(context.l10n.cooldown),
                      // 分两行时给减号留空位，秒数单位放在加号正下方。
                      SizedBox(width: stacked ? buttonSize : 6),
                      NumberBox(
                        key: const ValueKey('batch-cooldown'),
                        value: s.batchCooldown,
                        width: fieldWidth,
                        decimal: true,
                        format: _seconds,
                        parse: (t) {
                          final v = double.tryParse(t);
                          if (v == null || !v.isFinite) return null;
                          return ((v * 10).round() / 10).clamp(0.0, AppSettings.maxBatchCooldown);
                        },
                        onCommit: (v) {
                          s.batchCooldown = v.toDouble();
                          controller.settingsChanged();
                        },
                      ),
                      if (!stacked) const SizedBox(width: 6),
                      SizedBox(
                        width: stacked ? buttonSize : null,
                        child: label(context.l10n.seconds),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 「832 × 1216」：两个数字可以直接改，点中间的 × 交换宽高。
class _ResolutionBox extends StatelessWidget {
  const _ResolutionBox({required this.controller});

  final GenerateController controller;

  Widget _field(int value, ValueChanged<int> onCommit) => NumberBox(
    value: value,
    width: 50,
    bare: true,
    fontSize: 14,
    format: (v) => '$v',
    parse: (t) {
      final v = int.tryParse(t);
      return v == null ? null : snapDimension(v);
    },
    onCommit: (v) => onCommit(v.toInt()),
  );

  @override
  Widget build(BuildContext context) {
    final p = controller.params;
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(color: Palette.raised, borderRadius: BorderRadius.circular(4)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _field(p.width, (v) => controller.update((p) => p.width = v)),
          Tooltip(
            message: context.l10n.swapSize,
            child: InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: () => controller.update((p) {
                final w = p.width;
                p.width = p.height;
                p.height = w;
              }),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Icon(Icons.close, size: 13, color: Palette.muted),
              ),
            ),
          ),
          _field(p.height, (v) => controller.update((p) => p.height = v)),
        ],
      ),
    );
  }
}

/// 左栏底部的 AI 设置：平时是一行摘要（步数、引导、种子、采样器），点开是完整面板。
class AiSettingsDock extends StatefulWidget {
  const AiSettingsDock({super.key, required this.controller, this.maxPanelHeight = 520});

  final GenerateController controller;
  final double maxPanelHeight;

  @override
  State<AiSettingsDock> createState() => _AiSettingsDockState();
}

class _AiSettingsDockState extends State<AiSettingsDock> {
  bool _open = false;
  bool _advanced = false;

  @override
  Widget build(BuildContext context) {
    return _open ? _panel() : _summary();
  }

  Widget _summary() {
    final p = widget.controller.params;
    Widget item(String label, String value, int flex) => Expanded(
      flex: flex,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(label, style: const TextStyle(fontSize: 13, color: Palette.muted)),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
    return Material(
      color: Palette.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: Palette.border, width: 0.8),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => setState(() => _open = true),
        child: SizedBox(
          height: 63,
          child: Padding(
            padding: const EdgeInsets.only(left: 14, right: 6),
            child: Row(
              children: [
                item(tr.steps, '${p.effectiveSteps}', 2),
                item(tr.guidance, p.scale.toStringAsFixed(1), 2),
                item(tr.seed, p.seed?.toString() ?? tr.random, 3),
                item(tr.sampler, p.effectiveSampler.label, 4),
                const Icon(Icons.chevron_right, size: 20, color: Palette.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _panel() {
    final c = widget.controller;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: widget.maxPanelHeight),
      child: NaiCard(
        padding: const EdgeInsets.fromLTRB(14, 4, 4, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(tr.aiSettings, style: TextStyle(fontSize: 14, color: Palette.faint)),
                const Spacer(),
                FlatIconButton(
                  icon: Icons.restart_alt,
                  tooltip: tr.restoreDefaults,
                  onPressed: () => _confirmReset(context, c),
                ),
                FlatIconButton(
                  icon: Icons.keyboard_arrow_down,
                  tooltip: tr.collapse,
                  iconSize: 22,
                  onPressed: () => setState(() => _open = false),
                ),
              ],
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(right: 10, top: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    StepsSetting(controller: c),
                    const SizedBox(height: 14),
                    GuidanceSetting(controller: c),
                    const SizedBox(height: 14),
                    SeedSetting(controller: c),
                    const SizedBox(height: 10),
                    SamplerSetting(controller: c),
                    const SizedBox(height: 6),
                    InkWell(
                      borderRadius: BorderRadius.circular(4),
                      onTap: () => setState(() => _advanced = !_advanced),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            Flexible(child: Text(tr.advancedSettings, style: _titleStyle)),
                            const SizedBox(width: 4),
                            Icon(
                              _advanced ? Icons.keyboard_arrow_down : Icons.chevron_right,
                              size: 20,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_advanced) ...[
                      const SizedBox(height: 4),
                      CfgRescaleSetting(controller: c),
                      if (NoiseScheduleSetting.visible(c)) ...[
                        const SizedBox(height: 12),
                        NoiseScheduleSetting(controller: c),
                      ],
                      if (LegacyUcSetting.visible(c)) ...[
                        const SizedBox(height: 10),
                        LegacyUcSetting(controller: c),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _labeled(String label, Widget child) => Wrap(
  alignment: WrapAlignment.spaceBetween,
  crossAxisAlignment: WrapCrossAlignment.center,
  spacing: 8,
  runSpacing: 6,
  children: [
    Text(label, style: _titleStyle),
    child,
  ],
);

/// 布局元素「步数」。
class StepsSetting extends StatelessWidget {
  const StepsSetting({super.key, required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final p = c.params;
    return NumberSlider(
      label: context.l10n.steps,
      value: p.effectiveSteps.toDouble(),
      min: 1,
      max: 50,
      step: 1,
      onChanged: p.isMedium ? null : (v) => c.update((p) => p.steps = v.round()),
    );
  }
}

/// 布局元素「提示词引导」，V5 带 Variety+、Decrisp 开关。
class GuidanceSetting extends StatelessWidget {
  const GuidanceSetting({super.key, required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final p = c.params;
    final model = p.model;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NumberSlider(
          label: context.l10n.promptGuidance,
          value: p.scale,
          min: 1,
          max: 10,
          step: 0.1,
          onChanged: (v) => c.update((p) => p.scale = v),
          trailing: model.hasVarietyPlus || model.hasDecrisper
              ? Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    if (model.hasVarietyPlus)
                      _Toggle(
                        label: 'Variety+',
                        tooltip: context.l10n.varietyHint,
                        value: p.varietyPlus,
                        onTap: () => c.update((p) => p.varietyPlus = !p.varietyPlus),
                      ),
                    if (model.hasDecrisper)
                      _Toggle(
                        label: 'Decrisp',
                        tooltip: context.l10n.decrisperHint,
                        value: p.decrisper,
                        onTap: () => c.update((p) => p.decrisper = !p.decrisper),
                      ),
                  ],
                )
              : null,
        ),
        if (_scaleWarning(p) case final warning?)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(warning, style: const TextStyle(fontSize: 12, color: Palette.danger)),
          ),
      ],
    );
  }
}

/// 布局元素「种子」。
class SeedSetting extends StatelessWidget {
  const SeedSetting({super.key, required this.controller, this.compact = false});

  final GenerateController controller;

  /// 放在行里时只有标签和输入框，不撑开。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final field = _SeedField(
      key: ValueKey('seed-${controller.paramsVersion}'),
      controller: controller,
    );
    if (compact) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.l10n.seed, style: _titleStyle),
          const SizedBox(height: 8),
          field,
        ],
      );
    }
    return _labeled(context.l10n.seed, field);
  }
}

/// 布局元素「采样器」，支持的模型下面还有 SMEA / DYN。
class SamplerSetting extends StatelessWidget {
  const SamplerSetting({super.key, required this.controller, this.compact = false});

  final GenerateController controller;

  /// 和种子并排放在行里时：标签在上，下拉框在下占满宽度。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final p = c.params;
    final model = p.model;
    final ddim = p.effectiveSampler == Sampler.ddim;
    final dropdown = NaiDropdown<Sampler>(
      value: p.effectiveSampler,
      items: samplersFor(model),
      itemLabel: (s) => s.label,
      enabled: !p.isMedium,
      height: 40,
      radius: 8,
      expand: true,
      onSelected: c.setSampler,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (compact)
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(context.l10n.sampler, style: _titleStyle),
                ),
              )
            else
              Text(context.l10n.sampler, style: _titleStyle),
            if (model.hasSmea) ...[
              const SizedBox(width: 8),
              _Toggle(
                label: context.l10n.automatic,
                tooltip: context.l10n.autoSmeaHint,
                value: p.autoSmea,
                onTap: () => c.update((p) => p.autoSmea = !p.autoSmea),
              ),
            ],
            if (!compact) ...[
              const SizedBox(width: 8),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 187),
                    child: dropdown,
                  ),
                ),
              ),
            ],
          ],
        ),
        if (compact) ...[const SizedBox(height: 8), dropdown],
        if (model.hasSmea)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 10,
              runSpacing: 4,
              children: [
                Tooltip(
                  message: ddim ? context.l10n.ddimNoSmea : context.l10n.smeaHint,
                  child: Opacity(
                    opacity: ddim || p.autoSmea ? 0.5 : 1,
                    child: CheckRow(
                      label: 'SMEA',
                      value: p.effectiveSmea,
                      onChanged: ddim
                          ? null
                          : (v) => c.update(
                              (p) => p
                                ..smea = v
                                ..autoSmea = false,
                            ),
                    ),
                  ),
                ),
                if (p.effectiveSmea)
                  Tooltip(
                    message: context.l10n.dynHint,
                    child: CheckRow(
                      label: 'DYN',
                      value: p.smeaDyn,
                      onChanged: (v) => c.update((p) => p.smeaDyn = v),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// 布局元素「引导重缩放」。
class CfgRescaleSetting extends StatelessWidget {
  const CfgRescaleSetting({super.key, required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final p = c.params;
    return NumberSlider(
      label: context.l10n.guidanceRescale,
      value: p.effectiveCfgRescale,
      min: 0,
      max: 1,
      step: 0.02,
      onChanged: p.isMedium ? null : (v) => c.update((p) => p.cfgRescale = v),
    );
  }
}

/// 布局元素「噪声调度」：官网 V5 固定用 Karras 不显示，DDIM 也没有。
class NoiseScheduleSetting extends StatelessWidget {
  const NoiseScheduleSetting({super.key, required this.controller});

  final GenerateController controller;

  static bool visible(GenerateController c) =>
      !c.params.model.isV5 && c.params.effectiveSampler != Sampler.ddim;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final p = c.params;
    if (!visible(c)) return const SizedBox.shrink();
    return _labeled(
      context.l10n.noiseSchedule,
      SizedBox(
        width: 187,
        child: NaiDropdown<NoiseSchedule>(
          value: p.effectiveNoiseSchedule,
          items: noiseSchedulesFor(p.model),
          itemLabel: (n) => n.label,
          height: 40,
          radius: 8,
          expand: true,
          onSelected: (n) => c.update((p) => p.noiseSchedule = n),
        ),
      ),
    );
  }
}

/// 布局元素「旧版负面提示词」（只有 V3 有）。
class LegacyUcSetting extends StatelessWidget {
  const LegacyUcSetting({super.key, required this.controller});

  final GenerateController controller;

  static bool visible(GenerateController c) => c.params.model.hasLegacyUc;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    if (!visible(c)) return const SizedBox.shrink();
    return CheckRow(
      label: context.l10n.legacyPromptWarning,
      value: c.params.legacyUc,
      onChanged: (v) => c.update((p) => p.legacyUc = v),
    );
  }
}

/// 布局元素「AI 设置恢复默认」：一般放在分组标题栏里。
class AiSettingsResetButton extends StatelessWidget {
  const AiSettingsResetButton({super.key, required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) => FlatIconButton(
    icon: Icons.restart_alt,
    tooltip: context.l10n.restoreDefaults,
    onPressed: () => _confirmReset(context, controller),
  );
}

/// AI 设置折起来时显示的摘要（布局里分组的 summaryRows 用）。折着也能改：
/// 数字直接在摘要里改，采样器、噪声调度点了弹出选择，种子旁边的骰子改回每次随机。
SummaryItem? aiSettingSummary(String id, GenerateController c) {
  final p = c.params;
  return switch (id) {
    'steps' => SummaryItem(
      tr.steps,
      '${p.effectiveSteps}',
      field: _InlineNumber(
        text: '${p.effectiveSteps}',
        enabled: !p.isMedium,
        apply: (t) {
          final v = int.tryParse(t);
          if (v != null) c.update((p) => p.steps = v.clamp(1, 50));
        },
      ),
    ),
    'guidance' => SummaryItem(
      tr.guidance,
      p.scale.toStringAsFixed(1),
      field: _InlineNumber(
        text: p.scale.toStringAsFixed(1),
        decimal: true,
        apply: (t) {
          final v = double.tryParse(t);
          if (v != null && v.isFinite) {
            c.update((p) => p.scale = ((v * 10).round() / 10).clamp(1.0, 10.0));
          }
        },
      ),
    ),
    'seed' => SummaryItem(
      tr.seed,
      p.seed?.toString() ?? tr.random,
      field: _InlineNumber(
        text: p.seed?.toString() ?? '',
        hint: tr.random,
        apply: (t) => c.update((p) => p.seed = int.tryParse(t)),
      ),
      action: p.seed == null
          ? null
          : Tooltip(
              message: tr.randomEachTime,
              child: InkResponse(
                radius: 12,
                onTap: c.clearSeed,
                child: const Icon(Icons.casino_outlined, size: 15, color: Palette.muted),
              ),
            ),
    ),
    'sampler' => SummaryItem(
      tr.sampler,
      p.effectiveSampler.label,
      onTap: p.isMedium
          ? null
          : (context) => _pick(
              context,
              samplersFor(p.model),
              p.effectiveSampler,
              (s) => s.label,
              c.setSampler,
            ),
    ),
    'cfg-rescale' => SummaryItem(
      tr.rescale,
      p.effectiveCfgRescale.toStringAsFixed(2),
      field: _InlineNumber(
        text: p.effectiveCfgRescale.toStringAsFixed(2),
        decimal: true,
        enabled: !p.isMedium,
        apply: (t) {
          final v = double.tryParse(t);
          if (v != null && v.isFinite) {
            c.update((p) => p.cfgRescale = ((v / 0.02).round() * 0.02).clamp(0.0, 1.0));
          }
        },
      ),
    ),
    'noise-schedule' =>
      NoiseScheduleSetting.visible(c)
          ? SummaryItem(
              tr.noiseSchedule,
              p.effectiveNoiseSchedule.label,
              onTap: (context) => _pick(
                context,
                noiseSchedulesFor(p.model),
                p.effectiveNoiseSchedule,
                (n) => n.label,
                (n) => c.update((p) => p.noiseSchedule = n),
              ),
            )
          : null,
    'legacy-uc' =>
      LegacyUcSetting.visible(c)
          ? SummaryItem(
              tr.legacy,
              p.legacyUc ? tr.on : tr.off,
              onTap: (_) => c.update((p) => p.legacyUc = !p.legacyUc),
            )
          : null,
    _ => null,
  };
}

/// 摘要那一行在左栏最底下，选择菜单从 [context]（摘要里的那一项）上方往上展开：
/// 菜单底边贴着卡片，和这一项左对齐。
Future<void> _pick<T>(
  BuildContext context,
  List<T> items,
  T value,
  String Function(T item) label,
  ValueChanged<T> onSelected,
) async {
  final box = context.findRenderObject()! as RenderBox;
  final overlay = Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
  final anchor = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
  final picked = await showUpwardMenu<T>(
    context,
    anchor: anchor,
    items: items,
    value: value,
    label: label,
  );
  if (picked != null) onSelected(picked);
}

/// 摘要里直接能改的数字。平时是文字（放不下时省略），点一下变成输入框并全选；
/// 边打边生效（打到一半不成数时不动），按回车或点别处后变回文字，显示整理过的值。
class _InlineNumber extends StatefulWidget {
  const _InlineNumber({
    required this.text,
    required this.apply,
    this.hint,
    this.decimal = false,
    this.enabled = true,
  });

  /// 现在的值（整理过的写法）。
  final String text;
  final ValueChanged<String> apply;

  /// 值为空时显示的字（种子的「随机」）。
  final String? hint;
  final bool decimal;
  final bool enabled;

  @override
  State<_InlineNumber> createState() => _InlineNumberState();
}

class _InlineNumberState extends State<_InlineNumber> {
  static const _style = TextStyle(fontSize: 15, fontWeight: FontWeight.w700);

  final _text = TextEditingController();
  final _focus = FocusNode();
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _editing) setState(() => _editing = false);
    });
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _edit() {
    _text.value = TextEditingValue(
      text: widget.text,
      selection: TextSelection(baseOffset: 0, extentOffset: widget.text.length),
    );
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editing) _focus.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_editing) {
      final empty = widget.text.isEmpty;
      final label = Text(
        empty ? (widget.hint ?? '') : widget.text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: _style,
      );
      if (!widget.enabled) return label;
      return MouseRegion(
        cursor: SystemMouseCursors.text,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _edit,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.only(bottom: 2),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: Palette.border)),
            ),
            child: label,
          ),
        ),
      );
    }
    return TextField(
      controller: _text,
      focusNode: _focus,
      keyboardType: TextInputType.numberWithOptions(decimal: widget.decimal),
      inputFormatters: [
        widget.decimal
            ? FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
            : FilteringTextInputFormatter.digitsOnly,
      ],
      style: _style,
      decoration: InputDecoration(
        isDense: true,
        filled: false,
        hintText: widget.hint,
        hintStyle: _style.copyWith(color: Palette.faint),
        contentPadding: const EdgeInsets.only(bottom: 1),
        border: const UnderlineInputBorder(
          borderSide: BorderSide(color: Palette.accent, width: 1.5),
        ),
        enabledBorder: const UnderlineInputBorder(
          borderSide: BorderSide(color: Palette.accent, width: 1.5),
        ),
        focusedBorder: const UnderlineInputBorder(
          borderSide: BorderSide(color: Palette.accent, width: 1.5),
        ),
      ),
      onChanged: widget.apply,
      onSubmitted: (_) => _focus.unfocus(),
      onTapOutside: (_) => _focus.unfocus(),
    );
  }
}

/// 官网：V3、V4 的引导超出推荐范围时提醒。
String? _scaleWarning(GenerationParams p) {
  final range = p.model.recommendedScale;
  if (range == null) return null;
  if (p.scale > range.$2) return tr.guidanceTooHigh;
  if (p.scale < range.$1) return tr.guidanceTooLow;
  return null;
}

/// 提示词引导和采样器旁边的小开关（Variety+、Decrisp、自动），打开时带勾。
class _Toggle extends StatelessWidget {
  const _Toggle({
    required this.label,
    required this.tooltip,
    required this.value,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final bool value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SmallChip(
    label: label,
    leading: value ? Icons.check : Icons.close,
    active: value,
    tooltip: tooltip,
    onTap: onTap,
  );
}

/// 种子输入框，留空就每次随机；右边的骰子改回随机。
class _SeedField extends StatefulWidget {
  const _SeedField({super.key, required this.controller});

  final GenerateController controller;

  @override
  State<_SeedField> createState() => _SeedFieldState();
}

class _SeedFieldState extends State<_SeedField> {
  late final _text = TextEditingController(text: widget.controller.params.seed?.toString() ?? '');

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _set(String text) {
    widget.controller.params.seed = int.tryParse(text);
    widget.controller.edited();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 118,
          height: 36,
          child: TextField(
            controller: _text,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            decoration: InputDecoration(
              hintText: context.l10n.random,
              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            ),
            onChanged: _set,
          ),
        ),
        const SizedBox(width: 4),
        SquareButton(
          icon: Icons.casino_outlined,
          tooltip: context.l10n.randomEachTime,
          width: 32,
          height: 34,
          iconSize: 17,
          onPressed: _text.text.isEmpty
              ? null
              : () {
                  _text.clear();
                  _set('');
                },
        ),
      ],
    );
  }
}

/// 和官网一样，恢复默认前先问一句。
Future<void> _confirmReset(BuildContext context, GenerateController c) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      content: Text(tr.resetAiSettings),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text(tr.cancel)),
        FilledButton(onPressed: () => Navigator.of(context).pop(true), child: Text(tr.restore)),
      ],
    ),
  );
  if (ok == true) c.resetAiSettings();
}

import 'package:material_ui/material_ui.dart';

import '../../api/generation.dart';
import '../../app/palette.dart';
import '../../core/token_counter.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
import 'prompt_chunks_dialog.dart';
import 'prompt_field.dart';
import 'widgets.dart';

/// 只在悬浮预览里把同一标签内的空格换成不换行空格，让换行优先落在逗号后。
String _presetTooltip(String tags) =>
    tags.split(', ').map((tag) => tag.replaceAll(' ', '\u00a0')).join(', ');

/// 提示词框，照官网有两种摆法：
/// - 拆开（默认）：上面「提示词」，下面「负面提示词」，负面那一栏右上角可以合并回去；
/// - 合并：标题行是「提示词 | 负面提示词」两个标签，负面标签上可以再拆开。
/// Medium 档不能写负面提示词，负面那部分整个不显示。
class PromptBox extends StatefulWidget {
  const PromptBox({
    super.key,
    required this.controller,
    this.minLines,
    this.maxLines,
    this.fill = false,
    this.disableUcDetach = false,
  });

  final GenerateController controller;

  /// 布局里这个元素的选项（官网 minLines / maxLines / fill / disableUcDetach）：
  /// 给了行数时提示词和负面提示词都用它；[fill] 时撑满给的高度；
  /// [disableUcDetach] 时负面提示词只能放在标签页里，不能拆开。
  final int? minLines;
  final int? maxLines;
  final bool fill;
  final bool disableUcDetach;

  @override
  State<PromptBox> createState() => _PromptBoxState();
}

class _PromptBoxState extends State<PromptBox> {
  GenerationParams get _p => widget.controller.params;

  late final _prompt = PromptTextController(text: _p.prompt);
  late final _negative = PromptTextController(text: _p.negativePrompt);

  /// 合并时选中的是不是负面标签。
  bool _negativeTab = false;

  @override
  void dispose() {
    _prompt.dispose();
    _negative.dispose();
    super.dispose();
  }

  void _onPrompt(String text) {
    _p.prompt = text;
    widget.controller.edited();
  }

  void _onNegative(String text) {
    _p.negativePrompt = text;
    widget.controller.edited();
  }

  void _setDetached(bool detached) {
    setState(() => _negativeTab = false);
    widget.controller.settings.negativeDetached = detached;
    widget.controller.settingsChanged();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final hasNegative = !_p.isMedium;
    final detached = c.settings.negativeDetached && !widget.disableUcDetach;
    final title = _p.characters.isEmpty ? context.l10n.prompt : context.l10n.basePrompt;
    final chunks = FlatIconButton(
      icon: Icons.crop_free,
      tooltip: context.l10n.promptChunks,
      size: 30,
      onPressed: () => showPromptChunksDialog(context, c),
    );

    final List<Widget> children;
    if (detached) {
      children = [
        _Header(title: _Title(title), actions: [chunks]),
        _promptBody(),
        if (hasNegative) ...[
          const Divider(height: 0.8, thickness: 0.8),
          _Header(
            title: _Title(context.l10n.negativePrompt),
            actions: [
              _DockIcon(tooltip: context.l10n.mergeNegative, onPressed: () => _setDetached(false)),
              const SizedBox(width: 7),
            ],
          ),
          _negativeBody(),
        ],
      ];
      if (widget.fill) {
        children[1] = Expanded(flex: 3, child: children[1]);
        if (hasNegative) children[children.length - 1] = Expanded(flex: 2, child: children.last);
      }
    } else {
      final negativeOpen = hasNegative && _negativeTab;
      children = [
        _Header(
          title: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _Tab(
                title,
                selected: !negativeOpen,
                onTap: () => setState(() => _negativeTab = false),
              ),
              if (hasNegative) ...[
                const SizedBox(width: 8),
                _Tab(
                  context.l10n.negativePrompt,
                  selected: negativeOpen,
                  onTap: () => setState(() => _negativeTab = true),
                  trailing: negativeOpen && !widget.disableUcDetach
                      ? _DockIcon(
                          tooltip: context.l10n.detachNegative,
                          onPressed: () => _setDetached(true),
                        )
                      : null,
                ),
              ],
            ],
          ),
          actions: [chunks],
        ),
        if (widget.fill)
          Expanded(child: negativeOpen ? _negativeBody() : _promptBody())
        else if (negativeOpen)
          _negativeBody()
        else
          _promptBody(),
      ];
    }

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Palette.inset,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Palette.border, width: 0.8),
      ),
      child: Column(
        mainAxisSize: widget.fill ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  Widget _promptBody() {
    final p = _p;
    final c = widget.controller;
    final qualities = p.model.hasLightQuality
        ? QualityPreset.values
        : const [QualityPreset.standard, QualityPreset.none];
    return _Body(
      field: PromptField(
        key: const ValueKey('prompt-field'),
        controller: _prompt,
        generator: c,
        minLines: widget.minLines ?? 4,
        maxLines: widget.fill ? null : widget.maxLines ?? 12,
        expands: widget.fill,
        onChanged: _onPrompt,
      ),
      footer: [
        if (p.model.hasTransparentBackground)
          SmallChip(
            label: tr.transparentBackground,
            leading: p.transparentBackground ? Icons.check : Icons.close,
            active: p.transparentBackground,
            onTap: () => c.update((p) => p.transparentBackground = !p.transparentBackground),
          ),
        ChipDropdown<QualityPreset>(
          label: tr.qualityTags,
          value: p.effectiveQuality,
          items: qualities,
          itemLabel: (q) => p.model.hasLightQuality
              ? q.label
              : q == QualityPreset.none
              ? tr.offOption
              : tr.enabled,
          tooltip: _presetTooltip(qualityTagsFor(p.model, p.effectiveQuality)),
          onSelected: (q) => c.update((p) => p.quality = q),
        ),
      ],
      text: _prompt,
      controller: c,
      meter: (u) => u.promptMeter,
      fill: widget.fill,
    );
  }

  Widget _negativeBody() {
    final p = _p;
    final c = widget.controller;
    return _Body(
      field: PromptField(
        key: const ValueKey('negative-field'),
        controller: _negative,
        generator: c,
        minLines: widget.minLines ?? 3,
        maxLines: widget.fill ? null : widget.maxLines ?? 10,
        expands: widget.fill,
        onChanged: _onNegative,
      ),
      footer: [
        ChipDropdown<UcPreset>(
          label: tr.negativePreset,
          value: p.effectiveUcPreset,
          items: ucPresetsFor(p.model),
          itemLabel: (u) => u.label,
          tooltip: _presetTooltip(ucPresetText(p.model, p.effectiveUcPreset)),
          onSelected: (u) => c.update((p) => p.ucPreset = u),
        ),
      ],
      text: _negative,
      controller: c,
      meter: (u) => u.negativeMeter,
      fill: widget.fill,
    );
  }
}

/// 一栏的内容：输入框，下面一行小标签，最下面是长度条。
class _Body extends StatelessWidget {
  const _Body({
    required this.field,
    required this.footer,
    required this.text,
    required this.controller,
    required this.meter,
    this.fill = false,
  });

  final bool fill;
  final Widget field;
  final List<Widget> footer;
  final TextEditingController text;
  final GenerateController controller;
  final TokenMeter Function(TokenUsage usage) meter;

  @override
  Widget build(BuildContext context) {
    final tooltip = TooltipTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(13, 0, 13, 12),
      child: Column(
        mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (fill) Expanded(child: field) else field,
          const SizedBox(height: 6),
          TooltipTheme(
            data: tooltip.copyWith(
              constraints: const BoxConstraints(maxWidth: 380),
              margin: const EdgeInsets.symmetric(horizontal: 10),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              textAlign: TextAlign.start,
              textStyle: tooltip.textStyle?.copyWith(height: 1.5),
            ),
            child: Wrap(
              alignment: footer.length > 1 ? WrapAlignment.spaceBetween : WrapAlignment.end,
              spacing: 4,
              runSpacing: 4,
              children: footer,
            ),
          ),
          const SizedBox(height: 10),
          ListenableBuilder(
            listenable: Listenable.merge([text, controller.tokenTick, TokenCounter.instance]),
            builder: (_, _) => TokenMeterBar(meter: meter(controller.tokenUsage)),
          ),
        ],
      ),
    );
  }
}

/// 每一栏的标题行：左边标题（或标签），右边几个小图标。
class _Header extends StatelessWidget {
  const _Header({required this.title, required this.actions});

  final Widget title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: Padding(
        padding: const EdgeInsets.only(left: 13, right: 6),
        child: Row(
          children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: title,
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);

  final String text;

  @override
  Widget build(BuildContext context) =>
      Text(text, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600));
}

/// 合并时标题行上的标签：选中的有底色，没选中的半透明。
class _Tab extends StatelessWidget {
  const _Tab(this.text, {required this.selected, this.onTap, this.trailing});

  final String text;
  final bool selected;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: selected ? 1 : 0.5,
      child: Material(
        color: selected ? Palette.raised : Colors.transparent,
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: selected ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(text, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                if (trailing != null) ...[const SizedBox(width: 10), trailing!],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 拆开 / 合并负面提示词的小图标。
class _DockIcon extends StatelessWidget {
  const _DockIcon({required this.tooltip, required this.onPressed});

  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(3),
        onTap: onPressed,
        child: const Padding(
          padding: EdgeInsets.all(1),
          child: Icon(Icons.splitscreen_outlined, size: 17),
        ),
      ),
    );
  }
}

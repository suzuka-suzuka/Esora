import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../l10n/language.dart';
import 'generation_shortcuts.dart';
import 'token_usage.dart';

/// 官网左栏里的卡片：面板底色、细边框、8 像素圆角。
class NaiCard extends StatelessWidget {
  const NaiCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(12),
    this.color,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color ?? Palette.panel,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Palette.border, width: 0.8),
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

/// 对话框里用的圆角底。
class PanelBox extends StatelessWidget {
  const PanelBox({super.key, required this.child, this.padding = const EdgeInsets.all(8)});

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) =>
      NaiCard(padding: padding, color: Palette.inset, child: child);
}

/// 「参考图」「图片设置」这样的小节标题：小号、半透明。
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 6),
      child: Text(text, style: TextStyle(fontSize: 14, color: Palette.faint)),
    );
  }
}

/// 官网那种方块按钮：44 × 40，按钮色底，图标居中。
class SquareButton extends StatelessWidget {
  const SquareButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.width = 44,
    this.height = 40,
    this.iconSize = 18,
    this.color,
    this.selected = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double width;
  final double height;
  final double iconSize;
  final Color? color;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final button = Opacity(
      opacity: enabled ? 1 : 0.4,
      child: Material(
        color: selected ? Palette.accent : color ?? Palette.raised,
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: onPressed,
          child: SizedBox(
            width: width,
            height: height,
            child: Icon(icon, size: iconSize, color: selected ? Palette.onGold : Palette.text),
          ),
        ),
      ),
    );
    return tooltip.isEmpty ? button : Tooltip(message: tooltip, child: button);
  }
}

/// 没有底色的小图标按钮（卡片标题栏、图片工具栏里用）。
class FlatIconButton extends StatelessWidget {
  const FlatIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.size = 32,
    this.iconSize = 18,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;
  final double iconSize;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: onPressed,
        child: SizedBox(
          width: size,
          height: size,
          child: Icon(
            icon,
            size: iconSize,
            color: (color ?? Palette.text).withValues(alpha: enabled ? 1 : 0.3),
          ),
        ),
      ),
    );
  }
}

/// 下拉框：按钮色底，文字加粗，右边一个向下的箭头，点开是菜单。
class NaiDropdown<T> extends StatelessWidget {
  const NaiDropdown({
    super.key,
    required this.value,
    required this.items,
    required this.itemLabel,
    required this.onSelected,
    this.enabled = true,
    this.icon,
    this.height = 28,
    this.radius = 4,
    this.fontSize = 14,
    this.expand = false,
    this.tooltip,
  });

  final T value;
  final List<T> items;
  final String Function(T item) itemLabel;
  final ValueChanged<T> onSelected;
  final bool enabled;
  final IconData? icon;
  final double height;
  final double radius;
  final double fontSize;

  /// 撑满可用宽度（文字靠左、箭头靠右）。
  final bool expand;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final label = Text(
      itemLabel(value),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600),
    );
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: PopupMenuButton<T>(
        enabled: enabled,
        tooltip: tooltip ?? '',
        initialValue: value,
        onSelected: onSelected,
        position: PopupMenuPosition.under,
        itemBuilder: (_) => [
          for (final item in items)
            PopupMenuItem(
              value: item,
              height: 36,
              child: Builder(
                builder: (_) => Text(
                  itemLabel(item),
                  style: TextStyle(color: item == value ? Palette.accent : Palette.text),
                ),
              ),
            ),
        ],
        child: Container(
          height: height,
          padding: const EdgeInsets.only(left: 10, right: 4),
          decoration: BoxDecoration(
            color: Palette.raised,
            borderRadius: BorderRadius.circular(radius),
          ),
          child: Row(
            mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
            children: [
              if (icon != null) ...[Icon(icon, size: 14), const SizedBox(width: 6)],
              if (expand) Expanded(child: label) else Flexible(child: label),
              const SizedBox(width: 2),
              const Icon(Icons.keyboard_arrow_down, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

/// 带边框的「标签 + 控件」小框，比如「模型 [V5 Full ⌄]」。
class LabeledBox extends StatelessWidget {
  const LabeledBox({super.key, required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 36,
      padding: const EdgeInsets.only(left: 12, right: 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Palette.border, width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: const TextStyle(fontSize: 15)),
          const SizedBox(width: 8),
          Flexible(child: child),
        ],
      ),
    );
  }
}

/// 提示词框底部的小圆角标签，比如「× 透明背景」「质量词：标准 ⌄」。
class SmallChip extends StatelessWidget {
  const SmallChip({
    super.key,
    required this.label,
    this.leading,
    this.trailing,
    this.onTap,
    this.active = false,
    this.tooltip,
  });

  final String label;
  final IconData? leading;
  final IconData? trailing;
  final VoidCallback? onTap;
  final bool active;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final chip = Material(
      color: active ? Palette.raised : Palette.panel,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(leading == null ? 10 : 8, 3, trailing == null ? 10 : 4, 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (leading != null) ...[
                Icon(leading, size: 12, color: active ? Palette.accent : Palette.muted),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: active ? Palette.accent : Palette.muted,
                  ),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 2),
                Icon(trailing, size: 16, color: Palette.muted),
              ],
            ],
          ),
        ),
      ),
    );
    return tooltip == null ? chip : Tooltip(message: tooltip!, child: chip);
  }
}

/// 小圆角标签样式的下拉。
class ChipDropdown<T> extends StatelessWidget {
  const ChipDropdown({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    required this.itemLabel,
    required this.onSelected,
    this.enabled = true,
    this.tooltip,
  });

  final String label;
  final T value;
  final List<T> items;
  final String Function(T item) itemLabel;
  final ValueChanged<T> onSelected;
  final bool enabled;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: PopupMenuButton<T>(
        enabled: enabled,
        tooltip: tooltip ?? '',
        initialValue: value,
        onSelected: onSelected,
        position: PopupMenuPosition.under,
        itemBuilder: (_) => [
          for (final item in items)
            PopupMenuItem(
              value: item,
              height: 34,
              child: Builder(
                builder: (_) => Text(
                  itemLabel(item),
                  style: TextStyle(
                    fontSize: 13,
                    color: item == value ? Palette.accent : Palette.text,
                  ),
                ),
              ),
            ),
        ],
        child: IgnorePointer(
          child: SmallChip(
            label: context.l10n.labelValue(label, itemLabel(value)),
            trailing: Icons.keyboard_arrow_down,
          ),
        ),
      ),
    );
  }
}

/// 分段选择：外面一个带边框的框，选中的那段用按钮色底。
class Segmented<T> extends StatelessWidget {
  const Segmented({
    super.key,
    required this.values,
    required this.selected,
    required this.onChanged,
    this.label,
    this.icon,
    this.tooltip,
    this.enabled,
    this.height = 40,
  });

  final List<T> values;
  final T? selected;
  final ValueChanged<T> onChanged;
  final String Function(T value)? label;
  final IconData Function(T value)? icon;
  final String Function(T value)? tooltip;
  final bool Function(T value)? enabled;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Palette.panel,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Palette.border, width: 0.8),
      ),
      child: Row(children: [for (final v in values) Expanded(child: _segment(v))]),
    );
  }

  Widget _segment(T v) {
    final on = v == selected;
    final ok = enabled?.call(v) ?? true;
    Widget child = icon != null
        ? Icon(icon!(v), size: 18, color: on ? Palette.text : Palette.muted)
        : Text(
            label!(v),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: on ? Palette.text : Palette.muted,
            ),
          );
    child = Opacity(
      opacity: ok ? 1 : 0.35,
      child: Material(
        color: on ? Palette.raised : Colors.transparent,
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: ok && !on ? () => onChanged(v) : null,
          child: Center(child: child),
        ),
      ),
    );
    final tip = tooltip?.call(v);
    return tip == null ? child : Tooltip(message: tip, child: child);
  }
}

/// 数字小框：深色底、细边框，输完（回车或离开）才生效。
class NumberBox extends StatefulWidget {
  const NumberBox({
    super.key,
    required this.value,
    required this.format,
    required this.parse,
    required this.onCommit,
    this.width = 56,
    this.height = 28,
    this.enabled = true,
    this.decimal = false,
    this.negative = false,
    this.bare = false,
    this.fontSize = 15,
  });

  final num value;
  final String Function(num value) format;

  /// 把输入的文字变成合法的值；不合法时返回 null（恢复原值）。
  final num? Function(String text) parse;
  final ValueChanged<num> onCommit;
  final double width;
  final double height;
  final bool enabled;
  final bool decimal;

  /// 能不能输负数。
  final bool negative;

  /// 不要底色和边框（放在别的框里时用）。
  final bool bare;
  final double fontSize;

  @override
  State<NumberBox> createState() => _NumberBoxState();
}

class _NumberBoxState extends State<NumberBox> {
  late final _text = TextEditingController(text: widget.format(widget.value));
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _commit();
    });
  }

  @override
  void didUpdateWidget(NumberBox old) {
    super.didUpdateWidget(old);
    final shown = widget.format(widget.value);
    if (!_focus.hasFocus && _text.text != shown) _text.text = shown;
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _commit() {
    final parsed = widget.parse(_text.text.trim());
    _text.text = widget.format(parsed ?? widget.value);
    if (parsed != null && parsed != widget.value) widget.onCommit(parsed);
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: TextField(
        contextMenuBuilder: GenerationShortcuts.textMenu,
        controller: _text,
        focusNode: _focus,
        enabled: widget.enabled,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: widget.fontSize, fontWeight: FontWeight.w600),
        keyboardType: TextInputType.numberWithOptions(decimal: widget.decimal),
        inputFormatters: [
          FilteringTextInputFormatter.allow(
            RegExp('${widget.decimal ? r'[\d.' : r'[\d'}${widget.negative ? '-' : ''}]'),
          ),
        ],
        decoration: widget.bare
            ? const InputDecoration(
                filled: false,
                isDense: true,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 6),
              )
            : const InputDecoration(contentPadding: EdgeInsets.symmetric(vertical: 6)),
        onSubmitted: (_) => _commit(),
      ),
    );
  }
}

/// 「标题 / 数字框 —— 滑块」，官网 AI 设置里的步数、引导那种。
class NumberSlider extends StatelessWidget {
  const NumberSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.onChanged,
    this.trailing,
    this.uncapped = false,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final double step;
  final ValueChanged<double>? onChanged;
  final Widget? trailing;

  /// 官网有的数值框可以手动输到滑条范围外（包括负数），滑条只是常用范围。
  final bool uncapped;

  int get _decimals => step >= 1 ? 0 : (step >= 0.1 ? 1 : 2);

  double _snap(double v) {
    final snapped = ((v - min) / step).round() * step + min;
    final f = pow(10, _decimals);
    return ((snapped * f).round() / f).clamp(min, max);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          runSpacing: 4,
          children: [
            Text(label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            ?trailing,
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            NumberBox(
              value: value,
              enabled: enabled,
              decimal: step < 1,
              negative: uncapped,
              format: (v) => v.toStringAsFixed(_decimals),
              parse: (t) {
                final v = double.tryParse(t);
                if (v == null || !v.isFinite) return null;
                if (!uncapped) return _snap(v);
                final f = pow(10, _decimals);
                return (v * f).round() / f;
              },
              onCommit: (v) => onChanged?.call(v.toDouble()),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Slider(
                value: value.clamp(min, max),
                min: min,
                max: max,
                divisions: ((max - min) / step).round(),
                onChanged: onChanged == null ? null : (v) => onChanged!(_snap(v)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 提示词框底下的词元条（照官网）：亮的一段是这个框用的，暗的一段是共用上限的其他框
/// 用的，加起来超了上限就变成警告色。V3 用「|」混合时每段一条。
class TokenMeterBar extends StatelessWidget {
  const TokenMeterBar({super.key, required this.meter});

  final TokenMeter meter;

  @override
  Widget build(BuildContext context) {
    final m = meter;
    final about = m.estimated ? context.l10n.approximately : '';
    return Row(
      children: [
        for (final (i, count) in m.counts.indexed) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(
            child: Tooltip(
              message: m.linked
                  ? context.l10n.promptTokenTotal(about, count, about, m.total, m.limit)
                  : context.l10n.tokensUsed(about, count, m.limit),
              child: _TokenBarLine(own: count, others: m.others, limit: m.limit),
            ),
          ),
        ],
      ],
    );
  }
}

class _TokenBarLine extends StatelessWidget {
  const _TokenBarLine({required this.own, required this.others, required this.limit});

  final int own;
  final int others;
  final int limit;

  @override
  Widget build(BuildContext context) {
    final warn = own + others > limit;
    final color = warn ? Palette.warning : Palette.text;
    final otherPart = (others / limit).clamp(0.0, 1.0);
    final ownPart = (own / limit).clamp(0.0, 1.0 - otherPart);
    return Container(
      height: 4,
      decoration: BoxDecoration(color: Palette.panel, borderRadius: BorderRadius.circular(3)),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            SizedBox(
              width: box.maxWidth * otherPart,
              child: ColoredBox(color: color.withValues(alpha: 0.5)),
            ),
            Container(
              width: own == 0 && others == 0 ? box.maxWidth * 0.008 : box.maxWidth * ownPart,
              decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)),
            ),
          ],
        ),
      ),
    );
  }
}

/// 标签页式切换，比如角色卡里的「提示词 | 负面提示词」。
class TabToggle extends StatelessWidget {
  const TabToggle({super.key, required this.labels, required this.index, required this.onChanged});

  final List<String> labels;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      runSpacing: 4,
      children: [
        for (final (i, label) in labels.indexed)
          Material(
            color: i == index ? Palette.raised : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
            child: InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: () => onChanged(i),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: i == index ? Palette.text : Palette.faint,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 「标签 —— 滑块 —— 数值」一行，对话框里用。[onChanged] 为空时禁用。
class SliderRow extends StatelessWidget {
  const SliderRow({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.display,
    required this.onChanged,
    this.divisions,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String display;
  final ValueChanged<double>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 72, child: Text(label, style: const TextStyle(fontSize: 14))),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(
            display,
            textAlign: TextAlign.end,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: onChanged == null ? Palette.faint : null,
            ),
          ),
        ),
      ],
    );
  }
}

/// 设置项前面的小标题。
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key, this.width = 72});

  final String text;
  final double? width;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Text(text, style: const TextStyle(fontSize: 14)),
    );
  }
}

/// 灰色小字。
class HintText extends StatelessWidget {
  const HintText(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Text(text, style: TextStyle(fontSize: 12, color: color ?? Palette.muted));
  }
}

/// 点数图标后面跟个数，比如生成按钮右边的「26 ✿」。
class AnlasAmount extends StatelessWidget {
  const AnlasAmount(this.amount, {super.key, this.color, this.size = 15});

  final String amount;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          amount,
          style: TextStyle(
            fontSize: size,
            fontWeight: FontWeight.w600,
            color: color ?? Palette.price,
          ),
        ),
        const SizedBox(width: 3),
        Icon(Icons.spa, size: size - 3, color: color ?? Palette.price),
      ],
    );
  }
}

/// 参考图卡片的标题行：左边图标（或缩略图）、标题和一行小字，右边几个方块按钮。
class CardHeader extends StatelessWidget {
  const CardHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.leading,
    this.actions = const [],
    this.count,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final Widget? leading;
  final List<Widget> actions;

  /// 标题后面的小号计数，比如官网 Vibe 卡片的「(3)」。
  final Widget? count;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final stackActions =
            actions.length >= 3 &&
            (constraints.maxWidth < 358 ||
                MediaQuery.textScalerOf(context).scale(16) > 19 && constraints.maxWidth < 430);
        final heading = ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 42),
          child: Row(
            children: [
              if (leading != null)
                leading!
              else if (icon != null)
                Padding(padding: const EdgeInsets.only(left: 2), child: Icon(icon, size: 20)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                          ),
                        ),
                        if (count != null) ...[const SizedBox(width: 6), count!],
                      ],
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: Palette.muted),
                      ),
                  ],
                ),
              ),
              if (!stackActions)
                for (final (i, a) in actions.indexed) ...[if (i > 0) const SizedBox(width: 6), a],
            ],
          ),
        );
        if (!stackActions) return heading;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            heading,
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              children: actions,
            ),
          ],
        );
      },
    );
  }
}

/// 卡片里的小勾选框加文字。
class CheckRow extends StatelessWidget {
  const CheckRow({super.key, required this.label, required this.value, required this.onChanged});

  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(4),
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 28,
              height: 28,
              child: Checkbox(
                value: value,
                onChanged: onChanged == null ? null : (v) => onChanged!(v ?? false),
              ),
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: onChanged == null ? Palette.faint : Palette.text,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 小号分段按钮，放在带标签的小框里，比如「档位 [节省 | 标准]」。
class MiniSegmented<T> extends StatelessWidget {
  const MiniSegmented({
    super.key,
    required this.values,
    required this.selected,
    required this.label,
    required this.onChanged,
    this.enabled,
  });

  final List<T> values;
  final T selected;
  final String Function(T value) label;
  final ValueChanged<T> onChanged;

  /// 哪些选项能点；不给就是都能点。
  final bool Function(T value)? enabled;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 28,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(color: Palette.panel, borderRadius: BorderRadius.circular(8)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, v) in values.indexed) ...[
            if (i > 0) const SizedBox(width: 2),
            Opacity(
              opacity: enabled?.call(v) ?? true ? 1 : 0.4,
              child: Material(
                color: v == selected ? Palette.raised : Colors.transparent,
                borderRadius: BorderRadius.circular(4),
                child: InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: v == selected || !(enabled?.call(v) ?? true) ? null : () => onChanged(v),
                  child: SizedBox(
                    width: 72,
                    height: 24,
                    child: Center(
                      child: Text(
                        label(v),
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 往上展开的选择菜单：底边贴着 [anchor]（全局坐标）的上沿再留 [gap]，左边对齐，
/// 打开时从下往上长出来。给放在页面最底下的控件用（Flutter 自带的弹出菜单总是从上往下长）。
/// 样式和 [NaiDropdown] 的菜单一样，当前项用强调色。点外面或按 Esc 关掉，返回 null。
Future<T?> showUpwardMenu<T>(
  BuildContext context, {
  required Rect anchor,
  required List<T> items,
  required T value,
  required String Function(T item) label,
  double gap = 10,
}) {
  return Navigator.of(
    context,
  ).push(_UpwardMenuRoute<T>(anchor: anchor, items: items, value: value, label: label, gap: gap));
}

class _UpwardMenuRoute<T> extends PopupRoute<T> {
  _UpwardMenuRoute({
    required this.anchor,
    required this.items,
    required this.value,
    required this.label,
    required this.gap,
  });

  final Rect anchor;
  final List<T> items;
  final T value;
  final String Function(T item) label;
  final double gap;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => tr.closeMenu;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 180);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondary) {
    return Builder(builder: (_) => _buildMenu(context, animation));
  }

  Widget _buildMenu(BuildContext context, Animation<double> animation) {
    final grow = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
    final list = SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: IntrinsicWidth(
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 112),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final item in items)
                InkWell(
                  onTap: () => Navigator.of(context).pop(item),
                  child: Container(
                    height: 36,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    alignment: Alignment.centerLeft,
                    child: Text(
                      label(item),
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 14,
                        color: item == value ? Palette.accent : Palette.text,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    return CustomSingleChildLayout(
      delegate: _UpwardMenuLayout(anchor: anchor, gap: gap),
      child: FadeTransition(
        opacity: grow,
        child: Material(
          color: Palette.raised,
          elevation: 8,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
          // 底边不动，高度从一小截长到全高：看起来是从下往上展开。
          child: AnimatedBuilder(
            animation: grow,
            builder: (context, child) => Align(
              alignment: Alignment.bottomLeft,
              widthFactor: 1,
              heightFactor: 0.25 + 0.75 * grow.value,
              child: child,
            ),
            child: list,
          ),
        ),
      ),
    );
  }
}

/// 把菜单摆在 [anchor] 上方：底边离它 [gap]，左边对齐，不出屏幕（四周留 8）。
class _UpwardMenuLayout extends SingleChildLayoutDelegate {
  _UpwardMenuLayout({required this.anchor, required this.gap});

  final Rect anchor;
  final double gap;

  static const _margin = 8.0;

  double get _bottom => anchor.top - gap;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints.loose(
    Size(max(0, constraints.maxWidth - _margin * 2), max(0, _bottom - _margin)),
  );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = anchor.left
        .clamp(_margin, max(_margin, size.width - _margin - childSize.width))
        .toDouble();
    return Offset(x, _bottom - childSize.height);
  }

  @override
  bool shouldRelayout(_UpwardMenuLayout old) => old.anchor != anchor || old.gap != gap;
}

/// 拖文件进窗口时盖在上面的提示。
class DropHint extends StatelessWidget {
  const DropHint({super.key});

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ColoredBox(
        color: Palette.background.withValues(alpha: 0.85),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 28),
            decoration: BoxDecoration(
              color: Palette.panel,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Palette.accent, width: 1.5),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.file_download_outlined, size: 36, color: Palette.accent),
                SizedBox(height: 10),
                Text(
                  context.l10n.dropToImport,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

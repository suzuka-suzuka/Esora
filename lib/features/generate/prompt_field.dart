import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart' show kDoubleTapTimeout, kPrimaryButton, kTouchSlop;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/nai_client.dart' show TagSuggestion;
import '../../app/palette.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
import 'generation_shortcuts.dart';

/// 带权重高亮的输入框控制器：`{}` 加强、`[]` 减弱、`1.5::文字::` 数字权重，
/// `||a|b||` 随机段和 `!macro:名字!` 片段也换个颜色。
class PromptTextController extends TextEditingController {
  PromptTextController({super.text});

  bool highlight = true;

  /// 认不认 `1.5::文字::` 数字权重（V3 不认）。
  bool numericWeights = true;

  /// 片段名字 → 颜色：`!macro:名字!` 按片段的颜色垫底色（官网片段显示成彩色小块）。
  Map<String, Color> chunkColors = const {};

  static final _numeric = RegExp(r'(-?\d+(?:\.\d+)?)::');

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    // 输入法正在组字时用默认样式，保留下划线。
    if (!highlight || (withComposing && value.isComposingRangeValid)) {
      return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    }
    final base = style ?? const TextStyle();
    final baseColor = base.color ?? Theme.of(context).colorScheme.onSurface;
    final marker = base.copyWith(color: baseColor.withValues(alpha: 0.45));
    final spans = <TextSpan>[];
    final buffer = StringBuffer();
    TextStyle? current;

    void push(String s, TextStyle st) {
      if (current != st && buffer.isNotEmpty) {
        spans.add(TextSpan(text: buffer.toString(), style: current));
        buffer.clear();
      }
      current = st;
      buffer.write(s);
    }

    TextStyle weighted(double w) {
      if (w == 1) return base;
      if (w < 0) return base.copyWith(color: Palette.current.weightNegative);
      final levels = (log(w) / log(1.05)).abs();
      final t = (0.3 + levels * 0.14).clamp(0.3, 1.0);
      return base.copyWith(
        color: Color.lerp(
          baseColor,
          w > 1 ? Palette.current.weightHigh : Palette.current.weightLow,
          t,
        ),
      );
    }

    final text = this.text;
    var curly = 0, square = 0;
    double? numeric;
    var i = 0;
    while (i < text.length) {
      if (numeric == null && numericWeights) {
        final m = _numeric.matchAsPrefix(text, i);
        if (m != null && (i == 0 || !RegExp(r'[\w.]').hasMatch(text[i - 1]))) {
          numeric = double.tryParse(m[1]!);
          push(m[0]!, marker);
          i += m[0]!.length;
          continue;
        }
      } else if (numeric != null && text.startsWith('::', i)) {
        numeric = null;
        push('::', marker);
        i += 2;
        continue;
      }
      if (text.startsWith('||', i)) {
        final end = text.indexOf('||', i + 2);
        if (end > 0) {
          push(text.substring(i, end + 2), base.copyWith(color: Palette.current.choice));
          i = end + 2;
          continue;
        }
      }
      if (text.startsWith('!macro:', i)) {
        final end = text.indexOf('!', i + 7);
        if (end > 0) {
          final color = chunkColors[text.substring(i + 7, end).trim()];
          push(
            text.substring(i, end + 1),
            color == null
                ? base.copyWith(color: Palette.current.macro)
                : base.copyWith(background: Paint()..color = color.withValues(alpha: 0.3)),
          );
          i = end + 1;
          continue;
        }
      }
      final ch = text[i];
      switch (ch) {
        case '{':
          curly++;
          push(ch, marker);
        case '}':
          curly = max(0, curly - 1);
          push(ch, marker);
        case '[':
          square++;
          push(ch, marker);
        case ']':
          square = max(0, square - 1);
          push(ch, marker);
        default:
          push(ch, weighted((numeric ?? 1) * pow(1.05, curly - square)));
      }
      i++;
    }
    if (buffer.isNotEmpty) spans.add(TextSpan(text: buffer.toString(), style: current));
    return TextSpan(style: base, children: spans);
  }
}

class _Suggestion {
  const _Suggestion(this.label, this.insert, {this.detail});

  final String label;
  final String insert;
  final String? detail;
}

/// 提示词输入框：权重高亮、标签补全，打 `@` 列出提示词片段，双击片段展开成内容。
class PromptField extends StatefulWidget {
  const PromptField({
    super.key,
    required this.controller,
    required this.generator,
    required this.onChanged,
    this.enabled = true,
    this.minLines = 2,
    this.maxLines = 8,
    this.expands = false,
    this.hintText,
    this.autofocus = false,
  });

  final PromptTextController controller;
  final GenerateController generator;
  final ValueChanged<String> onChanged;
  final bool enabled;
  final int minLines;

  /// 为空时不限行数。
  final int? maxLines;

  /// 撑满父级给的高度（布局里提示词的「填满」）。
  final bool expands;
  final String? hintText;
  final bool autofocus;

  @override
  State<PromptField> createState() => _PromptFieldState();
}

/// 最后一个拿到焦点的提示词框：在片段面板里点片段时插到这里（官网也是这样）。
_PromptFieldState? _lastFocused;

/// 把 `!macro:名字!` 插到最后用过的提示词框的光标处。没有用过的提示词框时返回 false。
bool insertChunkReference(String label) {
  final field = _lastFocused;
  if (field == null || !field.mounted || !field.widget.enabled) return false;
  field._insert('!macro:$label!');
  return true;
}

/// 片段颜色（`#RRGGBB`）转成 [Color]。
Color chunkColor(String hex) =>
    Color(0xFF000000 | (int.tryParse(hex.replaceFirst('#', ''), radix: 16) ?? 0x6B7280));

class _PromptFieldState extends State<PromptField> {
  late final _focus = FocusNode(onKeyEvent: _onKey);
  final _portal = OverlayPortalController();
  List<_Suggestion> _items = const [];
  int _index = 0;

  /// 用方向键挑过建议之后，回车才用来选中；否则回车照常换行。
  bool _navigated = false;
  Timer? _debounce;

  /// 正在补全的那一段：开始位置和光标位置。
  int _start = 0;
  int _end = 0;
  String _lastQuery = '';

  /// 正在把选中的建议写回输入框，这次改动不再查建议。
  bool _accepting = false;

  static const _delimiters = ',\n|{}[]:';

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onEdit);
    _focus.addListener(() {
      if (_focus.hasFocus) {
        _lastFocused = this;
        widget.generator.warmUpTags();
      } else {
        _hide();
      }
    });
  }

  @override
  void didUpdateWidget(PromptField old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onEdit);
      widget.controller.addListener(_onEdit);
      _hide();
    }
  }

  static final _reference = RegExp(r'!macro:([^!]+)!');

  /// 刚点过的片段引用，过了双击的间隔就不算了。
  TextRange? _tapped;
  Timer? _tapTimer;

  /// 这次按下是双击：抬手时展开这个引用。
  ({TextRange range, Offset position})? _double;

  EditableTextState? get _editable => _focus.context?.findAncestorStateOfType<EditableTextState>();

  /// 指针在哪个片段引用的字上面。只看最近的字位置的话，点行尾的空白也会算进来。
  TextRange? _referenceAt(Offset position) {
    final render = _editable?.renderEditable;
    if (render == null) return null;
    final local = render.globalToLocal(position);
    for (final m in _reference.allMatches(widget.controller.text)) {
      final boxes = render.getBoxesForSelection(
        TextSelection(baseOffset: m.start, extentOffset: m.end),
      );
      if (boxes.any((b) => b.toRect().contains(local))) {
        return widget.generator.settings.promptChunks.containsKey(m[1]!.trim())
            ? TextRange(start: m.start, end: m.end)
            : null;
      }
    }
    return null;
  }

  void _onPointerDown(PointerDownEvent event) {
    final range = widget.enabled && event.buttons == kPrimaryButton
        ? _referenceAt(event.position)
        : null;
    final again = range != null && range == _tapped;
    _tapTimer?.cancel();
    _tapped = null;
    _double = null;
    if (again) {
      _double = (range: range, position: event.position);
    } else if (range != null) {
      _tapped = range;
      _tapTimer = Timer(kDoubleTapTimeout, () => _tapped = null);
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    final hit = _double;
    _double = null;
    if (hit == null || (event.position - hit.position).distance > kTouchSlop) return;
    final text = widget.controller.text;
    // 输入框自己的双击选词先做完，再换文字。
    Timer.run(() {
      if (!mounted || widget.controller.text != text) return;
      _editable?.hideToolbar();
      _hide();
      _insert(widget.generator.expandChunkReference(hit.range.textInside(text)), hit.range);
    });
  }

  /// 在光标处插一段文字（没有光标时加在最后）；给了 [range] 就换掉那一段。
  void _insert(String insert, [TextRange? range]) {
    final c = widget.controller;
    final text = c.text;
    final sel = range ?? c.selection;
    final start = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
    final end = sel.isValid ? sel.end.clamp(0, text.length) : text.length;
    final next = text.replaceRange(start, end, insert);
    _accepting = true;
    try {
      c.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: start + insert.length),
      );
    } finally {
      _accepting = false;
    }
    widget.onChanged(next);
  }

  @override
  void dispose() {
    if (_lastFocused == this) _lastFocused = null;
    widget.controller.removeListener(_onEdit);
    _debounce?.cancel();
    _tapTimer?.cancel();
    _focus.dispose();
    super.dispose();
  }

  void _hide() {
    _debounce?.cancel();
    if (_items.isEmpty && !_portal.isShowing) return;
    _items = const [];
    if (_portal.isShowing) _portal.hide();
    if (mounted) setState(() {});
  }

  void _show(List<_Suggestion> items) {
    if (!mounted || !_focus.hasFocus) return;
    if (items.isEmpty) return _hide();
    setState(() {
      _items = items;
      _index = 0;
      _navigated = false;
    });
    if (!_portal.isShowing) _portal.show();
  }

  void _onEdit() {
    if (_accepting) return;
    final value = widget.controller.value;
    final caret = value.selection.baseOffset;
    if (!_focus.hasFocus ||
        !value.selection.isCollapsed ||
        caret < 0 ||
        value.isComposingRangeValid) {
      _hide();
      return;
    }
    final text = value.text;
    var start = caret;
    while (start > 0 && !_delimiters.contains(text[start - 1])) {
      start--;
    }
    while (start < caret && text[start] == ' ') {
      start++;
    }
    final query = text.substring(start, caret);
    if (query == _lastQuery && _items.isNotEmpty) return;
    _lastQuery = query;
    _start = start;
    _end = caret;
    _debounce?.cancel();

    final g = widget.generator;
    if (query.startsWith('@')) {
      final key = query.substring(1).toLowerCase();
      final names =
          g.settings.promptChunks.keys.where((n) => n.toLowerCase().contains(key)).toList()..sort();
      _show([
        for (final n in names.take(12))
          _Suggestion(n, '!macro:$n!', detail: _preview(g.settings.promptChunks[n]!)),
      ]);
      return;
    }
    final tag = query.trim();
    if (!g.settings.tagSuggestions || tag.length < 2 || RegExp(r'^-?[\d.]+$').hasMatch(tag)) {
      _hide();
      return;
    }
    // 先拿查过的结果顶上，联网的结果回来再换，打字快也能马上看到。
    final local = g.cachedTags(tag);
    if (local.isNotEmpty) {
      _showTags(local);
    } else if (_items.isNotEmpty) {
      final still = [
        for (final s in _items)
          if (!s.insert.startsWith('!macro:') &&
              filterTags([TagSuggestion(s.insert)], tag).isNotEmpty)
            s,
      ];
      if (still.isEmpty) {
        _hide();
      } else {
        _show(still);
      }
    }
    _debounce = Timer(const Duration(milliseconds: 150), () async {
      final tags = await g.suggestTags(tag);
      if (!mounted) return;
      // 结果回来时已经接着打了几个字：只要还是同一个词，就按现在打的字筛一遍再显示。
      final now = _lastQuery.trim();
      if (!now.toLowerCase().startsWith(tag.toLowerCase())) return;
      final shown = filterTags(tags, now);
      if (shown.isEmpty) {
        if (now == tag) _hide();
        return;
      }
      _showTags(shown);
    });
  }

  void _showTags(List<TagSuggestion> tags) => _show([
    for (final t in tags.take(10))
      _Suggestion(t.tag, t.tag, detail: t.count > 0 ? _count(t.count) : null),
  ]);

  static String _preview(String text) {
    final line = text.replaceAll('\n', ' ');
    return line.length > 40 ? '${line.substring(0, 40)}…' : line;
  }

  static String _count(int n) => n >= 10000
      ? tr.tagCountTenThousands(
          (n / (tr.localeName == 'en' ? 1000 : 10000)).toStringAsFixed(n >= 100000 ? 0 : 1),
        )
      : '$n';

  void _accept(_Suggestion s) {
    final c = widget.controller;
    final text = c.text;
    if (_end > text.length || _start > _end) return _hide();
    final after = text.substring(_end);
    final macro = s.insert.startsWith('!macro:');
    final tail = macro || after.trimLeft().startsWith(',') ? '' : ', ';
    final next = text.substring(0, _start) + s.insert + tail + after;
    final caret = _start + s.insert.length + tail.length;
    _lastQuery = '';
    _hide();
    _accepting = true;
    try {
      c.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: caret),
      );
    } finally {
      _accepting = false;
    }
    widget.onChanged(next);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (_items.isEmpty || event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() {
        _index = (_index + 1) % _items.length;
        _navigated = true;
      });
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(() {
        _index = (_index - 1 + _items.length) % _items.length;
        _navigated = true;
      });
      return KeyEventResult.handled;
    }
    final enter = key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;
    if (event is KeyDownEvent &&
        (key == LogicalKeyboardKey.tab || (enter && _navigated)) &&
        !HardwareKeyboard.instance.isControlPressed) {
      _accept(_items[_index]);
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent && key == LogicalKeyboardKey.escape) {
      _hide();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    widget.controller
      ..highlight = widget.generator.settings.highlightEmphasis
      ..numericWeights = widget.generator.params.model.hasNumericEmphasis
      ..chunkColors = {
        for (final c in widget.generator.settings.chunks) c.label: chunkColor(c.color),
      };
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayChildBuilder: _overlay,
      child: Listener(
        onPointerDown: _onPointerDown,
        onPointerUp: _onPointerUp,
        child: TextField(
          contextMenuBuilder: GenerationShortcuts.textMenu,
          controller: widget.controller,
          focusNode: _focus,
          onTapOutside: touchOnly ? (_) => _focus.unfocus() : null,
          scrollPadding: EdgeInsets.all(touchOnly ? 48 : 20),
          enabled: widget.enabled,
          autofocus: widget.autofocus,
          minLines: widget.expands ? null : widget.minLines,
          maxLines: widget.expands ? null : widget.maxLines,
          expands: widget.expands,
          textAlignVertical: TextAlignVertical.top,
          style: const TextStyle(fontSize: 15, height: 1.45),
          decoration: InputDecoration(
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            disabledBorder: InputBorder.none,
            contentPadding: const EdgeInsets.symmetric(vertical: 2),
            hintText: widget.hintText,
            hintMaxLines: 3,
          ),
          onChanged: widget.onChanged,
        ),
      ),
    );
  }

  Widget _overlay(BuildContext context, OverlayChildLayoutInfo layout) {
    // 以 Overlay 的可见范围为准。输入框所属的 Scaffold 已经扣过键盘高度。
    final size = layout.overlaySize;
    final field = MatrixUtils.transformRect(
      layout.childPaintTransform,
      Offset.zero & layout.childSize,
    );
    final keyboard = MediaQuery.viewInsetsOf(Overlay.of(context).context).bottom;
    final visibleHeight = max(0.0, size.height - keyboard);
    if (visibleHeight < 48 || field.top >= visibleHeight || field.bottom <= 0) {
      return const SizedBox.shrink();
    }
    final width = min(360.0, max(0.0, size.width - 16));
    final left = (field.left - 4).clamp(8.0, max(8.0, size.width - width - 8)).toDouble();
    final above = field.top - 4;
    final below = visibleHeight - field.bottom - 4;
    final up = below < 140 && above > below;
    // 横屏时输入框可能占满可用高度，至少留出一行可点击的建议。
    final room = max(48.0, up ? above : below).clamp(0.0, visibleHeight).toDouble();
    return Padding(
      padding: EdgeInsets.fromLTRB(
        left,
        up ? 0 : visibleHeight - room,
        0,
        up ? size.height - room : keyboard,
      ),
      child: Align(
        alignment: up ? Alignment.bottomLeft : Alignment.topLeft,
        child: TextFieldTapRegion(
          child: Material(
            elevation: 8,
            color: Palette.raised,
            borderRadius: BorderRadius.circular(4),
            child: ConstrainedBox(
              constraints: BoxConstraints.tightFor(width: width)
                  .copyWith(maxHeight: min(300.0, room)),
              child: ListView.builder(
                primary: false,
                padding: const EdgeInsets.symmetric(vertical: 4),
                shrinkWrap: true,
                itemCount: _items.length,
                itemBuilder: (_, i) {
                  final s = _items[i];
                  final on = i == _index;
                  return InkWell(
                    onTap: () => _accept(s),
                    child: Container(
                      constraints: BoxConstraints(minHeight: touchOnly ? 40 : 0),
                      color: on ? Palette.hover : null,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              s.label,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                color: on ? Palette.accent : Palette.text,
                              ),
                            ),
                          ),
                          if (s.detail != null) ...[
                            const SizedBox(width: 12),
                            Flexible(
                              child: Text(
                                s.detail!,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 11, color: Palette.faint),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

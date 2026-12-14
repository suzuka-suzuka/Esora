import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../../../app/palette.dart';
import '../../../core/settings.dart';
import '../../../l10n/language.dart';
import '../widgets.dart';
import 'page_layout.dart';

/// 元素所在的位置，元素按这个决定怎么画（比如种子在行里只画标签和输入框）。
class ElementSlot {
  const ElementSlot({required this.inRow, this.onCollapsePanel, this.fill = false});

  final bool inRow;

  /// 所在面板能收起时，收起它的办法（历史栏的标题、收起面板按钮用）。
  final VoidCallback? onCollapsePanel;

  /// 要占满剩下的高度（历史、图片区、可拖高度的分组里的提示词）。
  final bool fill;
}

/// 按元素 id 画出元素；不该显示时返回空（比如当前模型没有角色提示词）。
typedef ElementBuilder = Widget? Function(
  BuildContext context,
  LayoutElement element,
  ElementSlot slot,
);

/// 分组折起来时摘要里的一项：标签和数值，折着也能改。
class SummaryItem {
  const SummaryItem(this.label, this.value, {this.field, this.onTap, this.action});

  final String label;
  final String value;

  /// 代替数值文字、可以直接改的输入框。
  final Widget? field;

  /// 点数值时做的事（弹出选择菜单、切开关）。参数是整项（标签加数值）的 context，用来定菜单的位置。
  final void Function(BuildContext context)? onTap;

  /// 标签右边的小按钮（比如种子的「每次随机」），不占数值的宽度。
  final Widget? action;
}

/// 分组折起来时的摘要：元素的标签和数值。
typedef SummaryBuilder = SummaryItem? Function(String elementId);

/// 按布局画出整页：几列面板和舞台。
class LayoutView extends StatefulWidget {
  const LayoutView({
    super.key,
    required this.layout,
    required this.settings,
    required this.onSettingsChanged,
    required this.buildElement,
    required this.summary,
    required this.isVisible,
  });

  final PageLayout layout;
  final AppSettings settings;
  final VoidCallback onSettingsChanged;
  final ElementBuilder buildElement;
  final SummaryBuilder summary;

  /// 元素现在会不会显示出来（没有内容的分组据此整组省掉）。
  final bool Function(String elementId) isVisible;

  @override
  State<LayoutView> createState() => _LayoutViewState();
}

class _LayoutViewState extends State<LayoutView> {
  static const _railWidth = 36.0;
  static const _stageMin = 360.0;

  /// 这套布局的界面状态（存在设置里）。
  Map<String, Object?> get _overlay {
    final all = widget.settings.layoutOverlay;
    return (all[widget.layout.id] as Map?)?.cast<String, Object?>() ??
        (all[widget.layout.id] = <String, Object?>{});
  }

  Map<String, Object?> _section(String name) =>
      (_overlay[name] as Map?)?.cast<String, Object?>() ?? (_overlay[name] = <String, Object?>{});

  void _save() => widget.onSettingsChanged();

  bool _panelCollapsed(LayoutPanel p) => p.collapsible && _section('panels')[p.id] == true;

  void _setPanelCollapsed(LayoutPanel p, bool on) {
    setState(() => _section('panels')[p.id] = on);
    _save();
  }

  double _panelWidth(LayoutPanel p) {
    final w = (_section('widths')[p.id] as num?) ?? p.width;
    return w.toDouble().clamp((p.minWidth ?? 120).toDouble(), (p.maxWidth ?? 1200).toDouble());
  }

  bool _groupCollapsed(LayoutGroup g, String path) {
    final v = _section('groups')[path];
    return v is bool ? v : g.collapsed;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final columns = widget.layout.columns;
        final stageIndex = columns.indexWhere((c) => c is LayoutStage);
        // 先按设置的宽度，再按官网的 shrinkPriority 从大到小缩到最小宽度。
        final widths = <int, double>{};
        for (final (i, c) in columns.indexed) {
          if (c is LayoutPanel) widths[i] = _panelCollapsed(c) ? _railWidth : _panelWidth(c);
        }
        final stages = columns.whereType<LayoutStage>().length;
        var over = widths.values.fold(0.0, (a, b) => a + b) + stages * _stageMin - box.maxWidth;
        if (over > 0) {
          final order = [
            for (final (i, c) in columns.indexed)
              if (c is LayoutPanel && !_panelCollapsed(c)) (i, c),
          ]..sort((a, b) => (b.$2.shrinkPriority ?? 0).compareTo(a.$2.shrinkPriority ?? 0));
          for (final (i, p) in order) {
            if (over <= 0) break;
            final min = (p.minWidth ?? 120).toDouble();
            final cut = (widths[i]! - min).clamp(0.0, over);
            widths[i] = widths[i]! - cut;
            over -= cut;
          }
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, c) in columns.indexed)
              switch (c) {
                LayoutStage s => Expanded(child: _stage(s, 'c$i')),
                LayoutPanel p => SizedBox(
                  width: widths[i],
                  child: _panel(p, 'c$i', left: stageIndex < 0 || i < stageIndex),
                ),
              },
          ],
        );
      },
    );
  }

  // ------------------------------------------------------------ 列

  Widget _stage(LayoutStage s, String path) {
    return ColoredBox(
      color: Palette.background,
      child: _column(s.items, path, maxHeight: double.infinity, onCollapse: null),
    );
  }

  Widget _panel(LayoutPanel p, String path, {required bool left}) {
    final border = BorderSide(color: Palette.border, width: 0.8);
    final decoration = BoxDecoration(
      color: Palette.panel,
      border: left ? Border(right: border) : Border(left: border),
    );
    if (_panelCollapsed(p)) {
      return DecoratedBox(
        decoration: decoration,
        child: _Rail(
          icon: _icon(p.icon) ?? Icons.view_sidebar_outlined,
          tooltip: tr.expandPanel(layoutText(p.name)),
          expandToRight: left,
          onTap: () => _setPanelCollapsed(p, false),
        ),
      );
    }
    final collapse = p.collapsible ? () => _setPanelCollapsed(p, true) : null;
    final hasOwnCollapse =
        p.items.any(_containsElement('panel-collapse')) ||
        (p.items.length == 1 &&
            p.items.first is LayoutElement &&
            (p.items.first as LayoutElement).id == 'history');
    return Stack(
      children: [
        Positioned.fill(
          child: Material(
            color: Palette.panel,
            child: DecoratedBox(
              decoration: decoration,
              child: LayoutBuilder(
                builder: (context, box) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (collapse != null && !hasOwnCollapse)
                      _PanelHeader(
                        title: layoutText(p.name),
                        collapseToLeft: left,
                        onCollapse: collapse,
                      ),
                    Expanded(
                      child: _column(p.items, path, maxHeight: box.maxHeight, onCollapse: collapse),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        // 拖朝舞台那边的边改宽度。
        Positioned(
          top: 0,
          bottom: 0,
          left: left ? null : 0,
          right: left ? 0 : null,
          width: 6,
          child: MouseRegion(
            cursor: SystemMouseCursors.resizeColumn,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragUpdate: (d) => setState(() {
                final w = _panelWidth(p) + (left ? d.delta.dx : -d.delta.dx);
                _section('widths')[p.id] = w.clamp(
                  (p.minWidth ?? 120).toDouble(),
                  (p.maxWidth ?? 1200).toDouble(),
                );
              }),
              onHorizontalDragEnd: (_) => _save(),
            ),
          ),
        ),
      ],
    );
  }

  bool Function(LayoutNode) _containsElement(String id) =>
      (n) => switch (n) {
        LayoutElement e => e.id == id,
        LayoutRow r => r.items.any(_containsElement(id)),
        LayoutGroup g => g.headerElement == id || g.items.any(_containsElement(id)),
        LayoutTabs t => t.tabs.any((tab) => tab.items.any(_containsElement(id))),
      };

  static bool _fills(LayoutNode n) => switch (n) {
    LayoutElement e => e.id == 'history' || e.id == 'results-viewer',
    LayoutGroup g => g.scroll,
    _ => false,
  };

  /// 一列里直接放的东西：滚动分组、历史、图片区占满剩下的高度，其余按内容高。
  Widget _column(
    List<LayoutNode> items,
    String path, {
    required double maxHeight,
    required VoidCallback? onCollapse,
  }) {
    final children = <Widget>[];
    var flexible = false;
    for (final (i, n) in items.indexed) {
      final p = '$path.$i';
      if (_fills(n)) {
        flexible = true;
        if (n is LayoutGroup) {
          children.add(
            Expanded(
              child: SingleChildScrollView(
                child: _groupBody(n, p, maxHeight: double.infinity, onCollapse: onCollapse),
              ),
            ),
          );
        } else {
          final w = widget.buildElement(
            context,
            n as LayoutElement,
            ElementSlot(inRow: false, onCollapsePanel: onCollapse, fill: true),
          );
          if (w != null) children.add(Expanded(child: w));
        }
      } else {
        final w = _node(n, p, maxHeight: maxHeight, onCollapse: onCollapse, depth: 0);
        if (w != null) children.add(w);
      }
    }
    final column = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
    if (flexible) return column;
    return SingleChildScrollView(child: column);
  }

  // ------------------------------------------------------------ 节点

  Widget? _node(
    LayoutNode n,
    String path, {
    required double maxHeight,
    required VoidCallback? onCollapse,
    required int depth,
    bool nestedInCollapsible = false,
  }) {
    switch (n) {
      case LayoutElement e:
        if (e.id == 'divider') {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Divider(height: 1, color: Palette.border),
          );
        }
        if (e.id == 'spacer') return const SizedBox(height: 16);
        return widget.buildElement(
          context,
          e,
          ElementSlot(inRow: false, onCollapsePanel: onCollapse),
        );
      case LayoutRow r:
        return _row(r, onCollapse);
      case LayoutTabs t:
        return _tabs(t, path, maxHeight: maxHeight, onCollapse: onCollapse, depth: depth);
      case LayoutGroup g:
        if (g.collapsible) {
          return _collapsible(
            g,
            path,
            maxHeight: maxHeight,
            onCollapse: onCollapse,
            depth: depth,
            nested: nestedInCollapsible,
          );
        }
        // 里面的东西都不显示（比如旧提示词提醒、开发者工具）时整组不占位置。
        if (g.title == null && !_hasVisible(g.items)) return null;
        return _sized(
          g,
          path,
          _groupBody(
            g,
            path,
            maxHeight: maxHeight,
            onCollapse: onCollapse,
            depth: depth,
            nested: nestedInCollapsible,
          ),
        );
    }
  }

  /// 一组里有没有会显示出来的东西（不真的建界面，只看元素当前该不该显示）。
  bool _hasVisible(List<LayoutNode> items) => items.any(
    (n) => switch (n) {
      LayoutElement e => e.id != 'spacer' && e.id != 'divider' && widget.isVisible(e.id),
      LayoutGroup g => g.title != null || _hasVisible(g.items),
      LayoutRow r => _hasVisible(r.items),
      LayoutTabs _ => true,
    },
  );

  List<Widget> _items(
    List<LayoutNode> items,
    String path, {
    required double maxHeight,
    required VoidCallback? onCollapse,
    required int depth,
    bool nested = false,
    bool fillLast = false,
  }) {
    final out = <Widget>[];
    for (final (i, n) in items.indexed) {
      Widget? w;
      if (fillLast && n is LayoutElement && (n.id == 'history' || n.id == 'prompt')) {
        w = widget.buildElement(
          context,
          n,
          ElementSlot(inRow: false, onCollapsePanel: onCollapse, fill: true),
        );
        if (w != null) w = Expanded(child: w);
      } else {
        w = _node(
          n,
          '$path.$i',
          maxHeight: maxHeight,
          onCollapse: onCollapse,
          depth: depth,
          nestedInCollapsible: nested,
        );
      }
      if (w != null) out.add(w);
    }
    return out;
  }

  List<Widget> _gapped(List<Widget> items, double gap) => [
    for (final (i, w) in items.indexed) ...[if (i > 0 && gap > 0) SizedBox(height: gap), w],
  ];

  Widget _groupBody(
    LayoutGroup g,
    String path, {
    required double maxHeight,
    required VoidCallback? onCollapse,
    int depth = 0,
    bool nested = false,
    bool fill = false,
  }) {
    final titled = g.title != null;
    final items = _items(
      g.items,
      path,
      maxHeight: maxHeight,
      onCollapse: onCollapse,
      depth: titled ? depth + 1 : depth,
      nested: nested,
      fillLast: fill,
    );
    final gap = (g.gap ?? 10).toDouble();
    Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (titled)
          Row(
            children: [
              Expanded(child: SectionLabel(layoutText(g.title))),
              if (g.headerElement != null)
                ?widget.buildElement(
                  context,
                  LayoutElement(g.headerElement!),
                  ElementSlot(inRow: true, onCollapsePanel: onCollapse),
                ),
            ],
          ),
        ..._gapped(items, gap),
      ],
    );
    if (g.inset) body = Padding(padding: const EdgeInsets.fromLTRB(12, 6, 12, 6), child: body);
    if (g.background == 'bg2') body = ColoredBox(color: Palette.panel, child: body);
    return body;
  }

  /// 固定高度或能拖高度的分组（布局 B 的历史、舞台下面的提示词）。
  Widget _sized(LayoutGroup g, String path, Widget body) {
    if (g.height == null && !g.dragTop && !g.dragBottom) return body;
    final min = (g.minHeight ?? 120).toDouble(), max = (g.maxHeight ?? 1600).toDouble();
    final h = ((_section('heights')[path] as num?) ?? g.height ?? g.minHeight ?? 250)
        .toDouble()
        .clamp(min, max);
    final filled = _groupBody(g, path, maxHeight: h, onCollapse: null, fill: true);
    Widget handle(bool top) => MouseRegion(
      cursor: SystemMouseCursors.resizeRow,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: (d) => setState(() {
          _section('heights')[path] = (h + (top ? -d.delta.dy : d.delta.dy)).clamp(min, max);
        }),
        onVerticalDragEnd: (_) => _save(),
        child: Container(
          height: 6,
          alignment: Alignment.center,
          child: Container(width: 40, height: 2, color: Palette.border),
        ),
      ),
    );
    return SizedBox(
      height: h,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (g.dragTop) handle(true),
          Expanded(child: filled),
          if (g.dragBottom) handle(false),
        ],
      ),
    );
  }

  /// 可折叠的分组。顶层的是卡片样式（官网左栏底部的 AI 设置），折起来时显示摘要；
  /// 套在里面的或 inline 的只有一行标题（「高级设置 >」）。
  Widget _collapsible(
    LayoutGroup g,
    String path, {
    required double maxHeight,
    required VoidCallback? onCollapse,
    required int depth,
    required bool nested,
  }) {
    final collapsed = _groupCollapsed(g, path);
    void toggle() {
      setState(() => _section('groups')[path] = !collapsed);
      _save();
    }

    final header = g.headerElement == null
        ? null
        : widget.buildElement(
            context,
            LayoutElement(g.headerElement!),
            ElementSlot(inRow: true, onCollapsePanel: onCollapse),
          );
    final items = _items(
      g.items,
      path,
      maxHeight: maxHeight,
      onCollapse: onCollapse,
      depth: depth + 1,
      nested: true,
    );
    final gap = (g.gap ?? 14).toDouble();

    if (g.inline || nested) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: toggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      layoutText(g.title),
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(collapsed ? Icons.chevron_right : Icons.keyboard_arrow_down, size: 20),
                  ?header,
                ],
              ),
            ),
          ),
          if (!collapsed) ...[const SizedBox(height: 4), ..._gapped(items, gap)],
        ],
      );
    }

    if (collapsed) {
      final row = g.summaryRows?.firstOrNull ?? const [];
      final values = [for (final id in row) ?widget.summary(id)];
      return Material(
        color: Palette.panel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: const BorderSide(color: Palette.border, width: 0.8),
        ),
        // 有摘要时（里面的数值能直接改）只有点右边的箭头才展开；只有标题时点哪都展开。
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: values.isEmpty ? toggle : null,
          child: SizedBox(
            height: values.isEmpty ? 44 : 63,
            child: Padding(
              padding: EdgeInsets.only(left: values.isEmpty ? 14 : 10),
              child: Row(
                children: [
                  if (values.isEmpty)
                    Expanded(
                      child: Text(
                        layoutText(g.title),
                        style: const TextStyle(fontSize: 14, color: Palette.faint),
                      ),
                    ),
                  for (final (i, item) in values.indexed)
                    Expanded(
                      flex: const [10, 12, 16, 22][min(i, 3)],
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _SummaryCell(item: item),
                      ),
                    ),
                  if (values.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(right: 4),
                      child: Icon(Icons.chevron_right, size: 18, color: Palette.muted),
                    )
                  else
                    Tooltip(
                      message: tr.expand,
                      child: InkWell(
                        borderRadius: const BorderRadius.horizontal(right: Radius.circular(8)),
                        onTap: toggle,
                        child: const SizedBox(
                          width: 22,
                          height: double.infinity,
                          child: Icon(Icons.chevron_right, size: 18, color: Palette.muted),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    final limit = maxHeight.isFinite ? maxHeight * 0.7 : double.infinity;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: limit),
      child: NaiCard(
        padding: const EdgeInsets.fromLTRB(14, 4, 4, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  layoutText(g.title),
                  style: const TextStyle(fontSize: 14, color: Palette.faint),
                ),
                const Spacer(),
                ?header,
                FlatIconButton(
                  icon: Icons.keyboard_arrow_down,
                  tooltip: tr.collapse,
                  iconSize: 22,
                  onPressed: toggle,
                ),
              ],
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(right: 10, top: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _gapped(items, gap),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(LayoutRow r, VoidCallback? onCollapse) {
    final gap = (r.gap ?? 8).toDouble();
    final children = <Widget>[];
    for (var i = 0; i < r.items.length; i++) {
      final n = r.items[i];
      if (n is! LayoutElement) continue;
      final info = elementInfo(n.id);
      final flex = n.flex;
      Widget? w;
      if (n.id == 'spacer') {
        w = const SizedBox(width: 8);
        children.add(Spacer(flex: max(1, (flex ?? 1).toInt())));
        continue;
      }
      if (n.id == 'divider') {
        w = const SizedBox(height: 24, child: VerticalDivider(width: 16, color: Palette.border));
      } else {
        w = widget.buildElement(context, n, ElementSlot(inRow: true, onCollapsePanel: onCollapse));
      }
      if (w == null) continue;
      final afterSpacer = children.lastOrNull is Spacer;
      if (children.isNotEmpty && gap > 0 && !afterSpacer) {
        children.add(SizedBox(width: gap));
      }
      final natural = flex == 0 || (flex == null && (info?.contentSized ?? false));
      // 余额文字比图标长，和相邻的留白共用剩余空间，窄屏时允许余额框缩小。
      if (natural && n.id == 'anlas-balance') {
        final next = r.items.elementAtOrNull(i + 1);
        if (afterSpacer) {
          final spacer = children.removeLast() as Spacer;
          children.add(
            Expanded(
              flex: spacer.flex,
              child: Align(alignment: Alignment.centerRight, child: w),
            ),
          );
        } else if (next is LayoutElement && next.id == 'spacer') {
          i++;
          children.add(
            Expanded(
              flex: max(1, (next.flex ?? 1).toInt()),
              child: Align(alignment: Alignment.centerLeft, child: w),
            ),
          );
        } else {
          children.add(Flexible(child: w));
        }
        continue;
      }
      children.add(natural ? w : Expanded(flex: max(1, (flex ?? 1).toInt()), child: w));
    }
    final row = Row(
      mainAxisAlignment: switch (r.justify) {
        'center' => MainAxisAlignment.center,
        'end' => MainAxisAlignment.end,
        'space-between' => MainAxisAlignment.spaceBetween,
        _ => MainAxisAlignment.start,
      },
      crossAxisAlignment: switch (r.align) {
        'top' => CrossAxisAlignment.start,
        'bottom' => CrossAxisAlignment.end,
        _ => CrossAxisAlignment.center,
      },
      children: children,
    );
    if (!r.bar) return row;
    return SizedBox(
      height: 61,
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: row),
    );
  }

  Widget _tabs(
    LayoutTabs t,
    String path, {
    required double maxHeight,
    required VoidCallback? onCollapse,
    required int depth,
  }) {
    if (t.tabs.isEmpty) return const SizedBox.shrink();
    final selected = ((_section('tabs')[t.id] as num?) ?? 0).toInt().clamp(0, t.tabs.length - 1);
    final tab = t.tabs[selected];
    final items = _items(
      tab.items,
      '$path.$selected',
      maxHeight: maxHeight,
      onCollapse: onCollapse,
      depth: depth,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          height: 40,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: Palette.inset,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Palette.border, width: 0.8),
          ),
          child: Row(
            children: [
              for (final (i, x) in t.tabs.indexed)
                Expanded(
                  child: Material(
                    color: i == selected ? Palette.raised : Colors.transparent,
                    borderRadius: BorderRadius.circular(5),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(5),
                      onTap: () {
                        setState(() => _section('tabs')[t.id] = i);
                        _save();
                      },
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (_icon(x.icon) case final icon?) ...[
                            Icon(
                              icon,
                              size: 15,
                              color: i == selected ? Palette.accent : Palette.muted,
                            ),
                            const SizedBox(width: 5),
                          ],
                          Flexible(
                            child: Text(
                              layoutText(x.title),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: i == selected ? Palette.text : Palette.muted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        ..._gapped(items, 10),
      ],
    );
  }
}

IconData? _icon(String? name) => switch (name) {
  'history' => Icons.history,
  'prompt' => Icons.edit_note,
  'img2img' => Icons.image_outlined,
  'person' => Icons.person_outline,
  'vibe-transfer' => Icons.auto_awesome_motion_outlined,
  'reference' => Icons.person_search_outlined,
  'settings' => Icons.tune,
  _ => null,
};

/// 收起的面板留下的一条窄边。
class _Rail extends StatelessWidget {
  const _Rail({
    required this.icon,
    required this.tooltip,
    required this.expandToRight,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final bool expandToRight;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Column(
        children: [
          const SizedBox(height: 10),
          FlatIconButton(
            icon: expandToRight ? Icons.chevron_right : Icons.chevron_left,
            tooltip: tooltip,
            onPressed: onTap,
          ),
          const SizedBox(height: 6),
          Icon(icon, size: 18, color: Palette.muted),
        ],
      ),
    );
  }
}

/// 可收起的面板自己的标题栏（面板里没有放「收起面板按钮」时）。
class _PanelHeader extends StatelessWidget {
  const _PanelHeader({required this.title, required this.collapseToLeft, required this.onCollapse});

  final String title;
  final bool collapseToLeft;
  final VoidCallback onCollapse;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onCollapse,
      child: SizedBox(
        height: 40,
        child: Padding(
          padding: const EdgeInsets.only(left: 12, right: 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
              Icon(
                collapseToLeft ? Icons.chevron_left : Icons.chevron_right,
                size: 20,
                color: Palette.muted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 折起来的分组摘要里的一项：上面是标签，下面是数值。能直接改的数值点了变输入框，
/// 能选的点数值弹菜单（菜单按整项的位置摆）。展开分组要点卡片右边的箭头。
class _SummaryCell extends StatelessWidget {
  const _SummaryCell({required this.item});

  final SummaryItem item;

  static const valueStyle = TextStyle(fontSize: 15, fontWeight: FontWeight.w700);

  @override
  Widget build(BuildContext context) {
    final onTap = item.onTap;
    Widget value =
        item.field ??
        Text(item.value, maxLines: 1, overflow: TextOverflow.ellipsis, style: valueStyle);
    if (item.field == null && onTap != null) {
      value = InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: () => onTap(context),
        child: value,
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 18,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      item.label,
                      style: const TextStyle(fontSize: 13, color: Palette.muted),
                    ),
                  ),
                ),
                if (item.action case final action?) ...[const SizedBox(width: 4), action],
              ],
            ),
          ),
          const SizedBox(height: 2),
          value,
        ],
      ),
    );
  }
}

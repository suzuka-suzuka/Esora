import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/palette.dart';
import '../../../core/save_location.dart';
import '../../../core/settings.dart';
import '../../../core/touch.dart';
import '../../../l10n/language.dart';
import '../widgets.dart';
import 'layout_preview.dart';
import 'page_layout.dart';

enum _PreviewMode { structure, split, full }

/// 打开布局编辑器，从 [start] 开始改。保存时返回改好的布局，取消返回空。
Future<PageLayout?> openLayoutEditor(BuildContext context, PageLayout start) =>
    Navigator.of(context)
        .push<PageLayout>(MaterialPageRoute(builder: (_) => LayoutEditorPage(start: start)));

/// 拖动的东西：从面板拖来的新东西（[from] 为空），或者布局里已有的（从 [from] 里挪走）。
class _Drag {
  _Drag(this.node, [this.from]);

  final LayoutNode node;
  final List<LayoutNode>? from;
}

/// 官网的布局编辑器（Layout Editor）。
class LayoutEditorPage extends StatefulWidget {
  const LayoutEditorPage({super.key, required this.start});

  final PageLayout start;

  @override
  State<LayoutEditorPage> createState() => _LayoutEditorPageState();
}

class _LayoutEditorPageState extends State<LayoutEditorPage> {
  late PageLayout _layout = widget.start.copy();
  late final String _original = jsonEncode(widget.start.toJson());

  /// 选中的：布局里的节点、某一列，或面板里的一项。
  Object? _selected;
  Object? _paletteSelected;
  bool _containersTab = false;
  _PreviewMode _previewMode = _PreviewMode.structure;
  final AppSettings _previewSettings = AppSettings();

  bool get _dirty => jsonEncode(_layout.toJson()) != _original;

  void _toast(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  /// 改一下布局：先记下原样，改完按官网规则查一遍，不行就退回去并说明原因。
  void _edit(void Function() change) {
    final before = jsonEncode(_layout.toJson());
    change();
    final problems = validateLayout(_layout, checkRequired: false);
    if (problems.isNotEmpty) {
      _layout = PageLayout.fromJson(jsonDecode(before) as Map<String, Object?>);
      _selected = null;
      _toast(problems.first.message);
    }
    setState(() {});
  }

  // ------------------------------------------------------------ 查找

  /// 找到 [node] 所在的列表。
  List<LayoutNode>? _parentOf(LayoutNode node) {
    List<LayoutNode>? search(List<LayoutNode> items) {
      for (final n in items) {
        if (identical(n, node)) return items;
        final found = switch (n) {
          LayoutGroup g => search(g.items),
          LayoutRow r => search(r.items),
          LayoutTabs t => t.tabs.map((tab) => search(tab.items)).nonNulls.firstOrNull,
          _ => null,
        };
        if (found != null) return found;
      }
      return null;
    }

    for (final c in _layout.columns) {
      final found = search(c.items);
      if (found != null) return found;
    }
    return null;
  }

  bool _containsRequired(LayoutNode n) => switch (n) {
    LayoutElement e => elementInfo(e.id)?.required ?? false,
    LayoutGroup g => g.items.any(_containsRequired),
    LayoutRow r => r.items.any(_containsRequired),
    LayoutTabs t => t.tabs.any((tab) => tab.items.any(_containsRequired)),
  };

  // ------------------------------------------------------------ 新东西

  LayoutNode _newNode(Object item) => switch (item) {
    ElementInfo e => LayoutElement(e.id),
    'group' => LayoutGroup(),
    'section' => LayoutGroup(title: tr.group),
    'collapsible' => LayoutGroup(title: tr.group, collapsible: true),
    'row' => LayoutRow(),
    'tabs' => LayoutTabs(
      id: 'tabs-${DateTime.now().millisecondsSinceEpoch}',
      tabs: [LayoutTab(title: tr.firstTab)],
    ),
    _ => LayoutGroup(),
  };

  void _drop(List<LayoutNode> target, int index, _Drag d) {
    _edit(() {
      var at = index;
      final from = d.from;
      if (from != null) {
        final old = from.indexOf(d.node);
        if (identical(from, target) && old >= 0 && old < at) at--;
        from.remove(d.node);
      }
      target.insert(at.clamp(0, target.length), d.node);
      _selected = d.node;
    });
  }

  void _remove(LayoutNode node) {
    if (_containsRequired(node)) {
      _toast(const LayoutProblem('required-locked').message);
      return;
    }
    _edit(() {
      _parentOf(node)?.remove(node);
      if (identical(_selected, node)) _selected = null;
    });
  }

  /// 官网「加到布局」：放在布局里选中的东西后面，没选中就放在第一个面板的最后。
  void _addSelectedPalette() {
    final item = _paletteSelected;
    if (item == null) return;
    final node = _newNode(item);
    final sel = _selected;
    if (sel is LayoutNode) {
      final parent = _parentOf(sel);
      if (parent != null) {
        _drop(parent, parent.indexOf(sel) + 1, _Drag(node));
        return;
      }
    }
    final panel = _layout.columns.whereType<LayoutPanel>().firstOrNull ?? _layout.columns.first;
    _drop(panel.items, panel.items.length, _Drag(node));
  }

  // ------------------------------------------------------------ 导入导出保存

  Future<void> _import() async {
    final file = await openFile(
      acceptedTypeGroups: [
        XTypeGroup(label: tr.layout, extensions: ['json']),
      ],
    );
    if (file == null) return;
    try {
      final json = jsonDecode(await file.readAsString());
      if (json is! Map) throw const FormatException();
      final layout = PageLayout.fromJson(json.cast());
      final problems = validateLayout(layout);
      if (problems.isNotEmpty) {
        _toast(tr.layoutImportError(problems.first.message));
        return;
      }
      setState(() {
        _layout = layout
          ..id = 'custom'
          ..builtIn = false;
        _selected = null;
        _previewSettings.layoutOverlay.clear();
      });
    } on FormatException {
      _toast(tr.invalidJson);
    }
  }

  Future<void> _export() async {
    final problems = validateLayout(_layout);
    if (problems.isNotEmpty) {
      _toast(tr.layoutExportError(problems.first.message));
      return;
    }
    final path = await chooseSaveLocation(
      suggestedName: 'esora-layout.json',
      acceptedTypeGroups: [
        XTypeGroup(label: tr.layout, extensions: ['json']),
      ],
    );
    if (path == null) return;
    try {
      await File(path).writeAsString(const JsonEncoder.withIndent('  ').convert(_layout.toJson()));
      await savedFile(path);
      _toast(tr.exportedTo(path));
    } on FileSystemException catch (e) {
      _toast(tr.exportFailed(e.message));
    }
  }

  void _save() {
    final problems = validateLayout(_layout);
    if (problems.isNotEmpty) {
      _toast(tr.layoutSaveError(problems.map((p) => p.message).join(' ')));
      return;
    }
    Navigator.of(context).pop(
      _layout
        ..id = 'custom'
        ..name = tr.custom
        ..builtIn = false,
    );
  }

  Future<void> _cancel() async {
    if (!_dirty) {
      Navigator.of(context).pop();
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr.discardTitle),
        content: Text(tr.changesUnsaved),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr.keepEditing)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr.discard)),
        ],
      ),
    );
    if (ok == true && mounted) Navigator.of(context).pop();
  }

  // ------------------------------------------------------------ 界面

  int _tab = 0;

  void _restore(PageLayout layout) {
    setState(() {
      _layout = layout.copy();
      _selected = null;
      _previewSettings.layoutOverlay.clear();
    });
  }

  /// 这里编辑的是宽屏布局。小屏按任务切换，预览仍按真实的桌面宽度渲染。
  Widget _compactEditor() {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Scaffold(
      backgroundColor: Palette.background,
      appBar: keyboard
          ? null
          : AppBar(
              title: FittedBox(fit: BoxFit.scaleDown, child: Text(tr.layoutEditor)),
              actions: [
                PopupMenuButton<String>(
                  tooltip: tr.layoutOptions,
                  onSelected: (value) {
                    if (value == 'import') {
                      _import();
                    } else if (value == 'export') {
                      _export();
                    } else {
                      _restore(builtInLayouts.firstWhere((l) => l.id == value));
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(value: 'import', child: Text(tr.importFile)),
                    PopupMenuItem(value: 'export', child: Text(tr.exportFile)),
                    const PopupMenuDivider(),
                    for (final l in builtInLayouts)
                      PopupMenuItem(value: l.id, child: Text(tr.restoreLayout(layoutName(l)))),
                  ],
                ),
                TextButton(onPressed: _save, child: Text(tr.save)),
              ],
            ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!keyboard)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Segmented<int>(
                height: 46,
                values: const [0, 1, 2, 3],
                label: (i) => [tr.structure, tr.add, tr.properties, tr.preview][i],
                selected: _tab,
                onChanged: (i) => setState(() => _tab = i),
              ),
            ),
          Expanded(
            child: switch (_tab) {
              1 => _palette(compact: true),
              2 => _inspector(),
              3 => InteractiveViewer(
                maxScale: 8,
                child: Center(
                  child: FittedBox(
                    child: SizedBox(
                      width: 1280,
                      height: 720,
                      child: MediaQuery.withNoTextScaling(
                        child: LayoutPreview(
                          key: const ValueKey('layout-live-preview'),
                          layout: _layout,
                          previewSettings: _previewSettings,
                          selected: _selected,
                          onSelect: (n) => setState(() => _selected = n),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              _ => _canvas(compact: true),
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancel();
      },
      child: MediaQuery.sizeOf(context).width < 980
          ? _compactEditor()
          : Scaffold(
              backgroundColor: Palette.background,
              appBar: AppBar(
                title: Text(context.l10n.layoutEditor),
                actions: [
                  SizedBox(
                    width: 240,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Segmented<_PreviewMode>(
                        values: _PreviewMode.values,
                        selected: _previewMode,
                        height: 32,
                        label: (m) => switch (m) {
                          _PreviewMode.structure => context.l10n.structure,
                          _PreviewMode.split => context.l10n.splitPreview,
                          _PreviewMode.full => context.l10n.fullPreview,
                        },
                        onChanged: (m) => setState(() => _previewMode = m),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  MenuAnchor(
                    menuChildren: [
                      for (final l in builtInLayouts)
                        MenuItemButton(onPressed: () => _restore(l), child: Text(layoutName(l))),
                    ],
                    builder: (context, menu, _) => TextButton.icon(
                      icon: const Icon(Icons.restart_alt, size: 18),
                      label: Text(context.l10n.restoreDefaults),
                      onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                    ),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.file_open_outlined, size: 18),
                    label: Text(context.l10n.importFile),
                    onPressed: _import,
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.save_alt, size: 18),
                    label: Text(context.l10n.exportFile),
                    onPressed: _export,
                  ),
                  const SizedBox(width: 8),
                  TextButton(onPressed: _cancel, child: Text(context.l10n.cancel)),
                  const SizedBox(width: 4),
                  FilledButton(onPressed: _save, child: Text(context.l10n.saveLayout)),
                  const SizedBox(width: 12),
                ],
              ),
              body: _previewMode == _PreviewMode.full
                  ? _fullPreviewBody()
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(width: 270, child: _palette()),
                        const VerticalDivider(width: 1, color: Palette.border),
                        Expanded(child: _canvas()),
                        const VerticalDivider(width: 1, color: Palette.border),
                        SizedBox(width: 310, child: _inspector()),
                      ],
                    ),
            ),
    );
  }

  // ------------------------------------------------------------ 左：元素和容器

  Widget _palette({bool compact = false}) {
    final placed = _layout.placedElements.toSet();
    Widget item(
      Object key,
      String name,
      String description, {
      bool placedAlready = false,
      bool required = false,
    }) {
      final selected = _paletteSelected == key;
      final tile = Material(
        color: selected ? Palette.raised : Palette.panel,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => setState(() => _paletteSelected = key),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        name,
                        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (required) _Tag(tr.requiredItem),
                    if (placedAlready) _Tag(tr.placed),
                  ],
                ),
                const SizedBox(height: 2),
                Text(description, style: const TextStyle(fontSize: 12, color: Palette.muted)),
              ],
            ),
          ),
        ),
      );
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Draggable<_Drag>(
          data: _Drag(_newNode(key)),
          maxSimultaneousDrags: placedAlready || compact ? 0 : 1,
          feedback: _DragFeedback(name),
          child: Opacity(opacity: placedAlready ? 0.55 : 1, child: tile),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(10),
          child: Segmented<bool>(
            values: const [false, true],
            selected: _containersTab,
            label: (v) => v ? tr.container : tr.element,
            height: 36,
            onChanged: (v) => setState(() => _containersTab = v),
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            children: _containersTab
                ? [
                    item('group', tr.group, tr.groupHint),
                    item('section', tr.section, tr.sectionHint),
                    item('collapsible', tr.collapsibleSection, tr.collapsibleHint),
                    item('row', tr.row, tr.rowHint),
                    item('tabs', tr.tabs, tr.tabsHint),
                  ]
                : [
                    for (final cat in ElementCategory.values) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 6, bottom: 6),
                        child: Text(
                          cat.label,
                          style: const TextStyle(fontSize: 13, color: Palette.faint),
                        ),
                      ),
                      for (final e in layoutElements.where(
                        (e) => e.category == cat && !e.hiddenInPalette,
                      ))
                        item(
                          e,
                          e.name,
                          e.description,
                          placedAlready: e.singleton && placed.contains(e.id),
                          required: e.required,
                        ),
                    ],
                  ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton.tonal(
                onPressed:
                    _paletteSelected == null ||
                        (_paletteSelected is ElementInfo &&
                            (_paletteSelected as ElementInfo).singleton &&
                            placed.contains((_paletteSelected as ElementInfo).id))
                    ? null
                    : () {
                        _addSelectedPalette();
                        if (compact) setState(() => _tab = 0);
                      },
                child: Text(tr.addToLayout),
              ),
              const SizedBox(height: 6),
              Text(
                compact ? tr.insertHint : tr.insertDragHint,
                style: TextStyle(fontSize: 12, color: Palette.muted),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------ 中：布局结构（可分屏实时预览）

  Widget _fullPreviewBody() {
    final wide = MediaQuery.sizeOf(context).width >= 1150;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: const BoxDecoration(
                  color: Palette.panel,
                  border: Border(bottom: BorderSide(color: Palette.border, width: 0.8)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.visibility_outlined, size: 15, color: Palette.accent),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        tr.livePreviewHint,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: Palette.muted),
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _previewSettings.layoutOverlay.clear()),
                      child: Text(tr.resetPreview, style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: LayoutPreview(
                  key: const ValueKey('layout-live-preview'),
                  layout: _layout,
                  previewSettings: _previewSettings,
                  selected: _selected,
                  onSelect: (n) => setState(() => _selected = n),
                ),
              ),
            ],
          ),
        ),
        if (wide) ...[
          const VerticalDivider(width: 1, color: Palette.border),
          SizedBox(width: 310, child: _inspector()),
        ],
      ],
    );
  }

  Widget _canvas({bool compact = false}) {
    final structure = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            key: const PageStorageKey('layout-vertical'),
            child: SingleChildScrollView(
              key: const PageStorageKey('layout-horizontal'),
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final (i, c) in _layout.columns.indexed) ...[
                    if (i > 0) const SizedBox(width: 12),
                    _columnCard(c),
                  ],
                ],
              ),
            ),
          ),
        ),
        DragTarget<_Drag>(
          onWillAcceptWithDetails: (d) => d.data.from != null,
          onAcceptWithDetails: (d) => _remove(d.data.node),
          builder: (context, candidates, _) => Container(
            height: 50,
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            decoration: BoxDecoration(
              color: candidates.isNotEmpty ? Palette.danger.withValues(alpha: 0.18) : Palette.panel,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: candidates.isNotEmpty ? Palette.danger : Palette.border,
                width: candidates.isNotEmpty ? 1.5 : 0.8,
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              touchOnly ? tr.holdToRemove : tr.dropToRemove,
              style: const TextStyle(color: Palette.muted),
            ),
          ),
        ),
      ],
    );
    if (compact || _previewMode != _PreviewMode.split) return structure;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(flex: 5, child: structure),
        const Divider(height: 1, color: Palette.border),
        Expanded(
          flex: 4,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                color: Palette.panel,
                child: Row(
                  children: [
                    const Icon(Icons.visibility_outlined, size: 14, color: Palette.accent),
                    const SizedBox(width: 6),
                    Text(tr.livePreview, style: TextStyle(fontSize: 12, color: Palette.muted)),
                    const Spacer(),
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: const Size(0, 24),
                      ),
                      onPressed: () => setState(() => _previewSettings.layoutOverlay.clear()),
                      child: Text(tr.resetState, style: TextStyle(fontSize: 11)),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ColoredBox(
                  color: Palette.inset,
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: FittedBox(
                      fit: BoxFit.contain,
                      child: SizedBox(
                        width: 1280,
                        height: 720,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border.all(color: Palette.border, width: 1.5),
                          ),
                          child: LayoutPreview(
                            key: const ValueKey('layout-live-preview'),
                            layout: _layout,
                            previewSettings: _previewSettings,
                            selected: _selected,
                            onSelect: (n) => setState(() => _selected = n),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _columnCard(LayoutColumn c) {
    final selected = identical(_selected, c);
    final title = switch (c) {
      LayoutPanel p => tr.panelName(layoutText(p.name).isEmpty ? p.id : layoutText(p.name)),
      LayoutStage _ => tr.stage,
    };
    return Container(
      width: c is LayoutStage ? 250 : 270,
      decoration: BoxDecoration(
        color: c is LayoutStage ? Palette.inset : Palette.panel,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: selected ? Palette.accent : Palette.border,
          width: selected ? 1.5 : 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _selected = c),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
              child: Row(
                children: [
                  Icon(
                    c is LayoutStage ? Icons.crop_original : Icons.view_sidebar_outlined,
                    size: 16,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (c is LayoutPanel)
                    Text(
                      '${c.width.round()}px',
                      style: const TextStyle(fontSize: 12, color: Palette.muted),
                    ),
                ],
              ),
            ),
          ),
          const Divider(height: 1, color: Palette.border),
          Padding(padding: const EdgeInsets.all(8), child: _list(c.items)),
        ],
      ),
    );
  }

  /// 一列节点，中间夹着放置的位置。
  Widget _list(List<LayoutNode> items) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, n) in items.indexed) ...[_slot(items, i), _tile(n)],
        _slot(items, items.length, last: true),
      ],
    );
  }

  Widget _slot(List<LayoutNode> items, int index, {bool last = false}) {
    return DragTarget<_Drag>(
      onWillAcceptWithDetails: (d) => !_isInside(items, d.data.node),
      onAcceptWithDetails: (d) => _drop(items, index, d.data),
      builder: (context, candidates, _) {
        final hot = candidates.isNotEmpty;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          height: hot ? 18 : (last && items.isEmpty ? 26 : 8),
          alignment: Alignment.center,
          child: hot
              ? Container(
                  height: 3,
                  decoration: BoxDecoration(
                    color: Palette.accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                )
              : last && items.isEmpty
              ? Text(tr.dropHere, style: TextStyle(fontSize: 12, color: Palette.faint))
              : null,
        );
      },
    );
  }

  /// [list] 是不是 [node] 自己或它里面的列表（不能把容器拖进自己里面）。
  bool _isInside(List<LayoutNode> list, LayoutNode node) => switch (node) {
    LayoutGroup g => identical(g.items, list) || g.items.any((n) => _isInside(list, n)),
    LayoutRow r => identical(r.items, list) || r.items.any((n) => _isInside(list, n)),
    LayoutTabs t => t.tabs.any(
      (tab) => identical(tab.items, list) || tab.items.any((n) => _isInside(list, n)),
    ),
    _ => false,
  };

  Widget _tile(LayoutNode n) {
    final selected = identical(_selected, n);
    final (icon, label) = switch (n) {
      LayoutElement e => (Icons.widgets_outlined, elementInfo(e.id)?.name ?? e.id),
      LayoutGroup g =>
        g.collapsible
            ? (Icons.unfold_less, tr.collapsibleName(layoutText(g.title)))
            : g.title != null
            ? (Icons.segment, tr.sectionName(layoutText(g.title)))
            : (Icons.crop_free, g.scroll ? tr.scrollGroup : tr.group),
      LayoutRow _ => (Icons.view_column_outlined, tr.row),
      LayoutTabs _ => (Icons.tab_outlined, tr.tabs),
    };
    final required = n is LayoutElement && (elementInfo(n.id)?.required ?? false);
    final tile = InkWell(
      onTap: () => setState(() => _selected = n),
      child: _tileHeader(icon, label, selected, required),
    );
    final data = _Drag(n, _parentOf(n));
    final feedback = _DragFeedback(label);
    final placeholder = Opacity(opacity: 0.4, child: _tileHeader(icon, label, selected, required));
    final header = touchOnly
        ? LongPressDraggable<_Drag>(
            data: data,
            feedback: feedback,
            childWhenDragging: placeholder,
            child: tile,
          )
        : Draggable<_Drag>(
            data: data,
            feedback: feedback,
            childWhenDragging: placeholder,
            child: tile,
          );
    final children = switch (n) {
      LayoutGroup g => _list(g.items),
      LayoutRow r => _list(r.items),
      LayoutTabs t => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final tab in t.tabs) ...[
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 2),
              child: InkWell(
                onTap: () => setState(() => _selected = tab),
                child: Text(
                  tr.tabName(layoutText(tab.title)),
                  style: TextStyle(
                    fontSize: 12,
                    color: identical(_selected, tab) ? Palette.accent : Palette.muted,
                  ),
                ),
              ),
            ),
            _list(tab.items),
          ],
        ],
      ),
      _ => null,
    };
    return Container(
      decoration: BoxDecoration(
        color: n is LayoutElement ? Palette.raised : Palette.background.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: selected ? Palette.accent : Palette.border,
          width: selected ? 1.5 : 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          if (children != null)
            Padding(padding: const EdgeInsets.fromLTRB(10, 0, 6, 6), child: children),
        ],
      ),
    );
  }

  Widget _tileHeader(IconData icon, String label, bool selected, bool required) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
    child: Row(
      children: [
        Icon(icon, size: 14, color: selected ? Palette.accent : Palette.muted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(label, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
        ),
        if (required) const Icon(Icons.lock_outline, size: 12, color: Palette.faint),
        const Icon(Icons.drag_indicator, size: 14, color: Palette.faint),
      ],
    ),
  );

  // ------------------------------------------------------------ 右：属性

  Widget _inspector() {
    final s = _selected;
    final children = switch (s) {
      null => [Text(tr.selectElementFirst, style: TextStyle(color: Palette.muted))],
      LayoutElement e => _elementProps(e),
      LayoutGroup g => _groupProps(g),
      LayoutRow r => _rowProps(r),
      LayoutTabs t => _tabsProps(t),
      LayoutTab t => _tabProps(t),
      LayoutPanel p => _panelProps(p),
      LayoutStage st => _stageProps(st),
      _ => <Widget>[],
    };
    return ListView(padding: const EdgeInsets.all(14), children: children);
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Text(text, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
  );

  Widget _text(String label, String? value, ValueChanged<String?> onChanged) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: TextFormField(
      key: ValueKey('$label-${identityHashCode(_selected)}'),
      initialValue: value ?? '',
      decoration: InputDecoration(labelText: label, isDense: true),
      onChanged: (v) => setState(() => onChanged(v.trim().isEmpty ? null : v)),
    ),
  );

  Widget _number(String label, num? value, ValueChanged<num?> onChanged, {String? hint}) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: TextFormField(
      key: ValueKey('$label-${identityHashCode(_selected)}'),
      initialValue: value?.toString() ?? '',
      keyboardType: TextInputType.number,
      decoration: InputDecoration(labelText: label, isDense: true, helperText: hint),
      onChanged: (v) => setState(() => onChanged(num.tryParse(v.trim()))),
    ),
  );

  Widget _check(String label, bool value, ValueChanged<bool> onChanged) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: CheckRow(label: label, value: value, onChanged: (v) => _edit(() => onChanged(v))),
  );

  Widget _choice<T>(String label, T value, Map<T, String> choices, ValueChanged<T> onChanged) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          children: [
            Expanded(child: Text(label, style: const TextStyle(fontSize: 14))),
            NaiDropdown<T>(
              value: value,
              items: choices.keys.toList(),
              itemLabel: (v) => choices[v]!,
              height: 34,
              onSelected: (v) => _edit(() => onChanged(v)),
            ),
          ],
        ),
      );

  List<Widget> _nodeActions(LayoutNode n, {bool unwrap = false}) {
    final parent = _parentOf(n);
    return [
      const Divider(height: 24, color: Palette.border),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton(
            onPressed: parent == null
                ? null
                : () => _edit(() {
                    final g = LayoutGroup(items: [n]);
                    parent[parent.indexOf(n)] = g;
                    _selected = g;
                  }),
            child: Text(tr.wrapGroup),
          ),
          if (n is LayoutElement)
            OutlinedButton(
              onPressed: parent == null
                  ? null
                  : () => _edit(() {
                      final r = LayoutRow(items: [n]);
                      parent[parent.indexOf(n)] = r;
                      _selected = r;
                    }),
              child: Text(tr.wrapRow),
            ),
          if (unwrap)
            OutlinedButton(
              onPressed: parent == null
                  ? null
                  : () => _edit(() {
                      final i = parent.indexOf(n);
                      final inner = switch (n) {
                        LayoutGroup g => g.items,
                        LayoutRow r => r.items,
                        _ => <LayoutNode>[],
                      };
                      parent
                        ..removeAt(i)
                        ..insertAll(i, inner);
                      _selected = null;
                    }),
              child: Text(tr.unwrap),
            ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(foregroundColor: Palette.danger),
            onPressed: _containsRequired(n) ? null : () => _remove(n),
            child: Text(_containsRequired(n) ? tr.cannotRemoveRequired : tr.remove),
          ),
        ],
      ),
    ];
  }

  List<Widget> _elementProps(LayoutElement e) {
    final info = elementInfo(e.id);
    final inRow = _parentOf(e) != null && _layout.columns.any((c) => _rowContaining(c.items, e));
    return [
      _heading(info?.name ?? e.id),
      Text(info?.description ?? '', style: const TextStyle(fontSize: 13, color: Palette.muted)),
      const SizedBox(height: 14),
      for (final o in info?.options ?? const <ElementOption>[])
        _choice<String>(
          o.label,
          (e.options[o.key] as String?) ?? o.defaultValue,
          o.choices,
          (v) => v == o.defaultValue ? e.options.remove(o.key) : e.options[o.key] = v,
        ),
      if (inRow) _number(tr.widthShare, e.flex, (v) => e.flex = v, hint: tr.widthShareHint),
      if (e.id == 'results-viewer')
        OutlinedButton.icon(
          icon: const Icon(Icons.tune, size: 16),
          label: Text(tr.editViewerToolbar),
          onPressed: _editBars,
        ),
      ..._nodeActions(e),
    ];
  }

  bool _rowContaining(List<LayoutNode> items, LayoutNode target) => items.any(
    (n) => switch (n) {
      LayoutRow r => r.items.any((x) => identical(x, target)),
      LayoutGroup g => _rowContaining(g.items, target),
      LayoutTabs t => t.tabs.any((tab) => _rowContaining(tab.items, target)),
      _ => false,
    },
  );

  List<Widget> _groupProps(LayoutGroup g) => [
    _heading(
      g.collapsible
          ? tr.collapsibleSection
          : g.title != null
          ? tr.section
          : tr.group,
    ),
    _text(tr.title, g.title == null ? null : layoutText(g.title), (v) => g.title = v),
    _check(tr.collapsible, g.collapsible, (v) => g.collapsible = v),
    if (g.collapsible) ...[
      _check(tr.startCollapsed, g.collapsed, (v) => g.collapsed = v),
      _check(tr.inlineTitle, g.inline, (v) => g.inline = v),
    ],
    _check(tr.scrollRemaining, g.scroll, (v) => g.scroll = v),
    _check(tr.padding, g.inset, (v) => g.inset = v),
    _choice<String>(tr.background, g.background ?? 'none', {
      'none': tr.none,
      'bg2': tr.panelColor,
    }, (v) => g.background = v == 'none' ? null : v),
    _number(tr.spacing, g.gap, (v) => g.gap = v),
    _number(tr.height, g.height, (v) => g.height = v),
    _number(tr.minHeight, g.minHeight, (v) => g.minHeight = v),
    _number(tr.maxHeight, g.maxHeight, (v) => g.maxHeight = v),
    _check(tr.resizeTop, g.dragTop, (v) => g.dragTop = v),
    _check(tr.resizeBottom, g.dragBottom, (v) => g.dragBottom = v),
    if (g.title != null)
      _choice<String>(tr.headerElements, g.headerElement ?? '', {
        '': tr.none,
        for (final e in layoutElements.where((e) => e.headerCapable)) e.id: e.name,
      }, (v) => g.headerElement = v.isEmpty ? null : v),
    ..._nodeActions(g, unwrap: true),
  ];

  List<Widget> _rowProps(LayoutRow r) => [
    _heading(tr.row),
    _number(tr.spacing, r.gap, (v) => r.gap = v),
    _choice<String>(tr.horizontalAlignment, r.justify ?? 'start', {
      'start': tr.alignLeft,
      'center': tr.center,
      'end': tr.alignRight,
      'space-between': tr.spaceBetween,
    }, (v) => r.justify = v == 'start' ? null : v),
    _choice<String>(tr.verticalAlignment, r.align ?? 'center', {
      'top': tr.top,
      'center': tr.center,
      'bottom': tr.bottom,
    }, (v) => r.align = v == 'center' ? null : v),
    _check(tr.navStyle, r.bar, (v) => r.bar = v),
    ..._nodeActions(r, unwrap: true),
  ];

  List<Widget> _tabsProps(LayoutTabs t) => [
    _heading(tr.tabs),
    for (final (i, tab) in t.tabs.indexed)
      Row(
        children: [
          Expanded(child: Text('${i + 1}. ${layoutText(tab.title)}')),
          FlatIconButton(
            icon: Icons.close,
            tooltip: tr.removeTab,
            onPressed: t.tabs.length <= 1 || tab.items.any(_containsRequired)
                ? null
                : () => _edit(() => t.tabs.removeAt(i)),
          ),
        ],
      ),
    const SizedBox(height: 8),
    OutlinedButton(
      onPressed: () => _edit(() => t.tabs.add(LayoutTab(title: tr.tabNumber(t.tabs.length + 1)))),
      child: Text(tr.addTab),
    ),
    ..._nodeActions(t),
  ];

  List<Widget> _tabProps(LayoutTab t) => [
    _heading(tr.tabPage),
    _text(tr.title, layoutText(t.title), (v) => t.title = v ?? ''),
    _choice<String>(tr.icon, t.icon ?? '', {
      '': tr.none,
      'prompt': tr.prompt,
      'img2img': tr.image,
      'person': tr.person,
      'vibe-transfer': 'Vibe',
      'reference': tr.reference,
      'settings': tr.settings,
    }, (v) => t.icon = v.isEmpty ? null : v),
  ];

  List<Widget> _panelProps(LayoutPanel p) {
    final cols = _layout.columns;
    final i = cols.indexOf(p);
    return [
      _heading(tr.panel),
      _text(tr.name, p.name == null ? null : layoutText(p.name), (v) => p.name = v),
      _number(tr.width, p.width, (v) => p.width = v ?? 320),
      _number(tr.minWidth, p.minWidth, (v) => p.minWidth = v),
      _number(tr.maxWidth, p.maxWidth, (v) => p.maxWidth = v),
      _number(
        tr.shrinkPriority,
        p.shrinkPriority,
        (v) => p.shrinkPriority = v,
        hint: tr.shrinkPriorityHint,
      ),
      _check(tr.collapsible, p.collapsible, (v) => p.collapsible = v),
      if (p.collapsible)
        _choice<String>(tr.collapsedStyle, p.collapseStyle ?? 'rail', {
          'rail': tr.narrowBar,
          'icon': tr.cornerIcon,
        }, (v) => p.collapseStyle = v),
      const Divider(height: 24, color: Palette.border),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton(
            onPressed: i <= 0 ? null : () => _edit(() => cols.insert(i - 1, cols.removeAt(i))),
            child: Text(tr.moveLeft),
          ),
          OutlinedButton(
            onPressed: i >= cols.length - 1
                ? null
                : () => _edit(() => cols.insert(i + 1, cols.removeAt(i))),
            child: Text(tr.moveRight),
          ),
          OutlinedButton(
            onPressed: () => _edit(
              () => cols.insert(i, LayoutPanel(id: 'panel-${cols.length + 1}', name: tr.panel)),
            ),
            child: Text(tr.addPanelLeft),
          ),
          OutlinedButton(
            onPressed: () => _edit(
              () => cols.insert(i + 1, LayoutPanel(id: 'panel-${cols.length + 1}', name: tr.panel)),
            ),
            child: Text(tr.addPanelRight),
          ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(foregroundColor: Palette.danger),
            onPressed: p.items.any(_containsRequired)
                ? null
                : () => _edit(() {
                    cols.remove(p);
                    _selected = null;
                  }),
            child: Text(tr.deleteColumn),
          ),
        ],
      ),
    ];
  }

  List<Widget> _stageProps(LayoutStage s) => [
    _heading(tr.stage),
    Text(tr.stageHint, style: TextStyle(fontSize: 13, color: Palette.muted)),
    const SizedBox(height: 12),
    OutlinedButton.icon(
      icon: const Icon(Icons.tune, size: 16),
      label: Text(tr.editViewerToolbar),
      onPressed: _editBars,
    ),
  ];

  Future<void> _editBars() async {
    final bars = await showDialog<ViewerBars>(
      context: context,
      builder: (_) => _BarsDialog(bars: ViewerBars.fromJson(barsOf(_layout).toJson())),
    );
    if (bars != null) _edit(() => setBars(_layout, bars));
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(left: 4),
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
    decoration: BoxDecoration(color: Palette.inset, borderRadius: BorderRadius.circular(3)),
    child: Text(text, style: const TextStyle(fontSize: 11, color: Palette.muted)),
  );
}

class _DragFeedback extends StatelessWidget {
  const _DragFeedback(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Material(
    color: Palette.raised,
    elevation: 6,
    borderRadius: BorderRadius.circular(6),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Text(label, style: const TextStyle(fontSize: 13, color: Palette.text)),
    ),
  );
}

/// 官网的「图片区工具条」编辑：上下左右四条，每条开头、中间、结尾三段，每段几组。
class _BarsDialog extends StatefulWidget {
  const _BarsDialog({required this.bars});

  final ViewerBars bars;

  @override
  State<_BarsDialog> createState() => _BarsDialogState();
}

class _BarsDialogState extends State<_BarsDialog> {
  late final ViewerBars _bars = widget.bars;

  static Map<String, String> get _sideNames => {
    'top': tr.topEdge,
    'bottom': tr.bottomEdge,
    'left': tr.left,
    'right': tr.right,
  };
  static Map<String, String> get _zoneNames => {
    'start': tr.start,
    'center': tr.middle,
    'end': tr.end,
  };

  ViewerBar _bar(String side) => _bars.sides.putIfAbsent(side, ViewerBar.new);

  @override
  Widget build(BuildContext context) {
    final placed = _bars.placed;
    return AlertDialog(
      insetPadding: const EdgeInsets.all(12),
      title: Text(context.l10n.viewerToolbar),
      content: SizedBox(
        width: 720,
        height: 560,
        child: ListView(
          children: [
            for (final side in viewerSides) ...[
              Wrap(
                spacing: 10,
                runSpacing: 6,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    context.l10n.toolbarSide(_sideNames[side]!),
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  if (side == 'top' || side == 'bottom')
                    NaiDropdown<String>(
                      value: _bar(side).overflow ?? 'menu',
                      items: const ['menu', 'wrap'],
                      itemLabel: (v) =>
                          v == 'wrap' ? context.l10n.wrapOverflow : context.l10n.menuOverflow,
                      height: 30,
                      onSelected: (v) =>
                          setState(() => _bar(side).overflow = v == 'menu' ? null : v),
                    ),
                  CheckRow(
                    label: context.l10n.onlyWithImage,
                    value: _bar(side).hideWithoutImage,
                    onChanged: (v) => setState(() => _bar(side).hideWithoutImage = v),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              for (final zone in viewerZones) _zoneRow(side, zone, placed),
              const Divider(height: 20, color: Palette.border),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => setState(() {
            final d = ViewerBars.defaults();
            _bars.sides
              ..clear()
              ..addAll(d.sides);
          }),
          child: Text(context.l10n.restoreDefaults),
        ),
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.l10n.cancel)),
        FilledButton(
          onPressed: () => Navigator.pop(context, _bars),
          child: Text(context.l10n.confirm),
        ),
      ],
    );
  }

  Widget _zoneRow(String side, String zone, Set<String> placed) {
    final groups = _bar(side).zones.putIfAbsent(zone, () => []);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 44,
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _zoneNames[zone]!,
                style: const TextStyle(fontSize: 13, color: Palette.muted),
              ),
            ),
          ),
          Expanded(
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final (gi, g) in groups.indexed)
                  Container(
                    padding: const EdgeInsets.fromLTRB(6, 3, 3, 3),
                    decoration: BoxDecoration(
                      color: Palette.panel,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: Palette.border, width: 0.8),
                    ),
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final (wi, w) in g.indexed)
                          InputChip(
                            label: Text(
                              viewerWidgetInfo(w)?.name ?? w,
                              style: const TextStyle(fontSize: 12),
                            ),
                            visualDensity: VisualDensity.compact,
                            onDeleted: () => setState(() {
                              g.removeAt(wi);
                              if (g.isEmpty) groups.removeAt(gi);
                            }),
                          ),
                        _addMenu(placed, (id) => setState(() => g.add(id))),
                      ],
                    ),
                  ),
                TextButton.icon(
                  icon: const Icon(Icons.add, size: 16),
                  label: Text(tr.newGroup),
                  onPressed: () => setState(() => groups.add([])),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _addMenu(Set<String> placed, ValueChanged<String> onAdd) {
    return MenuAnchor(
      menuChildren: [
        for (final w in viewerWidgets)
          MenuItemButton(
            onPressed: w.id != 'divider' && placed.contains(w.id) ? null : () => onAdd(w.id),
            child: Text(
              w.id != 'divider' && placed.contains(w.id) ? tr.alreadyPlaced(w.name) : w.name,
            ),
          ),
      ],
      builder: (context, menu, _) => FlatIconButton(
        icon: Icons.add,
        tooltip: tr.addOne,
        size: 26,
        iconSize: 15,
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
      ),
    );
  }
}

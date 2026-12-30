import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../core/settings.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
import 'import_flow.dart' show showMessage;
import 'prompt_field.dart';
import 'widgets.dart';

/// 官网的「提示词片段」面板：片段按分类排，可以拖动排序、拖进别的分类；
/// 点一下片段插到最后用过的提示词框里。另一个标签页是提示词框的两个开关。
Future<void> showPromptChunksDialog(BuildContext context, GenerateController c) => showDialog<void>(
  context: context,
  builder: (_) => Dialog(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 600, maxHeight: 680),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 12, 16),
        child: PromptChunksView(
          controller: c,
          onClose: () => Navigator.of(context).pop(),
          onInserted: () => Navigator.of(context).pop(),
        ),
      ),
    ),
  ),
);

/// 拖动中的东西：片段或分类。
sealed class _Drag {}

class _ChunkDrag extends _Drag {
  _ChunkDrag(this.chunk);
  final PromptChunk chunk;
}

class _CategoryDrag extends _Drag {
  _CategoryDrag(this.category);
  final ChunkCategory category;
}

/// 片段的颜色可选这些，也可以直接输十六进制。
const chunkSwatches = [
  '#6B7280',
  '#EF4444',
  '#F97316',
  '#EAB308',
  '#22C55E',
  '#14B8A6',
  '#3B82F6',
  '#6366F1',
  '#A855F7',
  '#EC4899',
  '#F5F3C2',
  '#FFFFFF',
];

/// 提示词片段管理视图：弹窗和手机窄屏的「片段」标签页共用。
class PromptChunksView extends StatefulWidget {
  const PromptChunksView({
    super.key,
    required this.controller,
    this.onClose,
    this.onInserted,
    this.showTabs = true,
  });

  final GenerateController controller;
  final VoidCallback? onClose;
  final VoidCallback? onInserted;
  final bool showTabs;

  @override
  State<PromptChunksView> createState() => _PromptChunksViewState();
}

class _PromptChunksViewState extends State<PromptChunksView> {
  int _tab = 0;

  GenerateController get _c => widget.controller;
  AppSettings get _s => _c.settings;

  void _changed() => setState(() {});

  Future<void> _editChunk([PromptChunk? chunk, String? categoryId]) async {
    final result = await showDialog<_ChunkEdit>(
      context: context,
      builder: (_) => _ChunkEditor(
        chunk: chunk,
        categoryId: chunk?.categoryId ?? categoryId,
        categories: _s.chunkCategories,
        taken: {
          for (final c in _s.chunks)
            if (c != chunk) c.label,
        },
      ),
    );
    if (result == null || !mounted) return;
    switch (result) {
      case _Delete():
        _c.deleteChunk(chunk!);
        showMessage(context, tr.snippetDeleted);
      case _Save(:final label, :final expansion, :final color, :final categoryId):
        final old = chunk?.label;
        final target =
            chunk ?? PromptChunk(label: label, expansion: expansion, categoryId: categoryId);
        final moved = chunk != null && chunk.categoryId != categoryId;
        target
          ..label = label
          ..expansion = expansion
          ..color = color;
        _c.saveChunk(target, oldLabel: old);
        if (moved) _c.moveChunk(target, categoryId);
        showMessage(context, tr.snippetSaved);
    }
    _changed();
  }

  Future<void> _editCategory([ChunkCategory? category]) async {
    final result = await showDialog<_ChunkEdit>(
      context: context,
      builder: (_) => _ChunkEditor(category: category, isCategory: true),
    );
    if (result == null || !mounted) return;
    switch (result) {
      case _Delete():
        _c.deleteChunkCategory(category!);
        showMessage(context, tr.categoryDeleted);
      case _Save(:final label, :final color):
        final target = category ?? ChunkCategory(label: label);
        target
          ..label = label
          ..color = color;
        _c.saveChunkCategory(target);
        showMessage(context, tr.categorySaved);
    }
    _changed();
  }

  Future<void> _deleteAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr.deleteSnippetsTitle),
        content: Text(tr.deleteSnippetsHint),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr.cancel)),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Palette.current.standard ? Palette.warning : Palette.danger,
              foregroundColor: Palette.onDanger,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr.deleteAll),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _c.deleteAllChunks();
    showMessage(context, tr.snippetsDeleted);
    _changed();
  }

  void _insert(PromptChunk chunk) {
    if (insertChunkReference(chunk.label)) {
      widget.onInserted?.call();
    } else {
      showMessage(context, tr.focusPromptFirst);
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget tab(int i, String label) => InkWell(
      onTap: () => setState(() => _tab = i),
      child: Container(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
        margin: const EdgeInsets.only(right: 16),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: _tab == i ? Palette.accent : Colors.transparent, width: 2),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: _tab == i ? Palette.text : Palette.muted,
          ),
        ),
      ),
    );

    if (!widget.showTabs) {
      return _chunksTab();
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            tab(0, context.l10n.promptChunks),
            tab(1, context.l10n.settings),
            const Spacer(),
            if (widget.onClose != null)
              FlatIconButton(
                icon: Icons.close,
                tooltip: context.l10n.close,
                onPressed: widget.onClose,
              ),
          ],
        ),
        const Divider(height: 1),
        const SizedBox(height: 12),
        Flexible(child: _tab == 0 ? _chunksTab() : _settingsTab()),
      ],
    );
  }

  Widget _settingsTab() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CheckRow(
          label: tr.disableSuggestions,
          value: !_s.tagSuggestions,
          onChanged: (v) {
            _s.tagSuggestions = !v;
            _c.settingsChanged();
            _changed();
          },
        ),
        const SizedBox(height: 8),
        CheckRow(
          label: tr.highlightWeights,
          value: _s.highlightEmphasis,
          onChanged: (v) {
            _s.highlightEmphasis = v;
            _c.settingsChanged();
            _changed();
          },
        ),
      ],
    );
  }

  Widget _chunksTab() {
    final categories = _s.chunkCategories;
    final empty = _s.chunks.isEmpty && categories.isEmpty;
    final content = <Widget>[
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          Text(tr.snippetsHint, style: TextStyle(fontSize: 12, color: Palette.muted)),
          Wrap(
            children: [
              TextButton.icon(
                icon: const Icon(Icons.create_new_folder_outlined, size: 16),
                label: Text(tr.newCategory),
                onPressed: () => _editCategory(),
              ),
              TextButton.icon(
                icon: const Icon(Icons.add, size: 16),
                label: Text(tr.newSnippet),
                onPressed: () => _editChunk(),
              ),
            ],
          ),
        ],
      ),
      const SizedBox(height: 8),
      if (empty)
        Padding(
          padding: EdgeInsets.symmetric(vertical: 32),
          child: Center(child: HintText(tr.emptySnippets)),
        )
      else ...[
        for (final cat in categories) _section(cat),
        _section(null),
      ],
      const SizedBox(height: 12),
      Row(
        children: [
          const Spacer(),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Palette.warning),
            onPressed: _s.chunks.isEmpty && categories.isEmpty ? null : _deleteAll,
            child: Text(tr.deleteAll),
          ),
        ],
      ),
    ];
    return ListView(
      key: const PageStorageKey('prompt-chunks'),
      shrinkWrap: true,
      primary: false,
      children: content,
    );
  }

  /// 一个分类（[category] 为空是「未分类」）：标题栏可以拖动排序、折叠、编辑；下面是片段。
  Widget _section(ChunkCategory? category) {
    final chunks = [
      for (final c in _s.chunks)
        if (c.categoryId == category?.id ||
            (category == null && !_s.chunkCategories.any((k) => k.id == c.categoryId)))
          c,
    ];
    final collapsed = category?.collapsed ?? false;
    final color = chunkColor(category?.color ?? defaultChunkColor);

    Widget header = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: Palette.inset,
        borderRadius: BorderRadius.circular(4),
        border: Border(left: BorderSide(color: color, width: 3)),
      ),
      child: Row(
        children: [
          if (category != null)
            InkWell(
              onTap: () => setState(() {
                category.collapsed = !category.collapsed;
                _c.settingsChanged();
              }),
              child: Icon(collapsed ? Icons.chevron_right : Icons.expand_more, size: 18),
            ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              category?.label ?? tr.uncategorized,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Text('${chunks.length}', style: TextStyle(fontSize: 12, color: Palette.faint)),
          if (category != null)
            FlatIconButton(
              icon: Icons.edit_outlined,
              iconSize: 14,
              size: 26,
              tooltip: tr.editCategory,
              onPressed: () => _editCategory(category),
            ),
          FlatIconButton(
            icon: Icons.add,
            iconSize: 14,
            size: 26,
            tooltip: tr.newSnippetHere,
            onPressed: () => _editChunk(null, category?.id),
          ),
        ],
      ),
    );
    if (category != null) {
      header = Draggable<_Drag>(
        data: _CategoryDrag(category),
        feedback: Material(
          color: Colors.transparent,
          child: Opacity(opacity: 0.8, child: SizedBox(width: 300, child: header)),
        ),
        child: header,
      );
    }

    // 拖到标题上：分类排到它前面；片段放进这个分类的最后。
    final headerTarget = DragTarget<_Drag>(
      onWillAcceptWithDetails: (d) => switch (d.data) {
        _CategoryDrag(category: final dragged) => dragged != category,
        _ChunkDrag() => true,
      },
      onAcceptWithDetails: (d) {
        switch (d.data) {
          case _CategoryDrag(category: final dragged):
            // 拖到「未分类」上就排到最后。
            _c.moveChunkCategory(dragged, category);
          case _ChunkDrag(:final chunk):
            _c.moveChunk(chunk, category?.id);
        }
        _changed();
      },
      builder: (context, candidates, _) => Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: candidates.isEmpty ? Colors.transparent : Palette.accent),
        ),
        child: header,
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          headerTarget,
          if (!collapsed)
            DragTarget<_Drag>(
              onWillAcceptWithDetails: (d) => d.data is _ChunkDrag,
              onAcceptWithDetails: (d) {
                _c.moveChunk((d.data as _ChunkDrag).chunk, category?.id);
                _changed();
              },
              builder: (context, candidates, _) => Container(
                constraints: const BoxConstraints(minHeight: 34),
                padding: const EdgeInsets.fromLTRB(4, 6, 4, 2),
                color: candidates.isEmpty ? null : Palette.hover.withValues(alpha: 0.4),
                child: chunks.isEmpty
                    ? Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          tr.emptyCategory,
                          style: TextStyle(
                            fontSize: 12,
                            fontStyle: FontStyle.italic,
                            color: Palette.faint,
                          ),
                        ),
                      )
                    : Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [for (final c in chunks) _chip(c, category)],
                      ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _chip(PromptChunk chunk, ChunkCategory? category) {
    final color = chunkColor(chunk.color);
    final body = Container(
      padding: const EdgeInsets.fromLTRB(8, 3, 2, 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(chunk.label, style: const TextStyle(fontSize: 13)),
          const SizedBox(width: 2),
          FlatIconButton(
            icon: Icons.edit_outlined,
            iconSize: 12,
            size: 22,
            tooltip: tr.editSnippet,
            onPressed: () => _editChunk(chunk),
          ),
        ],
      ),
    );
    return DragTarget<_Drag>(
      onWillAcceptWithDetails: (d) => d.data is _ChunkDrag && (d.data as _ChunkDrag).chunk != chunk,
      onAcceptWithDetails: (d) {
        _c.moveChunk((d.data as _ChunkDrag).chunk, category?.id, before: chunk);
        _changed();
      },
      builder: (context, candidates, _) => Draggable<_Drag>(
        data: _ChunkDrag(chunk),
        feedback: Material(
          color: Colors.transparent,
          child: Opacity(opacity: 0.85, child: body),
        ),
        childWhenDragging: Opacity(opacity: 0.3, child: body),
        child: Container(
          padding: EdgeInsets.only(left: candidates.isEmpty ? 0 : 3),
          decoration: candidates.isEmpty
              ? null
              : BoxDecoration(
                  border: Border(left: BorderSide(color: Palette.accent, width: 2)),
                ),
          child: Tooltip(
            message: chunk.expansion,
            waitDuration: const Duration(milliseconds: 500),
            child: InkWell(onTap: () => _insert(chunk), child: body),
          ),
        ),
      ),
    );
  }
}

sealed class _ChunkEdit {}

class _Delete extends _ChunkEdit {}

class _Save extends _ChunkEdit {
  _Save(this.label, this.expansion, this.color, this.categoryId);
  final String label;
  final String expansion;
  final String color;
  final String? categoryId;
}

/// 新建 / 编辑片段（名字、内容、分类、颜色）或分类（名字、颜色）。
class _ChunkEditor extends StatefulWidget {
  const _ChunkEditor({
    this.chunk,
    this.category,
    this.categoryId,
    this.categories = const [],
    this.taken = const {},
    this.isCategory = false,
  });

  final PromptChunk? chunk;
  final ChunkCategory? category;
  final String? categoryId;
  final List<ChunkCategory> categories;
  final Set<String> taken;
  final bool isCategory;

  @override
  State<_ChunkEditor> createState() => _ChunkEditorState();
}

class _ChunkEditorState extends State<_ChunkEditor> {
  late final _name = TextEditingController(
    text: widget.chunk?.label ?? widget.category?.label ?? '',
  );
  late final _content = TextEditingController(text: widget.chunk?.expansion ?? '');
  late final _hex = TextEditingController(text: _color);
  late String _color = widget.chunk?.color ?? widget.category?.color ?? defaultChunkColor;
  late String? _categoryId = widget.categories.any((c) => c.id == widget.categoryId)
      ? widget.categoryId
      : null;

  bool get _existing => widget.chunk != null || widget.category != null;

  @override
  void dispose() {
    _name.dispose();
    _content.dispose();
    _hex.dispose();
    super.dispose();
  }

  String? get _problem {
    final n = _name.text.trim();
    if (n.isEmpty) return tr.nameRequired;
    if (widget.isCategory) return null;
    if (n.contains('!')) return tr.invalidSnippetName;
    if (widget.taken.contains(n)) return tr.duplicateSnippet;
    if (_content.text.trim().isEmpty) return tr.contentRequired;
    return null;
  }

  void _setColor(String hex) => setState(() {
    _color = hex.toUpperCase();
    if (_hex.text.toUpperCase() != _color) _hex.text = _color;
  });

  @override
  Widget build(BuildContext context) {
    final problem = _problem;
    final available = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom;
    final compact = available < 330;
    final title = widget.isCategory
        ? (_existing ? context.l10n.editCategory : context.l10n.newCategory)
        : (_existing ? context.l10n.editSnippet : context.l10n.newSnippet);
    Widget label(String text) => Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 4),
      child: Text(text, style: TextStyle(fontSize: 13, color: Palette.muted)),
    );
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      scrollable: true,
      title: compact ? null : Text(title),
      contentPadding: compact ? const EdgeInsets.fromLTRB(16, 0, 16, 8) : null,
      actionsPadding: compact ? const EdgeInsets.symmetric(horizontal: 8, vertical: 2) : null,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!compact) label(context.l10n.name) else const SizedBox(height: 10),
            TextField(
              controller: _name,
              autofocus: !_existing,
              decoration: InputDecoration(
                hintText: widget.isCategory
                    ? context.l10n.categoryName
                    : context.l10n.snippetNameExample,
              ),
              onChanged: (_) => setState(() {}),
            ),
            if (!widget.isCategory) ...[
              label(context.l10n.content),
              TextField(
                controller: _content,
                minLines: 3,
                maxLines: 8,
                decoration: InputDecoration(hintText: context.l10n.snippetContent),
                onChanged: (_) => setState(() {}),
              ),
              label(context.l10n.category),
              NaiDropdown<String?>(
                value: _categoryId,
                items: [null, for (final c in widget.categories) c.id],
                itemLabel: (id) => id == null
                    ? context.l10n.uncategorized
                    : widget.categories.firstWhere((c) => c.id == id).label,
                onSelected: (id) => setState(() => _categoryId = id),
              ),
            ],
            label(context.l10n.color),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final hex in chunkSwatches)
                  InkWell(
                    onTap: () => _setColor(hex),
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: chunkColor(hex),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: _color == hex ? Palette.accent : Palette.border,
                          width: _color == hex ? 2 : 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: chunkColor(_color),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 110,
                  child: TextField(
                    controller: _hex,
                    decoration: const InputDecoration(isDense: true, hintText: '#RRGGBB'),
                    onChanged: (v) {
                      final hex = v.startsWith('#') ? v : '#$v';
                      if (isChunkColor(hex)) setState(() => _color = hex.toUpperCase());
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        if (_existing)
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Palette.warning),
            onPressed: () => Navigator.of(context).pop<_ChunkEdit>(_Delete()),
            child: Text(context.l10n.delete),
          ),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.l10n.cancel)),
        FilledButton(
          onPressed: problem != null
              ? null
              : () => Navigator.of(context).pop<_ChunkEdit>(
                  _Save(_name.text.trim(), _content.text.trim(), _color, _categoryId),
                ),
          child: Text(problem ?? context.l10n.save),
        ),
      ],
    );
  }
}

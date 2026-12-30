import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../app/app_menu.dart';
import '../../app/palette.dart';
import '../../app/phone_layout.dart';
import '../../core/touch.dart';
import '../../core/image_store.dart';
import '../../core/save_location.dart';
import '../../l10n/language.dart';
import '../generate/generate_controller.dart';
import '../generate/import_flow.dart'
    show clipboardFiles, focusInTextField, isCopyKey, isPasteKey, pickFromAlbum, showMessage;
import '../generate/widgets.dart';
import 'gallery_controller.dart';
import 'gallery_detail.dart';
import 'gallery_index.dart';
import 'gallery_viewer.dart';
import 'justified_layout.dart';
import 'thumbnails.dart';

part 'gallery_grid.dart';

/// 图库页：左边范围（全部、收藏、文件夹、日期），中间按天分组的缩略图，右边选中那张的参数。
///
/// 点一下选中，Ctrl+点加减、Shift+点选一段，双击或回车看大图；← → 换图，Delete 移到回收站，
/// Ctrl+A 全选，Ctrl+C 复制选中的一张，Esc 取消多选。图片可以直接拖进来、Ctrl+V 粘贴，或者点「添加图片」选。
class GalleryPage extends StatefulWidget {
  const GalleryPage({
    super.key,
    required this.gallery,
    required this.controller,
    required this.onOpenGenerate,
    required this.onOpenDirector,
    this.onPickImage,
    this.active = true,
  });

  final GalleryController gallery;
  final GenerateController controller;
  final VoidCallback onOpenGenerate;
  final VoidCallback onOpenDirector;

  /// 从参考图面板进来时点一下就选图，普通图库仍然打开大图。
  final ValueChanged<String>? onPickImage;
  final bool active;

  @override
  State<GalleryPage> createState() => _GalleryPageState();
}

class _GalleryPageState extends State<GalleryPage> {
  late final _search = TextEditingController(text: widget.gallery.query);
  final _focus = FocusNode(debugLabel: 'gallery');
  final _gridKey = GlobalKey<_GalleryGridState>();

  /// 自己判断双击（用 onDoubleTap 的话单击要等一会儿才生效）。
  String? _lastTap;
  DateTime _lastTapTime = DateTime(0);

  GalleryController get _g => widget.gallery;

  @override
  void initState() {
    super.initState();
    if (!_g.loaded && !_g.loading) _g.refresh();
    HardwareKeyboard.instance.addHandler(_onClipboard);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onClipboard);
    _search.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// 正拖着文件停在图库上面。
  bool _dragging = false;

  /// 能不能往图库里加图：在图库页、没开着别的窗口、不是来选参考图的。
  bool get _canAdd =>
      mounted &&
      widget.active &&
      widget.onPickImage == null &&
      (ModalRoute.of(context)?.isCurrent ?? true);

  /// 焦点不在搜索框或选中的文字里时，Ctrl+V 把图片加进图库，Ctrl+C 复制选中的那一张。
  bool _onClipboard(KeyEvent event) {
    if (!_canAdd || focusInTextField()) return false;
    if (isCopyKey(event)) {
      final items = _g.selection;
      if (items.length != 1) return false;
      copyGalleryImage(context, widget.controller, items.single);
      return true;
    }
    if (!isPasteKey(event)) return false;
    _paste();
    return true;
  }

  Future<void> _paste() async {
    final files = await clipboardFiles();
    if (!mounted) return;
    if (files.isEmpty) return showMessage(context, tr.noClipboardImage);
    await _addImages(files);
  }

  Future<void> _pickImages() async {
    if (Platform.isAndroid) {
      await pickFromAlbum<void>(context, multiple: true, use: _addImages);
      return;
    }
    await _addImages(
      await openFiles(
        acceptedTypeGroups: [
          XTypeGroup(label: tr.image, extensions: [...galleryExtensions]),
        ],
      ),
    );
  }

  Future<void> _addImages(List<XFile> files) async {
    if (files.isEmpty) return;
    final (:added, :failed) = await _g.addImages(files);
    if (!mounted) return;
    showMessage(
      context,
      [
        if (added > 0) tr.galleryImagesAdded(added),
        if (failed > 0) tr.galleryImagesFailed(failed),
        if (added + failed == 0) tr.galleryImagesExist,
      ].join('\n'),
    );
    // 等新图排好了再滚过去。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final item = _g.focused;
      if (mounted && item != null) _gridKey.currentState?.reveal(item);
    });
  }

  Future<void> _openViewer() async {
    final item = _g.focused;
    if (item == null) return;
    _g.focus(item);
    // 看大图时翻到哪张，后面的缩略图就跟着滚到哪张，关掉时飞得回去。
    void follow() => WidgetsBinding.instance.addPostFrameCallback((_) {
      final item = _g.focused;
      if (mounted && item != null) _gridKey.currentState?.reveal(item, jump: true);
    });
    _g.addListener(follow);
    await openGalleryViewer(
      context,
      gallery: _g,
      controller: widget.controller,
      onOpenGenerate: widget.onOpenGenerate,
      onOpenDirector: widget.onOpenDirector,
    );
    _g.removeListener(follow);
  }

  void _startSelection(GalleryItem item) {
    _focus.requestFocus();
    if (_g.hasExplicitSelection) {
      _g.tap(item, toggle: true);
    } else {
      _g.startSelection(item);
    }
  }

  Widget _selectionBar() {
    final items = _g.selection;
    final favorite = items.every(_g.isFavorite);
    return ColoredBox(
      color: Palette.panel,
      child: Row(
        children: [
          IconButton(
            tooltip: tr.deselect,
            icon: const Icon(Icons.close),
            onPressed: _g.clearSelection,
          ),
          Expanded(
            child: Text(
              tr.selectedImages(items.length),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            tooltip: tr.selectAll,
            icon: const Icon(Icons.select_all),
            onPressed: _g.selectAll,
          ),
          IconButton(
            tooltip: favorite ? tr.unfavorite : tr.favorite,
            icon: Icon(favorite ? Icons.star : Icons.star_outline),
            onPressed: () => toggleFavoriteIn(context, _g, items),
          ),
          IconButton(
            tooltip: tr.moveToTrash,
            icon: const Icon(Icons.delete_outline),
            onPressed: () => deleteFromGallery(context, _g, widget.controller, items),
          ),
        ],
      ),
    );
  }

  void _tap(GalleryItem item) {
    if (widget.onPickImage case final pick?) {
      FocusScope.of(context).unfocus();
      pick(item.path);
      return;
    }
    _focus.requestFocus();
    if (_narrow && _g.hasExplicitSelection) {
      _g.tap(item, toggle: true);
      return;
    }
    final keys = HardwareKeyboard.instance;
    final toggle = keys.isControlPressed || keys.isMetaPressed;
    final range = keys.isShiftPressed;
    final now = DateTime.now();
    final key = galleryPathKey(item.path);
    final isDouble =
        !toggle &&
        !range &&
        _lastTap == key &&
        now.difference(_lastTapTime) < const Duration(milliseconds: 350);
    _lastTap = key;
    _lastTapTime = now;
    _g.tap(item, toggle: toggle, range: range);
    // 窄到右边没有详情栏时（手机），点一下就看大图。
    if (isDouble || (_narrow && !toggle && !range)) _openViewer();
  }

  /// 右边放不下详情栏。
  bool _narrow = false;

  void _step(int delta) {
    final item = _g.step(delta);
    if (item != null) _gridKey.currentState?.reveal(item);
  }

  /// ↑ ↓：换到上一行或下一行里横着离得最近的那张。
  void _stepRow(int dir) {
    final grid = _gridKey.currentState;
    final current = _g.focused;
    if (grid == null || current == null) {
      _step(dir);
      return;
    }
    final item = grid.beside(current, dir);
    if (item == null) return;
    _g.focus(item);
    grid.reveal(item);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!widget.active || (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    if (key == LogicalKeyboardKey.arrowLeft) {
      _step(-1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _step(1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _stepRow(-1);
    } else if (key == LogicalKeyboardKey.arrowDown) {
      _stepRow(1);
    } else if (key == LogicalKeyboardKey.enter && event is KeyDownEvent) {
      if (widget.onPickImage == null) {
        _openViewer();
      } else if (_g.focused case final item?) {
        _tap(item);
      }
    } else if (widget.onPickImage != null) {
      if (key != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
      widget.onOpenGenerate();
    } else if (key == LogicalKeyboardKey.delete && event is KeyDownEvent) {
      deleteFromGallery(context, _g, widget.controller, _g.selection);
    } else if (key == LogicalKeyboardKey.keyA && ctrl && event is KeyDownEvent) {
      _g.selectAll();
    } else if (key == LogicalKeyboardKey.escape && event is KeyDownEvent) {
      _g.clearSelection();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _g,
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final picking = widget.onPickImage != null;
          final phone = picking || usePhoneWorkspace(MediaQuery.sizeOf(context), width);
          final sidebar = !phone && width >= 900;
          final detail = !phone && width >= 640;
          _narrow = !detail;
          final page = ColoredBox(
            color: Palette.background,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (sidebar) SizedBox(width: 220, child: _Sidebar(gallery: _g)),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!picking && _narrow && _g.hasExplicitSelection)
                        _selectionBar()
                      else
                        _Toolbar(
                          gallery: _g,
                          search: _search,
                          compact: !sidebar,
                          onCancelPick: picking ? widget.onOpenGenerate : null,
                          onAdd: picking ? null : _pickImages,
                        ),
                      Expanded(
                        child: Focus(focusNode: _focus, onKeyEvent: _onKey, child: _grid()),
                      ),
                    ],
                  ),
                ),
                if (detail)
                  SizedBox(
                    width: width >= 1200 ? 340 : 300,
                    child: GalleryDetail(
                      gallery: _g,
                      controller: widget.controller,
                      onOpenGenerate: widget.onOpenGenerate,
                      onOpenDirector: widget.onOpenDirector,
                    ),
                  ),
              ],
            ),
          );
          return DropTarget(
            enable: _canAdd,
            onDragEntered: (_) => setState(() => _dragging = true),
            onDragExited: (_) => setState(() => _dragging = false),
            onDragDone: (details) {
              setState(() => _dragging = false);
              if (_canAdd) _addImages(details.files);
            },
            child: Stack(
              children: [
                Positioned.fill(child: page),
                if (_dragging) const Positioned.fill(child: DropHint()),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _grid() {
    if (!_g.loaded) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_g.total == 0) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.photo_library_outlined, size: 40, color: Palette.raised),
              const SizedBox(height: 12),
              Text(tr.emptyGallery, style: TextStyle(color: Palette.muted)),
              const SizedBox(height: 4),
              if (touchOnly)
                HintText(tr.emptyGalleryHint, color: Palette.faint)
              else
                HintText(_g.imageStore.root.path, color: Palette.faint),
            ],
          ),
        ),
      );
    }
    final days = _g.days;
    if (days.isEmpty) {
      return Center(
        child: Text(tr.noMatches, style: TextStyle(color: Palette.muted)),
      );
    }
    return _GalleryGrid(
      key: _gridKey,
      gallery: _g,
      controller: widget.controller,
      picking: widget.onPickImage != null,
      onTap: _tap,
      onLongPress: _narrow && widget.onPickImage == null ? _startSelection : null,
    );
  }
}

/// 顶上一条：搜索、按模型和方式筛、排序、缩略图大小、刷新。放不下时换行。
class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.gallery,
    required this.search,
    required this.compact,
    this.onCancelPick,
    this.onAdd,
  });

  final bool compact;
  final VoidCallback? onCancelPick;

  /// 「添加图片」；来选参考图时没有。
  final VoidCallback? onAdd;

  final GalleryController gallery;
  final TextEditingController search;

  void _showFilters(BuildContext context) {
    FocusScope.of(context).unfocus();
    final g = gallery;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.85,
        child: ListenableBuilder(
          listenable: g,
          builder: (context, _) => Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.l10n.filterGallery,
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        g.scope = const GalleryScope.all();
                        g.model = null;
                        g.kind = null;
                        search.clear();
                        g.query = '';
                      },
                      child: Text(context.l10n.reset),
                    ),
                    IconButton(
                      tooltip: context.l10n.closeFilters,
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: _Sidebar(
                  gallery: g,
                  header: [
                    Wrap(spacing: 8, runSpacing: 8, children: _filters(44)),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        const SizedBox(width: 10),
                        const Icon(Icons.photo_size_select_large, size: 18),
                        const SizedBox(width: 8),
                        Text(context.l10n.thumbnailSize),
                        Expanded(child: _sizeSlider()),
                      ],
                    ),
                    const Divider(),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(10),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(context.l10n.showImages(g.visible.length)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _filters(double height) => [
    NaiDropdown<ImageModel?>(
      value: gallery.model,
      items: [null, ...gallery.models],
      itemLabel: (m) => m?.label ?? tr.allModels,
      height: height,
      onSelected: (m) => gallery.model = m,
    ),
    NaiDropdown<GalleryKind?>(
      value: gallery.kind,
      items: const [null, ...GalleryKind.values],
      itemLabel: (k) => k?.label ?? tr.allMethods,
      height: height,
      onSelected: (k) => gallery.kind = k,
    ),
  ];

  Widget _sizeSlider() => _SizeSlider(gallery: gallery);

  @override
  Widget build(BuildContext context) {
    final g = gallery;
    return Container(
      padding: compact ? const EdgeInsets.all(6) : const EdgeInsets.fromLTRB(16, 10, 12, 10),
      decoration: BoxDecoration(
        color: touchOnly ? Palette.panel : null,
        border: Border(bottom: BorderSide(color: Palette.border)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final searchBox = SizedBox(
            width: width < 900 ? 230 : 300,
            child: TextField(
              controller: search,
              onChanged: (v) => g.query = v,
              decoration: InputDecoration(
                hintText: onCancelPick != null
                    ? context.l10n.selectReference
                    : compact
                    ? context.l10n.searchGallery
                    : context.l10n.gallerySearchHint,
                prefixIcon: const Icon(Icons.search, size: 18),
                prefixIconConstraints: const BoxConstraints(minWidth: 34),
                suffixIcon: g.query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: context.l10n.clear,
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: () {
                          search.clear();
                          g.query = '';
                        },
                      ),
              ),
            ),
          );
          final filters = _filters(32);
          final sizeSlider = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.photo_size_select_large, size: 16, color: Palette.faint),
              SizedBox(width: 110, child: _sizeSlider()),
            ],
          );
          final actions = [
            if (onAdd != null)
              FlatIconButton(
                icon: Icons.add_photo_alternate_outlined,
                size: compact ? 44 : 32,
                tooltip: context.l10n.addImages,
                onPressed: onAdd,
              ),
            FlatIconButton(
              icon: g.newestFirst ? Icons.arrow_downward : Icons.arrow_upward,
              size: compact ? 44 : 32,
              tooltip: g.newestFirst ? context.l10n.newestFirst : context.l10n.oldestFirst,
              onPressed: () => g.newestFirst = !g.newestFirst,
            ),
            if (g.loading)
              const SizedBox(
                width: 32,
                height: 32,
                child: Padding(
                  padding: EdgeInsets.all(8),
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              FlatIconButton(
                icon: Icons.refresh,
                size: compact ? 44 : 32,
                tooltip: context.l10n.refreshFolders,
                onPressed: g.refresh,
              ),
          ];
          final menu = onCancelPick != null
              ? FlatIconButton(
                  icon: Icons.arrow_back,
                  tooltip: context.l10n.backToReferences,
                  size: 44,
                  iconSize: 22,
                  onPressed: onCancelPick,
                )
              : AppMenuButton.maybe(context, size: compact ? 44 : 32);
          if (compact) {
            final active = g.scope != const GalleryScope.all() || g.model != null || g.kind != null;
            return Row(
              children: [
                ?menu,
                Expanded(child: searchBox),
                if (width > 460) ...[
                  const SizedBox(width: 8),
                  HintText(context.l10n.imageCount(g.visible.length), color: Palette.faint),
                ],
                IconButton(
                  tooltip: context.l10n.filterGallery,
                  onPressed: () => _showFilters(context),
                  icon: Badge(isLabelVisible: active, child: const Icon(Icons.tune, size: 20)),
                ),
                ...actions,
              ],
            );
          }
          if (width < 820 || MediaQuery.textScalerOf(context).scale(14) > 16) {
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ?menu,
                searchBox,
                ...filters,
                HintText(context.l10n.imageCount(g.visible.length), color: Palette.faint),
                sizeSlider,
                ...actions,
              ],
            );
          }
          return Row(
            children: [
              if (menu != null) ...[menu, const SizedBox(width: 8)],
              searchBox,
              const SizedBox(width: 8),
              filters[0],
              const SizedBox(width: 8),
              filters[1],
              const Spacer(),
              HintText(context.l10n.imageCount(g.visible.length), color: Palette.faint),
              const SizedBox(width: 8),
              sizeSlider,
              ...actions,
            ],
          );
        },
      ),
    );
  }
}

class _SizeSlider extends StatefulWidget {
  const _SizeSlider({required this.gallery});

  final GalleryController gallery;

  @override
  State<_SizeSlider> createState() => _SizeSliderState();
}

class _SizeSliderState extends State<_SizeSlider> {
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final g = widget.gallery;
    return Listener(
      onPointerDown: (_) => _dragging = false,
      onPointerMove: (_) => _dragging = true,
      child: ValueListenableBuilder(
        valueListenable: g.thumbnailSize,
        builder: (_, value, _) => Slider(
          value: value.size.toDouble(),
          min: 96,
          max: 320,
          onChanged: (v) {
            // 点击轨道时直接滑到新位置，不先放大再重排。
            if (_dragging) g.setThumbSize(v.round(), save: false);
          },
          onChangeEnd: (v) {
            _dragging = false;
            g.setThumbSize(v.round());
          },
        ),
      ),
    );
  }
}

/// 左边栏：全部、收藏、文件夹，再按月份和日期。
class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.gallery, this.header = const []});

  final List<Widget> header;

  final GalleryController gallery;

  Future<void> _addFolder(BuildContext context) async {
    final path = await getDirectoryPath(confirmButtonText: tr.addToGallery);
    if (path == null) return;
    if (!gallery.addFolder(path) && context.mounted) {
      showMessage(context, tr.folderAlreadyAdded);
    }
  }

  @override
  Widget build(BuildContext context) {
    final g = gallery;
    final scope = g.scope;
    final months = g.months;
    String folderName(String path) {
      final parts = path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty);
      return parts.isEmpty ? path : parts.last;
    }

    return Container(
      decoration: BoxDecoration(
        color: Palette.panel,
        border: Border(right: BorderSide(color: Palette.border)),
      ),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(10, 14, 10, 14),
        children: [
          ...header,
          _SideItem(
            icon: Icons.photo_library_outlined,
            label: context.l10n.all,
            count: g.total,
            selected: scope.kind == ScopeKind.all,
            onTap: () => g.choosePlace(const GalleryScope.all()),
          ),
          _SideItem(
            icon: Icons.star_outline,
            label: context.l10n.favorites,
            count: g.favoriteCount,
            tooltip: g.favoritesPath,
            selected: scope.kind == ScopeKind.favorites,
            onTap: () => g.choosePlace(const GalleryScope.favorites()),
            trailing: canOpenFolders
                ? FlatIconButton(
                    icon: Icons.folder_open_outlined,
                    tooltip: context.l10n.openFavoritesFolder,
                    size: 24,
                    iconSize: 14,
                    onPressed: () => openFolder(Directory(g.favoritesPath)),
                  )
                : null,
          ),
          _SideLabel(context.l10n.folder),
          _SideItem(
            icon: Icons.folder_outlined,
            label: context.l10n.saveFolder,
            tooltip: g.imageStore.root.path,
            selected: scope.samePlace(GalleryScope.folder(g.imageStore.root.path)),
            onTap: () => g.choosePlace(GalleryScope.folder(g.imageStore.root.path)),
          ),
          for (final f in g.settings.galleryFolders)
            _SideItem(
              icon: Icons.folder_outlined,
              label: folderName(f),
              tooltip: f,
              selected: scope.samePlace(GalleryScope.folder(f)),
              onTap: () => g.choosePlace(GalleryScope.folder(f)),
              trailing: FlatIconButton(
                icon: Icons.close,
                tooltip: context.l10n.removeFolderHint,
                size: 24,
                iconSize: 14,
                onPressed: () => g.removeFolder(f),
              ),
            ),
          if (canPickFolders)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _addFolder(context),
                icon: Icon(Icons.add, size: 18, color: Palette.muted),
                label: Text(context.l10n.addFolder, style: TextStyle(color: Palette.muted)),
              ),
            ),
          if (months.isNotEmpty) _SideLabel(context.l10n.date),
          for (final m in months) ...[
            _SideItem(
              label: context.l10n.yearMonth(m.month.year, m.month.month),
              count: m.count,
              selected: scope.day == null && scope.month == m.month,
              onTap: () => g.chooseMonth(m.month),
            ),
            if (scope.month == m.month)
              for (final d in g.daysOf(m.month))
                _SideItem(
                  label: context.l10n.monthDay(d.day.month, d.day.day),
                  count: d.count,
                  indent: true,
                  selected: scope.day == d.day,
                  onTap: () => g.chooseDay(d.day),
                ),
          ],
        ],
      ),
    );
  }
}

class _SideLabel extends StatelessWidget {
  const _SideLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 16, 10, 6),
    child: Text(text, style: TextStyle(fontSize: 12, color: Palette.faint)),
  );
}

class _SideItem extends StatelessWidget {
  const _SideItem({
    this.icon,
    required this.label,
    this.count,
    required this.selected,
    required this.onTap,
    this.indent = false,
    this.tooltip,
    this.trailing,
  });

  final IconData? icon;
  final String label;
  final int? count;
  final bool selected;
  final VoidCallback onTap;
  final bool indent;
  final String? tooltip;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final color = selected ? Palette.text : Palette.muted;
    Widget row = Material(
      color: selected ? Palette.raised : Colors.transparent,
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            indent ? 26 : 10,
            touchOnly ? 13 : 7,
            trailing == null ? 10 : 4,
            touchOnly ? 13 : 7,
          ),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 17, color: selected ? Palette.accent : Palette.muted),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: indent ? 13 : 14, color: color),
                ),
              ),
              if (count != null)
                Text('$count', style: TextStyle(fontSize: 12, color: Palette.faint)),
              ?trailing,
            ],
          ),
        ),
      ),
    );
    if (tooltip != null) row = Tooltip(message: tooltip, child: row);
    return Padding(padding: const EdgeInsets.only(bottom: 2), child: row);
  }
}

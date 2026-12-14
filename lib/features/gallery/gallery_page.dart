import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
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
import '../generate/import_flow.dart' show showMessage;
import '../generate/widgets.dart';
import 'gallery_controller.dart';
import 'gallery_detail.dart';
import 'gallery_index.dart';
import 'gallery_viewer.dart';
import 'justified_layout.dart';
import 'thumbnails.dart';

/// 图库页：左边范围（全部、收藏、日期、文件夹），中间按天分组的缩略图，右边选中那张的参数。
///
/// 点一下选中，Ctrl+点加减、Shift+点选一段，双击或回车看大图；← → 换图，Delete 移到回收站，
/// Ctrl+A 全选，Esc 取消多选。
class GalleryPage extends StatefulWidget {
  const GalleryPage({
    super.key,
    required this.gallery,
    required this.controller,
    required this.onOpenGenerate,
    this.onPickImage,
    this.active = true,
  });

  final GalleryController gallery;
  final GenerateController controller;
  final VoidCallback onOpenGenerate;

  /// 从参考图面板进来时点一下就选图，普通图库仍然打开大图。
  final ValueChanged<String>? onPickImage;
  final bool active;

  @override
  State<GalleryPage> createState() => _GalleryPageState();
}

class _GalleryPageState extends State<GalleryPage> {
  late final _search = TextEditingController(text: widget.gallery.query);
  final _focus = FocusNode(debugLabel: 'gallery');
  final _scroll = ScrollController();

  /// 自己判断双击（用 onDoubleTap 的话单击要等一会儿才生效）。
  String? _lastTap;
  DateTime _lastTapTime = DateTime(0);

  _GridLayout? _layout;

  GalleryController get _g => widget.gallery;

  @override
  void initState() {
    super.initState();
    if (!_g.loaded && !_g.loading) _g.refresh();
  }

  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _openViewer() async {
    if (_g.focused == null) return;
    await openGalleryViewer(
      context,
      gallery: _g,
      controller: widget.controller,
      onOpenGenerate: widget.onOpenGenerate,
    );
    // 看大图时翻到了别的图，回来时滚到那张。
    final item = _g.focused;
    if (mounted && item != null) _reveal(item);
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
    if (item != null) _reveal(item);
  }

  /// ↑ ↓：换到上一行或下一行里横着离得最近的那张。
  void _stepRow(int dir) {
    final layout = _layout;
    final current = _g.focused;
    final r = current == null ? null : layout?.rowOf[galleryPathKey(current.path)];
    if (layout == null || current == null || r == null) {
      _step(dir);
      return;
    }
    final center = (layout.entries[r] as _ThumbRow).centerOf(current);
    var j = r + dir;
    while (j >= 0 && j < layout.entries.length && layout.entries[j] is! _ThumbRow) {
      j += dir;
    }
    if (j < 0 || j >= layout.entries.length) return;
    final item = (layout.entries[j] as _ThumbRow).nearest(center);
    _g.focus(item);
    _reveal(item);
  }

  /// 那张不在视野里时滚过去（在一天的第一行时连日期一起露出来）。
  void _reveal(GalleryItem item) {
    final layout = _layout;
    final r = layout?.rowOf[galleryPathKey(item.path)];
    if (layout == null || r == null || !_scroll.hasClients) return;
    final pos = _scroll.position;
    final top = layout.offsets[r > 0 && layout.entries[r - 1] is _DayHeader ? r - 1 : r];
    final bottom = layout.offsets[r] + layout.extents[r];
    double? to;
    if (top < pos.pixels) {
      to = top;
    } else if (bottom > pos.pixels + pos.viewportDimension) {
      to = bottom - pos.viewportDimension;
    }
    if (to == null) return;
    _scroll.animateTo(
      to.clamp(pos.minScrollExtent, pos.maxScrollExtent),
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
    );
  }

  /// 按现在的宽度和行高排好。只是宽度或行高变了时，保持最上面那行还在最上面。
  _GridLayout _layoutFor(List<GalleryDay> days, double width, double target) {
    final old = _layout;
    if (old != null && identical(old.days, days) && old.width == width && old.target == target) {
      return old;
    }
    final layout = _GridLayout(days, width: width, target: target);
    if (old != null && identical(old.days, days) && _scroll.hasClients) {
      final pos = _scroll.position;
      var from = old.entryAt(pos.pixels);
      if (from != null) {
        // 最上面那行露出来不到一半时，看下一行。
        if (old.offsets[from] + old.extents[from] / 2 < pos.pixels &&
            from + 1 < old.entries.length) {
          from++;
        }
        // 那行（它最左边那张所在的行）在屏幕上的高度不变。
        final key = old.keys[from];
        final to = layout.indexOfKey[key] ?? layout.rowOf[key];
        if (to != null) {
          pos.correctPixels(max(0, layout.offsets[to] - (old.offsets[from] - pos.pixels)));
        }
      }
    }
    return _layout = layout;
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
          return ColoredBox(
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
                      onOpenViewer: _openViewer,
                    ),
                  ),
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
              const Icon(Icons.photo_library_outlined, size: 40, color: Palette.raised),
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
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final now = DateTime.now();
    final multi = _g.hasExplicitSelection;
    return LayoutBuilder(
      builder: (context, constraints) {
        final layout = _layoutFor(
          days,
          max(40, constraints.maxWidth - 2 * _GridLayout.padding),
          _g.thumbSize.toDouble(),
        );
        return Scrollbar(
          controller: _scroll,
          child: CustomScrollView(
            controller: _scroll,
            scrollCacheExtent: const ScrollCacheExtent.pixels(800),
            slivers: [
              SliverVariedExtentList.builder(
                itemCount: layout.entries.length,
                itemExtentBuilder: (i, _) => i < layout.extents.length ? layout.extents[i] : null,
                itemBuilder: (context, i) => switch (layout.entries[i]) {
                  _DayHeader(:final day, :final count) => _DayTitle(
                    title: _dayTitle(day, now),
                    count: count,
                  ),
                  final _ThumbRow row => _RowView(
                    row: row,
                    bucket: ThumbnailCache.bucketFor(row.height * dpr),
                    gallery: _g,
                    multi: multi,
                    onTap: _tap,
                    onLongPress: _narrow && widget.onPickImage == null ? _startSelection : null,
                  ),
                },
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 16)),
            ],
          ),
        );
      },
    );
  }
}

String _dayTitle(DateTime day, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(day).inDays;
  final date = day.year == now.year
      ? tr.monthDay(day.month, day.day)
      : tr.yearMonthDay(day.year, day.month, day.day);
  if (diff == 0) return tr.todayDate(date);
  if (diff == 1) return tr.yesterdayDate(date);
  return date;
}

sealed class _Entry {}

class _DayHeader extends _Entry {
  _DayHeader(this.day, this.count);

  final DateTime day;
  final int count;
}

class _ThumbRow extends _Entry {
  _ThumbRow(this.items, this.widths, this.height);

  final List<GalleryItem> items;
  final List<double> widths;
  final double height;

  double leftOf(int i) {
    var x = 0.0;
    for (var k = 0; k < i; k++) {
      x += widths[k] + _GridLayout.gap;
    }
    return x;
  }

  double centerOf(GalleryItem item) {
    final i = items.indexOf(item);
    return i < 0 ? 0 : leftOf(i) + widths[i] / 2;
  }

  /// 横着离 [x] 最近的那张。
  GalleryItem nearest(double x) {
    var best = 0;
    var bestDistance = double.infinity;
    for (var i = 0; i < items.length; i++) {
      final d = (leftOf(i) + widths[i] / 2 - x).abs();
      if (d < bestDistance) {
        best = i;
        bestDistance = d;
      }
    }
    return items[best];
  }
}

/// 中间缩略图的排法：每天一个日期标题，下面是等高的几行（见 [justifyRows]）。
/// 每一项多高都算好了，滚到某张图、换大小时保持位置都直接算。
class _GridLayout {
  _GridLayout(this.days, {required this.width, required this.target}) {
    for (final day in days) {
      _add(_DayHeader(day.day, day.items.length), headerExtent, 'day ${day.day}');
      final rows = justifyRows(
        [for (final i in day.items) i.aspect],
        width: width,
        height: target,
        gap: gap,
      );
      for (final r in rows) {
        final items = day.items.sublist(r.start, r.end);
        for (final item in items) {
          rowOf[galleryPathKey(item.path)] = entries.length;
        }
        _add(
          _ThumbRow(items, r.widths, r.height),
          r.height + gap,
          galleryPathKey(items.first.path),
        );
      }
    }
  }

  static const padding = 16.0;
  static const gap = 8.0;
  static const headerExtent = 46.0;

  final List<GalleryDay> days;
  final double width;
  final double target;

  final entries = <_Entry>[];
  final extents = <double>[];
  final offsets = <double>[];

  /// 每项的标识（日期标题按日期，一行按它第一张图），换排法后靠它找回同一项。
  final keys = <String>[];
  final indexOfKey = <String, int>{};

  /// 每张图在第几项。
  final rowOf = <String, int>{};

  double _end = 0;

  void _add(_Entry entry, double extent, String key) {
    indexOfKey[key] = entries.length;
    entries.add(entry);
    extents.add(extent);
    offsets.add(_end);
    keys.add(key);
    _end += extent;
  }

  /// 滚动位置 [pixels] 落在第几项。
  int? entryAt(double pixels) {
    if (entries.isEmpty) return null;
    var lo = 0;
    var hi = entries.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (offsets[mid] <= pixels) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }
}

class _DayTitle extends StatelessWidget {
  const _DayTitle({required this.title, required this.count});

  final String title;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(_GridLayout.padding, 0, _GridLayout.padding, 10),
      child: Align(
        alignment: Alignment.bottomLeft,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            const SizedBox(width: 10),
            HintText(context.l10n.imageCount(count), color: Palette.faint),
          ],
        ),
      ),
    );
  }
}

class _RowView extends StatelessWidget {
  const _RowView({
    required this.row,
    required this.bucket,
    required this.gallery,
    required this.multi,
    required this.onTap,
    this.onLongPress,
  });

  final void Function(GalleryItem item)? onLongPress;
  final _ThumbRow row;
  final int bucket;
  final GalleryController gallery;
  final bool multi;
  final void Function(GalleryItem item) onTap;

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    var x = 0.0;
    for (var i = 0; i < row.items.length; i++) {
      final item = row.items[i];
      children.add(
        Positioned(
          left: x,
          top: 0,
          width: row.widths[i],
          height: row.height,
          child: _Thumb(
            key: ValueKey(item.path),
            item: item,
            bucket: bucket,
            selected: (multi || onLongPress == null) && gallery.isSelected(item),
            multi: multi,
            favorite: gallery.isFavorite(item),
            onTap: () => onTap(item),
            onLongPress: onLongPress == null ? null : () => onLongPress!(item),
          ),
        ),
      );
      x += row.widths[i] + _GridLayout.gap;
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        _GridLayout.padding,
        0,
        _GridLayout.padding,
        _GridLayout.gap,
      ),
      child: Stack(children: children),
    );
  }
}

class _Thumb extends StatelessWidget {
  const _Thumb({
    super.key,
    required this.item,
    required this.bucket,
    required this.selected,
    required this.multi,
    required this.favorite,
    required this.onTap,
    this.onLongPress,
  });

  final VoidCallback? onLongPress;
  final GalleryItem item;
  final int bucket;
  final bool selected;
  final bool multi;
  final bool favorite;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // 没有参数的（别处来的图）不标，满屏都是反而吵；详情里有写。
    final marked = item.kind != GalleryKind.generate && item.kind != GalleryKind.none;
    final radius = BorderRadius.circular(6);
    return Semantics(
      button: true,
      selected: selected,
      label: item.name,
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: ClipRRect(
            borderRadius: radius,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ThumbImage(path: item.path, modified: item.modified, bucket: bucket),
                if (multi && selected)
                  const Positioned(
                    left: 5,
                    top: 5,
                    child: Icon(Icons.check_circle, size: 18, color: Palette.accent),
                  ),
                if (favorite)
                  const Positioned(
                    right: 5,
                    top: 5,
                    child: Icon(Icons.star, size: 16, color: Palette.accent),
                  ),
                if (marked)
                  Positioned(
                    left: 5,
                    bottom: 5,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: Palette.background.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        item.kindLabel,
                        style: const TextStyle(fontSize: 11, color: Palette.muted),
                      ),
                    ),
                  ),
                // 选中：外圈强调色，里面再描一圈深色，白底的图上也看得清。
                if (selected)
                  IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: radius,
                        border: Border.all(color: Palette.accent, width: 3),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(3),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(3),
                            border: Border.all(color: Palette.background, width: 1.5),
                          ),
                        ),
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
}

/// 顶上一条：搜索、按模型和方式筛、排序、缩略图大小、刷新。放不下时换行。
class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.gallery,
    required this.search,
    required this.compact,
    this.onCancelPick,
  });

  final bool compact;
  final VoidCallback? onCancelPick;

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
      backgroundColor: Palette.panel,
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

  Widget _sizeSlider() => Slider(
    value: gallery.thumbSize.toDouble(),
    min: 96,
    max: 320,
    onChanged: (v) => gallery.setThumbSize(v.round(), save: false),
    onChangeEnd: (v) => gallery.setThumbSize(v.round()),
  );

  @override
  Widget build(BuildContext context) {
    final g = gallery;
    return Container(
      padding: compact ? const EdgeInsets.all(6) : const EdgeInsets.fromLTRB(16, 10, 12, 10),
      decoration: BoxDecoration(
        color: touchOnly ? Palette.panel : null,
        border: const Border(bottom: BorderSide(color: Palette.border)),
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
              const Icon(Icons.photo_size_select_large, size: 16, color: Palette.faint),
              SizedBox(width: 110, child: _sizeSlider()),
            ],
          );
          final actions = [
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
            final active = g.scope.kind != ScopeKind.all || g.model != null || g.kind != null;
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

/// 左边栏：全部、收藏、按月份和日期、按文件夹。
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
    final openMonth = scope.date == null ? null : DateTime(scope.date!.year, scope.date!.month);
    String folderName(String path) {
      final parts = path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty);
      return parts.isEmpty ? path : parts.last;
    }

    return Container(
      decoration: const BoxDecoration(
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
            onTap: () => g.scope = const GalleryScope.all(),
          ),
          _SideItem(
            icon: Icons.star_outline,
            label: context.l10n.favorites,
            count: g.favoriteCount,
            tooltip: g.favoritesPath,
            selected: scope.kind == ScopeKind.favorites,
            onTap: () => g.scope = const GalleryScope.favorites(),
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
          _SideLabel(context.l10n.date),
          for (final m in g.months) ...[
            _SideItem(
              label: context.l10n.yearMonth(m.month.year, m.month.month),
              count: m.count,
              selected: scope.kind == ScopeKind.month && scope.date == m.month,
              onTap: () => g.scope = GalleryScope.month(m.month),
            ),
            if (openMonth == m.month)
              for (final d in g.daysOf(m.month))
                _SideItem(
                  label: context.l10n.monthDay(d.day.month, d.day.day),
                  count: d.count,
                  indent: true,
                  selected: scope.kind == ScopeKind.day && scope.date == d.day,
                  onTap: () => g.scope = GalleryScope.day(d.day),
                ),
          ],
          _SideLabel(context.l10n.folder),
          _SideItem(
            icon: Icons.folder_outlined,
            label: context.l10n.saveFolder,
            tooltip: g.imageStore.root.path,
            selected: scope == GalleryScope.folder(g.imageStore.root.path),
            onTap: () => g.scope = GalleryScope.folder(g.imageStore.root.path),
          ),
          for (final f in g.settings.galleryFolders)
            _SideItem(
              icon: Icons.folder_outlined,
              label: folderName(f),
              tooltip: f,
              selected: scope == GalleryScope.folder(f),
              onTap: () => g.scope = GalleryScope.folder(f),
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
                icon: const Icon(Icons.add, size: 18, color: Palette.muted),
                label: Text(context.l10n.addFolder, style: TextStyle(color: Palette.muted)),
              ),
            ),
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
    child: Text(text, style: const TextStyle(fontSize: 12, color: Palette.faint)),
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
                Text('$count', style: const TextStyle(fontSize: 12, color: Palette.faint)),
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

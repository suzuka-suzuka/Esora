part of 'gallery_page.dart';

/// 每张图和每天的标题在同一层，换行时靠文件路径保留缩略图和已经解好的像素。
class _GridLayout {
  _GridLayout(this.days, this.width, this.target) {
    for (final day in days) {
      _place(day, Rect.fromLTWH(0, _end, width + 2 * padding, headerExtent));
      _end += headerExtent;
      final lines = justifyRows(
        [for (final i in day.items) i.aspect],
        width: width,
        height: target,
        gap: gap,
      );
      for (final line in lines) {
        final items = day.items.sublist(line.start, line.end);
        var x = padding;
        for (final (i, item) in items.indexed) {
          _place(item, Rect.fromLTWH(x, _end, line.widths[i], line.height));
          rowOf[item] = rows.length;
          if (line.start == 0) firstRow.add(item);
          x += line.widths[i] + gap;
        }
        rows.add(items);
        _end += line.height + gap;
      }
    }
  }

  static const padding = 16.0;
  static const gap = 8.0;
  static const headerExtent = 46.0;

  final List<GalleryDay> days;
  final double width;
  final double target;
  final rows = <List<GalleryItem>>[];
  final rowOf = <GalleryItem, int>{};
  final firstRow = <GalleryItem>{};
  final _order = <Object>[];
  final rects = <Object, Rect>{};

  double _end = 0;
  double get height => _end + padding;

  void _place(Object key, Rect rect) {
    _order.add(key);
    rects[key] = rect;
  }

  Iterable<Object> within(double top, double bottom) sync* {
    var low = 0;
    var high = _order.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (rects[_order[mid]]!.bottom <= top) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    for (var i = low; i < _order.length; i++) {
      final id = _order[i];
      if (rects[id]!.top >= bottom) break;
      yield id;
    }
  }

  GalleryItem? anchor(GalleryItem? chosen, double top, double view) {
    GalleryItem? best;
    var least = double.infinity;
    for (final id in within(top, top + view).whereType<GalleryItem>()) {
      final center = rects[id]!.center;
      final y = center.dy - top;
      if (id == chosen && y >= 0 && y <= view) return id;
      final distance = (y - view / 2).abs() * 1e4 + (center.dx - padding - width / 2).abs();
      if (distance < least) {
        best = id;
        least = distance;
      }
    }
    return best;
  }
}

class _GalleryGrid extends StatefulWidget {
  const _GalleryGrid({
    super.key,
    required this.gallery,
    required this.controller,
    required this.picking,
    required this.onTap,
    required this.onLongPress,
  });

  final GalleryController gallery;
  final GenerateController controller;
  final bool picking;
  final ValueChanged<GalleryItem> onTap;
  final ValueChanged<GalleryItem>? onLongPress;

  @override
  State<_GalleryGrid> createState() => _GalleryGridState();
}

class _GalleryGridState extends State<_GalleryGrid> with SingleTickerProviderStateMixin {
  static const _spare = 500.0;
  static const _stretch = 1.5;
  Timer? _refill;
  double? _waiting;
  final _scroll = ScrollController();
  late final _glide = AnimationController(vsync: this, duration: const Duration(milliseconds: 250));

  _GridLayout? _layout;
  _GridLayout? _sharp;
  double _drawnAt = 0;
  double _scale = 1;
  GalleryItem? _held;
  Map<Object, Rect> _from = {};

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if ((_scroll.offset - _drawnAt).abs() > _spare / 3) setState(() {});
    });
  }

  @override
  void dispose() {
    _refill?.cancel();
    _glide.dispose();
    _scroll.dispose();
    super.dispose();
  }

  GalleryItem? beside(GalleryItem current, int dir) {
    final layout = _layout!;
    final r = layout.rowOf[current];
    if (r == null || r + dir < 0 || r + dir >= layout.rows.length) return null;
    final center = layout.rects[current]!.center.dx;
    double distance(GalleryItem item) => (layout.rects[item]!.center.dx - center).abs();
    return layout.rows[r + dir].reduce((a, b) => distance(a) <= distance(b) ? a : b);
  }

  /// 在一天的第一行时把日期一起露出来。
  void reveal(GalleryItem item, {bool jump = false}) {
    final layout = _layout!;
    final rect = layout.rects[item];
    if (rect == null || !_scroll.hasClients) return;
    final pos = _scroll.position;
    final top = rect.top - (layout.firstRow.contains(item) ? _GridLayout.headerExtent : 0);
    final bottom = rect.bottom + _GridLayout.gap;
    double? to;
    if (top < pos.pixels) {
      to = top;
    } else if (bottom > pos.pixels + pos.viewportDimension) {
      to = bottom - pos.viewportDimension;
    }
    if (to == null) return;
    to = to.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (jump || _still) return _scroll.jumpTo(to);
    _scroll.animateTo(to, duration: const Duration(milliseconds: 120), curve: Curves.easeOut);
  }

  bool _still = false;
  double get _top => _scroll.hasClients ? _scroll.offset : 0;

  Rect _at(Object id) {
    final rect = _layout!.rects[id]!;
    final from = _from[id];
    final current = from == null
        ? rect
        : Rect.lerp(from, rect, Curves.easeOutCubic.transform(_glide.value))!;
    if (_scale == 1 || _held == null) return current;
    final center = _layout!.rects[_held]!.center;
    final start = center + (current.topLeft - center) * _scale;
    if (id is GalleryDay) return current.shift(Offset(0, start.dy - current.top));
    return start & (current.size * _scale);
  }

  Iterable<Object> _visible(double view, double spare) {
    final y = _layout!.rects[_held]?.center.dy ?? 0;
    return _layout!.within(y + (_top - spare - y) / _scale, y + (_top + view + spare - y) / _scale);
  }

  void _arrange(double width, double view, double size, bool sizing) {
    final old = _layout;
    final days = widget.gallery.days;
    final top = _top;
    final same = identical(days, old?.days) && width == old?.width;
    if (old != null && same && sizing && !_still && size != old.target) {
      // 拖动中通常只缩放。停了半秒或放缩幅度过大时，提前排满一次。
      final scale = size / old.target;
      if (scale >= 1 / _stretch && scale <= _stretch) {
        if (_waiting != size) {
          _waiting = size;
          _refill?.cancel();
          _refill = Timer(const Duration(milliseconds: 500), () {
            setState(() => _refill = null);
          });
        }
        if (_refill != null) {
          _held ??= old.anchor(widget.gallery.focused, top, view);
          _scale = scale;
          return;
        }
      }
    }
    _refill?.cancel();
    _waiting = null;
    if (old != null && same && size == old.target) {
      _scale = 1;
      if (!sizing) {
        _held = null;
        if (_from.isEmpty) _sharp = old;
      }
      if (!_still || _from.isEmpty) return;
    }
    final layout = _GridLayout(days, width, size);
    final resized = old != null && old.target != size;
    var from = <Object, Rect>{};
    GalleryItem? hold;
    if (old != null && _scroll.hasClients && (resized || top > 0)) {
      final anchor = _held ?? old.anchor(widget.gallery.focused, top, view);
      final current = anchor == null ? null : widget.gallery.find(anchor.path);
      if (anchor != null && current != null && layout.rects.containsKey(current)) {
        if (sizing) hold = current;
        final delta = layout.rects[current]!.center.dy - _at(anchor).center.dy;
        final next = (top + delta).clamp(0.0, max(0.0, layout.height - view)).toDouble();
        if (resized && !_still) {
          // 同时保留正滑出屏幕的图。连续点击时从当前帧接着滑。
          final keys = {
            ..._visible(view, 0),
            ...layout.within(next, next + view + _spare),
            ..._from.keys.where((id) {
              final r = _at(id);
              return r.bottom > top && r.top < top + view;
            }),
          };
          final shift = Offset(0, next - top);
          from = {
            for (final id in keys)
              if (old.rects.containsKey(id) && layout.rects.containsKey(id))
                id: _at(id).shift(shift),
          };
        }
        _scroll.position.correctPixels(next);
      } else {
        _scroll.position.correctPixels(0);
      }
    }
    _glide.stop();
    _layout = layout;
    _held = hold;
    _scale = 1;
    _from = from;
    if (from.isEmpty) {
      if (_sharp == null || !sizing) _sharp = layout;
    } else {
      _glide.forward(from: 0).then((_) {
        if (!mounted || _layout != layout) return;
        setState(() {
          _from.clear();
          if (_refill == null) _sharp = layout;
        });
      });
    }
  }

  Widget _cell(Object id, double dpr, DateTime now) {
    if (id is GalleryDay) return _DayTitle(title: _dayTitle(id.day, now), count: id.items.length);
    final item = id as GalleryItem;
    final gallery = widget.gallery;
    final multi = gallery.hasExplicitSelection;
    final height = (_sharp!.rects[id] ?? _layout!.rects[id]!).height;
    return RepaintBoundary(
      child: _Thumb(
        item: item,
        bucket: ThumbnailCache.bucketFor(height * dpr),
        selected: (multi || widget.onLongPress == null) && gallery.isSelected(item),
        multi: multi,
        favorite: gallery.isFavorite(item),
        onTap: () => widget.onTap(item),
        onLongPress: widget.onLongPress == null ? null : () => widget.onLongPress!(item),
        actions: widget.picking || multi || touchOnly || gallery.thumbSize < 160
            ? null
            : _ThumbActions(gallery: gallery, controller: widget.controller, item: item),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return ValueListenableBuilder(
      valueListenable: widget.gallery.thumbnailSize,
      builder: (_, value, _) => LayoutBuilder(
        builder: (context, constraints) {
          _still = widget.gallery.settings.reducedMotion || MediaQuery.disableAnimationsOf(context);
          final width = max(40.0, constraints.maxWidth - 2 * _GridLayout.padding);
          final view = constraints.maxHeight;
          _arrange(width, view, value.size.toDouble(), value.sizing);
          _drawnAt = _top;
          final now = DateTime.now();
          final cells = {
            for (final id in {..._visible(view, _spare), ..._from.keys}) id: _cell(id, dpr, now),
          };
          return Scrollbar(
            controller: _scroll,
            child: CustomScrollView(
              controller: _scroll,
              slivers: [
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: _layout!.height,
                    child: AnimatedBuilder(
                      animation: _glide,
                      builder: (_, _) => Stack(
                        children: [
                          for (final MapEntry(:key, :value) in cells.entries)
                            Positioned.fromRect(
                              key: key is GalleryItem ? ValueKey(key.path) : ValueKey(key),
                              rect: _at(key),
                              child: value,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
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
            Flexible(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 10),
            HintText(context.l10n.imageCount(count), color: Palette.faint),
          ],
        ),
      ),
    );
  }
}

class _Thumb extends StatefulWidget {
  const _Thumb({
    required this.actions,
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

  final Widget? actions;

  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  bool _over = false;

  Widget _flag(IconData icon) => DecoratedBox(
    decoration: BoxDecoration(color: Palette.panel, borderRadius: BorderRadius.circular(5)),
    child: Padding(
      padding: const EdgeInsets.all(2),
      child: Icon(icon, size: 16, color: Palette.accent),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final _Thumb(:item, :selected, :favorite, :bucket, :multi, :onTap, :onLongPress) = widget;
    final actions = _over ? widget.actions : null;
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
          onEnter: (e) {
            if (e.kind == PointerDeviceKind.mouse) setState(() => _over = true);
          },
          onExit: (_) {
            if (_over) setState(() => _over = false);
          },
          child: ClipRRect(
            borderRadius: radius,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Hero(
                  tag: galleryHeroTag(item),
                  createRectTween: straightRectTween,
                  child: ThumbImage(path: item.path, modified: item.modified, bucket: bucket),
                ),
                if (multi && selected)
                  Positioned(left: 5, top: 5, child: _flag(Icons.check_circle)),
                if (favorite && actions == null)
                  Positioned(right: 5, top: 5, child: _flag(Icons.star)),
                if (marked)
                  Positioned(
                    left: 5,
                    bottom: 5,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: Palette.panel.withValues(alpha: 0.96),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        item.kindLabel,
                        style: TextStyle(fontSize: 11, color: Palette.text),
                      ),
                    ),
                  ),
                // 选中：外圈强调色，里面再描一圈对比色，浅深底的图上都能看清。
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
                            border: Border.all(color: Palette.onGold, width: 1.5),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (actions != null) Positioned(top: 6, left: 6, right: 6, child: actions),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ThumbActions extends StatelessWidget {
  const _ThumbActions({required this.gallery, required this.controller, required this.item});

  final GalleryController gallery;
  final GenerateController controller;
  final GalleryItem item;

  @override
  Widget build(BuildContext context) {
    final favorite = gallery.isFavorite(item);
    return LayoutBuilder(
      builder: (_, constraints) {
        final narrow = constraints.maxWidth < 88;
        final actions = [
          FlatIconButton(
            icon: favorite ? Icons.star : Icons.star_outline,
            tooltip: favorite ? context.l10n.unfavorite : context.l10n.favorite,
            color: favorite ? Palette.accent : null,
            size: 28,
            iconSize: 17,
            onPressed: () => toggleFavoriteIn(context, gallery, [item]),
          ),
          FlatIconButton(
            icon: Icons.copy_outlined,
            tooltip: context.l10n.copyImage,
            size: 28,
            iconSize: 17,
            onPressed: () => copyGalleryImage(context, controller, item),
          ),
          FlatIconButton(
            icon: Icons.download_outlined,
            tooltip: context.l10n.saveAs,
            size: 28,
            iconSize: 17,
            onPressed: () => saveGalleryImage(context, controller, item),
          ),
          FlatIconButton(
            icon: Icons.delete_outline,
            tooltip: context.l10n.moveToTrash,
            size: 28,
            iconSize: 17,
            onPressed: () => deleteFromGallery(context, gallery, controller, [item]),
          ),
        ];
        return FittedBox(
          fit: BoxFit.scaleDown,
          child: Material(
            color: Palette.panel.withValues(alpha: 0.96),
            borderRadius: BorderRadius.circular(9),
            elevation: 4,
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: SizedBox(
                width: narrow ? 56 : 112,
                child: Wrap(children: actions),
              ),
            ),
          ),
        );
      },
    );
  }
}

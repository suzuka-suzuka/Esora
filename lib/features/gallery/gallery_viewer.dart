import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../app/palette.dart';
import '../../app/status_bar.dart';
import '../../core/image_store.dart';
import '../../core/local_image.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import '../generate/generate_controller.dart';
import '../generate/import_flow.dart';
import '../generate/photo_pager.dart';
import '../generate/widgets.dart';
import 'gallery_controller.dart';
import 'gallery_detail.dart';
import 'gallery_index.dart';
import 'thumbnails.dart';

const _time = Duration(milliseconds: 200);

/// 缩略图和大图之间飞过去用的标识。
Object galleryHeroTag(GalleryItem item) => ('gallery', galleryPathKey(item.path));

/// 走直线，不走 Material 默认的弧线。
RectTween straightRectTween(Rect? begin, Rect? end) => RectTween(begin: begin, end: end);

/// 像相册一样看图库里选中的那张：图占满窗口，按钮浮在上面。
///
/// 点一下图收起或显示上下栏，双击切换原始尺寸和适应窗口。
/// 触屏左右滑换图、双指缩放、往下拖关掉、往上拖看参数。
/// 电脑上鼠标靠近哪边，哪边的按钮才出来；滚轮缩放，← → 换图，I 开关参数，Ctrl+C 复制，
/// Ctrl+S 另存为，Delete 移到回收站，Esc 关掉。
Future<void> openGalleryViewer(
  BuildContext context, {
  required GalleryController gallery,
  required GenerateController controller,
  required VoidCallback onOpenGenerate,
  required VoidCallback onOpenDirector,
}) async {
  final still = controller.settings.reducedMotion || MediaQuery.disableAnimationsOf(context);
  await pushPhoto(
    context,
    PageRouteBuilder<void>(
      // 往下拖的时候要看得到后面的图库。
      opaque: false,
      pageBuilder: (context, _, _) {
        final viewer = GalleryViewer(
          gallery: gallery,
          controller: controller,
          onOpenGenerate: onOpenGenerate,
          onOpenDirector: onOpenDirector,
        );
        if (!controller.settings.reducedMotion) return viewer;
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: viewer,
        );
      },
      // 参数栏不能跟着淡入淡出，由页面自己画。
      transitionsBuilder: (_, _, _, child) => child,
      transitionDuration: still ? Duration.zero : const Duration(milliseconds: 240),
      reverseTransitionDuration: still ? Duration.zero : const Duration(milliseconds: 240),
    ),
  );
}

class GalleryViewer extends StatefulWidget {
  const GalleryViewer({
    super.key,
    required this.gallery,
    required this.controller,
    required this.onOpenGenerate,
    required this.onOpenDirector,
  });

  final GalleryController gallery;
  final GenerateController controller;
  final VoidCallback onOpenGenerate;
  final VoidCallback onOpenDirector;

  @override
  State<GalleryViewer> createState() => _GalleryViewerState();
}

class _GalleryViewerState extends State<GalleryViewer> with SingleTickerProviderStateMixin {
  static const _panelWidth = 340.0;
  static const _detailsTop = 0.45;

  late final _infoOpen = ValueNotifier(_initialInfo());
  bool get _info => _infoOpen.value;
  final _pager = GlobalKey<PhotoPagerState>();
  final _scroll = ScrollController();
  late final _reveal = AnimationController(vsync: this);
  double? _held;
  bool _wide = false;

  /// 大图实际占的地方，不含电脑上的标题栏。
  Size _area = Size.zero;
  bool _controls = true;
  Timer? _opening;

  /// 刚打开时左右按钮都露一下，让人知道有这些。
  bool _intro = true;
  late final Timer _introTimer;
  int _near = 0;

  /// 关掉时飞回缩略图；去别的页面时不飞。
  bool _fly = true;
  bool _closed = false;

  final _focus = FocusNode(debugLabel: 'gallery viewer');
  final _pull = ValueNotifier(0.0);

  /// 打开时的那些图，看的过程中顺序不变：后台新生成的不挤进来，
  /// 在「收藏」里取消收藏的也留到关掉为止。
  late List<GalleryItem> _items;

  /// 每张图的标识，用打开时的路径；文件挪了地方也不变，翻页那边才不会当成换了一张。
  late List<Object> _ids;
  late int _index;
  final _sizes = <Object, Size>{};

  GalleryController get _g => widget.gallery;
  GalleryItem get _item => _items[_index];

  @override
  void initState() {
    super.initState();
    final focused = _g.focused!;
    _items = List.of(_g.visible);
    _index = _items.indexWhere((i) => i.path == focused.path);
    if (_index < 0) {
      _items = [focused];
      _index = 0;
    }
    _ids = [for (final i in _items) galleryPathKey(i.path)];
    _g.addListener(_changed);
    // 打开时多点了一下，不要把按钮收起来。
    _opening = Timer(const Duration(milliseconds: 600), () => _opening = null);
    _introTimer = Timer(const Duration(seconds: 2), () => setState(() => _intro = false));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final wide = MediaQuery.sizeOf(context).width >= 640;
    if (_wide != wide) {
      _held = null;
      _reveal.value = _info && !wide ? 1 : 0;
    }
    _wide = wide;
  }

  @override
  void dispose() {
    _opening?.cancel();
    _introTimer.cancel();
    _g.removeListener(_changed);
    _focus.dispose();
    _pull.dispose();
    _infoOpen.dispose();
    _reveal.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 图库变了：删掉的拿走，换了地方的（取消收藏时挪出收藏文件夹）接着看。
  void _changed() {
    if (_closed) return;
    final focused = _g.focused;
    final paths = {for (final i in _items) galleryPathKey(i.path)};
    final items = <GalleryItem>[];
    final ids = <Object>[];
    var index = _index;
    for (final (i, item) in _items.indexed) {
      var now = _g.find(item.path);
      if (now == null && i == _index && focused != null) {
        if (!paths.contains(galleryPathKey(focused.path))) now = focused;
      }
      if (now != null) {
        items.add(now);
        ids.add(_ids[i]);
      } else if (i < _index) {
        index--;
      }
    }
    if (items.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _leave();
      });
      return;
    }
    if (index >= items.length) index = items.length - 1;
    setState(() {
      _items = items;
      _index = index;
      if (ids.length != _ids.length) _ids = ids;
    });
    if (focused?.path != _item.path) _g.focus(_item);
  }

  void _show(int index) {
    if (index < 0 || index >= _items.length || index == _index) return;
    setState(() => _index = index);
    _g.focus(_item);
  }

  void _step(int delta) => _show((_index + delta).clamp(0, _items.length - 1));

  void _close() {
    if (_closed) return;
    _closed = true;
    final route = ModalRoute.of(context)!;
    final navigator = Navigator.of(context);
    // 上面还开着确认框时图没了：只关这一页。
    route.isCurrent ? navigator.pop() : navigator.removeRoute(route);
  }

  /// 去别的页面：缩略图那一页马上就看不到了，不往回飞。
  void _leave([VoidCallback? then]) {
    setState(() => _fly = false);
    _close();
    then?.call();
  }

  bool _initialInfo() {
    final size = MediaQuery.sizeOf(context);
    return size.width >= 900 && size.height >= 500 && widget.controller.settings.showGalleryInfo;
  }

  void _hover(PointerHoverEvent event, Size view) {
    if (event.kind != PointerDeviceKind.mouse) return;
    final at = event.localPosition;
    final side = min(120.0, view.width / 4);
    var near = 0;
    if (view.contains(at)) {
      if (at.dx < side) near = -1;
      if (at.dx > view.width - side) near = 1;
    }
    if (_near != near) setState(() => _near = near);
  }

  void _showInfo(bool open) {
    if (!_wide) {
      if (open) _pager.currentState!.fit();
      _reveal.animateTo(
        open ? 1 : 0,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 280),
        curve: const Cubic(0.2, 0.8, 0.2, 1),
      );
    }
    if (open == _info) return;
    _infoOpen.value = open;
    if (_wide) {
      widget.controller.settings.showGalleryInfo = open;
      widget.controller.settingsChanged();
    }
    _focus.requestFocus();
  }

  Size _sizeOf(int i) =>
      _sizes[_ids[i]] ?? Size(_items[i].width.toDouble(), _items[i].height.toDouble());

  double _rise(int i) {
    final fit = PhotoPager.fitted(_sizeOf(i), _area);
    return (_area.height + fit.height) / 2 - _area.height * _detailsTop;
  }

  void _dragInfo(double by, [double? speed]) {
    if (speed == null) {
      if (_held == null) {
        _pager.currentState!.fit();
        _held = _reveal.value;
      }
      _reveal.value = _held! - by / _rise(_index);
    } else {
      _held = null;
      if (speed.abs() > 350) {
        _showInfo(speed < 0);
      } else {
        _showInfo(by.abs() > 50 ? by < 0 : _info);
      }
    }
  }

  Widget _infoGesture({required bool panel}) => Positioned.fill(
    child: RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      gestures: {
        _InfoDrag: GestureRecognizerFactoryWithHandlers<_InfoDrag>(_InfoDrag.new, (drag) {
          drag.canStart = () => panel
              ? _scroll.hasClients && _scroll.offset <= 0
              : _pager.currentState!.canPullDetails;
          drag.accepts = (dy) => panel ? dy > 0 : dy < 0 || _info || _reveal.value > 0;
          drag.onDrag = _dragInfo;
        }),
      },
    ),
  );

  Widget _below(Widget details) {
    final rise = _rise(_index);
    return AnimatedBuilder(
      animation: _reveal,
      builder: (_, child) {
        final progress = _reveal.value;
        if (progress == 0 && !_info) return const SizedBox.shrink();
        return Transform.translate(
          offset: Offset(0, rise * (1 - progress)),
          child: Opacity(opacity: min(1, progress * 3), child: child),
        );
      },
      child: IgnorePointer(
        ignoring: !_info,
        child: Material(
          color: Palette.panel,
          child: Stack(fit: StackFit.expand, children: [details, _infoGesture(panel: true)]),
        ),
      ),
    );
  }

  Widget _beside(Widget details, Duration time) => AnimatedSwitcher(
    duration: time,
    switchInCurve: Curves.easeOutCubic,
    switchOutCurve: Curves.easeInCubic,
    transitionBuilder: (child, animation) => SlideTransition(
      position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(animation),
      child: child,
    ),
    child: _info
        ? Material(
            color: Palette.panel,
            shape: Border(left: BorderSide(color: Palette.border)),
            clipBehavior: Clip.antiAlias,
            child: SafeArea(left: false, right: false, bottom: false, child: details),
          )
        : const SizedBox.expand(),
  );

  void _save() => saveGalleryImage(context, widget.controller, _item);

  void _delete() => deleteFromGallery(context, _g, widget.controller, [_item]);

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (ModalRoute.isCurrentOf(context) != true) return KeyEventResult.ignored;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowUp) {
      _step(-1);
    } else if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowDown) {
      _step(1);
    } else if (key == LogicalKeyboardKey.escape) {
      _info && !_wide ? _showInfo(false) : _close();
    } else if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    } else if (key == LogicalKeyboardKey.delete) {
      _delete();
    } else if (isCopyKey(event) && !focusInTextField()) {
      copyGalleryImage(context, widget.controller, _item);
    } else if (const SingleActivator(
          LogicalKeyboardKey.keyS,
          control: true,
        ).accepts(event, HardwareKeyboard.instance) &&
        !focusInTextField()) {
      _save();
    } else if (key == LogicalKeyboardKey.keyI &&
        !HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isAltPressed &&
        !HardwareKeyboard.instance.isMetaPressed) {
      _showInfo(!_info);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget _picture(double right) {
    return PhotoPager(
      key: _pager,
      ids: _ids,
      index: _index,
      sizeOf: _sizeOf,
      padding: EdgeInsets.only(right: right),
      details: _wide ? null : (progress: _reveal, rise: _rise),
      pull: _pull,
      onPage: _show,
      onTap: () {
        if (_info && !_wide) {
          _showInfo(false);
        } else if (_opening == null) {
          _focus.requestFocus();
          setState(() => _controls = !_controls);
        }
      },
      onDismiss: _close,
      builder: (context, i, {required current, required load}) {
        // 每一页都套同样的一层，只有正在看的那张会飞。不然翻到时会重建，
        // 已经解好的原图又从缩略图画起，糊一下。
        final id = _ids[i];
        final item = _items[i];
        return HeroMode(
          enabled: current && _fly && !MediaQuery.disableAnimationsOf(context),
          child: Hero(
            tag: galleryHeroTag(item),
            createRectTween: straightRectTween,
            // 来回都画大图这一份，回去时不会先糊一下；圆角跟着缩略图。
            flightShuttleBuilder: (_, animation, _, _, _) => AnimatedBuilder(
              animation: animation,
              builder: (_, child) => ClipRRect(
                borderRadius: BorderRadius.circular(6 * (1 - animation.value)),
                child: child,
              ),
              child: _GalleryPhoto(item: item),
            ),
            child: _GalleryPhoto(
              item: item,
              load: load,
              onSize: item.width > 0 && item.height > 0 || _sizes.containsKey(id)
                  ? null
                  : (size) => setState(() => _sizes[id] = size),
            ),
          ),
        );
      },
    );
  }

  Widget _topBar({required bool info}) {
    final size = touchOnly ? 44.0 : 40.0;
    final shadows = [
      Shadow(color: Palette.background, blurRadius: 1),
      Shadow(color: Palette.background, blurRadius: 2),
      Shadow(color: Palette.background.withValues(alpha: 0.6), blurRadius: 5),
    ];
    return IconTheme.merge(
      data: IconThemeData(shadows: shadows),
      child: Padding(
        padding: EdgeInsets.fromLTRB(10, MediaQuery.paddingOf(context).top + 6, 10, 6),
        child: Row(
          children: [
            FlatIconButton(
              icon: Icons.arrow_back,
              tooltip: withShortcut(context.l10n.backToGallery, 'Esc'),
              size: size,
              iconSize: 20,
              onPressed: _close,
            ),
            const SizedBox(width: 10),
            if (info)
              const Spacer()
            else
              Expanded(
                child: Tooltip(
                  message: _item.name,
                  child: Text(
                    _item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Palette.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      shadows: shadows,
                    ),
                  ),
                ),
              ),
            const SizedBox(width: 8),
            Text(
              '${_index + 1} / ${_items.length}',
              style: TextStyle(color: Palette.text, fontSize: 13, shadows: shadows),
            ),
            const SizedBox(width: 8),
            if (!info)
              FlatIconButton(
                icon: Icons.info_outline,
                tooltip: withShortcut(context.l10n.showParameters, 'I'),
                size: size,
                iconSize: 20,
                onPressed: () => _showInfo(true),
              ),
          ],
        ),
      ),
    );
  }

  void _use(GalleryUse use) => useGalleryImage(
    context,
    widget.controller,
    _item,
    use,
    onOpenGenerate: () => _leave(widget.onOpenGenerate),
    onOpenDirector: () => _leave(widget.onOpenDirector),
  );

  /// 手机上参数默认收着，几种用途从底部操作条里选。
  Future<void> _pickUse() async {
    final use = await showModalBottomSheet<GalleryUse>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final use in GalleryUse.values)
              ListTile(
                leading: Icon(use.icon, size: 22),
                title: Text(use.label),
                onTap: () => Navigator.pop(context, use),
              ),
          ],
        ),
      ),
    );
    if (use != null && mounted) _use(use);
  }

  Widget _bottomBar() {
    final l = context.l10n;
    final favorite = _g.isFavorite(_item);
    return Center(
      heightFactor: 1,
      child: DecoratedBox(
        decoration: _floatingBox,
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              if (MediaQuery.sizeOf(context).width < 640)
                _FloatingButton(
                  icon: Icons.open_in_new,
                  tooltip: l.useImageShort,
                  onPressed: _pickUse,
                ),
              _FloatingButton(
                icon: favorite ? Icons.star : Icons.star_outline,
                tooltip: favorite ? l.unfavorite : l.favorite,
                color: favorite ? Palette.accent : null,
                onPressed: () => toggleFavoriteIn(context, _g, [_item]),
              ),
              if (canShareFiles)
                _FloatingButton(
                  icon: Icons.share_outlined,
                  tooltip: l.share,
                  onPressed: () => shareImage(context, File(_item.path), widget.controller),
                )
              else ...[
                _FloatingButton(
                  icon: Icons.copy_outlined,
                  tooltip: withShortcut(l.copyImage, 'Ctrl+C'),
                  onPressed: () => copyGalleryImage(context, widget.controller, _item),
                ),
                _FloatingButton(
                  icon: Icons.download_outlined,
                  tooltip: withShortcut(l.saveAs, 'Ctrl+S'),
                  onPressed: _save,
                ),
              ],
              _FloatingButton(
                icon: Icons.delete_outline,
                tooltip: withShortcut(l.moveToTrash, 'Delete'),
                onPressed: _delete,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      _area = box.biggest;
      return _page(context);
    },
  );

  Widget _page(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: _infoOpen,
      child: _wide ? null : _picture(0),
      builder: (context, info, picture) {
        final size = _area;
        final safe = MediaQuery.paddingOf(context);
        final wide = _wide;
        final theme = Theme.of(context);
        final below = info && !wide;
        final panel = info && wide ? _panelWidth : 0.0;
        final side = max(8.0, (size.width - panel - 420) / 2);
        final opening = ModalRoute.of(context)!.animation!;
        final still = MediaQuery.disableAnimationsOf(context);
        final time = still ? Duration.zero : _time;
        final details = GalleryItemDetail(
          controller: widget.controller,
          item: _item,
          scrollController: wide ? null : _scroll,
          onClose: () => _showInfo(false),
          onOpenGenerate: () => _leave(widget.onOpenGenerate),
          onOpenDirector: () => _leave(widget.onOpenDirector),
        );
        return PopScope(
          canPop: !below,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) {
              _closed = true;
            } else if (below) {
              _showInfo(false);
            }
          },
          child: Theme(
            // 「已复制图片」这类提示放在底栏上面、图的正中，不挡按钮。
            data: theme.copyWith(
              snackBarTheme: SnackBarThemeData(
                backgroundColor: theme.snackBarTheme.backgroundColor,
                contentTextStyle: theme.snackBarTheme.contentTextStyle,
                behavior: SnackBarBehavior.floating,
                insetPadding: EdgeInsets.fromLTRB(side, 5, side + panel, below ? 12 : 80),
              ),
            ),
            child: Scaffold(
              backgroundColor: Colors.transparent,
              body: Focus(
                autofocus: true,
                focusNode: _focus,
                onKeyEvent: _onKey,
                child: MouseRegion(
                  onHover: (e) => _hover(
                    e,
                    Size(size.width - panel, below ? size.height * _detailsTop : size.height),
                  ),
                  onExit: (_) => setState(() => _near = 0),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: panel),
                    duration: time,
                    curve: Curves.easeOutCubic,
                    builder: (context, right, _) => Stack(
                      children: [
                        Positioned.fill(
                          child: FadeTransition(
                            opacity: opening,
                            child: Stack(
                              children: [
                                Positioned.fill(child: picture ?? _picture(right)),
                                if (!wide) _infoGesture(panel: false),
                                if (!touchOnly)
                                  for (final delta in [-1, 1])
                                    Positioned(
                                      left: delta < 0 ? 12 : null,
                                      right: delta > 0 ? right + 12 : null,
                                      top: 0,
                                      bottom: 0,
                                      child: Center(
                                        child: _Floating(
                                          shown: _intro || _near == delta,
                                          reachable: true,
                                          enabled:
                                              _index + delta >= 0 && _index + delta < _items.length,
                                          from: Offset(delta * 0.2, 0),
                                          pull: _pull,
                                          reveal: _reveal,
                                          child: DecoratedBox(
                                            decoration: _floatingBox,
                                            child: _FloatingButton(
                                              icon: delta < 0
                                                  ? Icons.chevron_left
                                                  : Icons.chevron_right,
                                              tooltip: delta < 0
                                                  ? withShortcut(context.l10n.previousImage, '←')
                                                  : withShortcut(context.l10n.nextImage, '→'),
                                              size: const Size.square(48),
                                              radius: 14,
                                              onPressed: () => _step(delta),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                Positioned(
                                  left: 0,
                                  right: right,
                                  top: 0,
                                  child: _Floating(
                                    shown: _controls,
                                    reachable: !touchOnly,
                                    from: const Offset(0, -0.3),
                                    pull: _pull,
                                    reveal: _reveal,
                                    child: _topBar(info: info && wide),
                                  ),
                                ),
                                Positioned(
                                  left: 8,
                                  right: right + 8,
                                  bottom: safe.bottom + 12,
                                  child: _Floating(
                                    shown: _controls,
                                    reachable: !touchOnly,
                                    from: const Offset(0, 0.3),
                                    pull: _pull,
                                    reveal: _reveal,
                                    child: _bottomBar(),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Positioned(
                          left: wide ? null : 0,
                          right: 0,
                          top: wide ? 0 : size.height * _detailsTop,
                          bottom: 0,
                          width: wide ? _panelWidth : null,
                          // 关掉时直接拿走，避免和图库右侧的参数栏叠在一起。
                          child: AnimatedBuilder(
                            animation: opening,
                            builder: (_, child) => Offstage(
                              offstage: opening.status == AnimationStatus.reverse,
                              child: child,
                            ),
                            child: wide ? _beside(details, time) : _below(details),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 原图解好前画缩略图，移入收藏后换路径时也不退回缩略图。
class _GalleryPhoto extends StatefulWidget {
  const _GalleryPhoto({required this.item, this.load = true, this.onSize});

  final GalleryItem item;
  final bool load;
  final ValueChanged<Size>? onSize;

  @override
  State<_GalleryPhoto> createState() => _GalleryPhotoState();
}

class _GalleryPhotoState extends State<_GalleryPhoto> {
  bool _shown = false;
  late final int _bucket =
      ThumbnailCache.instance.largest(widget.item.path, widget.item.modified) ?? 512;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final thumb = ThumbImage(path: item.path, modified: item.modified, bucket: _bucket);
    if (!widget.load && !_shown) return thumb;
    final ImageProvider provider = Platform.isWindows
        ? LocalImageProvider(path: item.path, modified: item.modified)
        : FileImage(File(item.path));
    Widget picture(FilterQuality quality) => Image(
      image: provider,
      fit: BoxFit.contain,
      width: double.infinity,
      height: double.infinity,
      gaplessPlayback: true,
      filterQuality: quality,
      excludeFromSemantics: true,
      frameBuilder: (_, child, frame, _) {
        if (!_shown && frame != null) {
          _shown = true;
          // JPG 和 WebP 的尺寸没有进索引，从已解好的原图里取，双击时才能回到原始尺寸。
          if (child case RawImage(image: final image?) when widget.onSize != null) {
            final size = Size(image.width.toDouble(), image.height.toDouble());
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) widget.onSize?.call(size);
            });
          }
        }
        return _shown ? child : thumb;
      },
      errorBuilder: (_, _, _) => thumb,
    );
    return Semantics(
      image: true,
      label: item.name,
      child: item.tool == DirectorTool.pixelSnap.id && item.width > 0
          ? LayoutBuilder(
              builder: (context, constraints) {
                final pixels = constraints.maxWidth * MediaQuery.devicePixelRatioOf(context);
                return picture(
                  pixels >= 2 * item.width ? FilterQuality.none : FilterQuality.medium,
                );
              },
            )
          : picture(FilterQuality.medium),
    );
  }
}

BoxDecoration get _floatingBox => BoxDecoration(
  color: Palette.panel.withValues(alpha: 0.92),
  borderRadius: BorderRadius.circular(14),
  border: Border.all(color: Palette.text.withValues(alpha: 0.078)),
  boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 20, offset: Offset(0, 6))],
);

/// 浮在图上的一块：收起来时淡出并挪开一点；往下拖着关图时跟着淡出。
class _Floating extends StatefulWidget {
  const _Floating({
    required this.shown,
    required this.reachable,
    this.enabled = true,
    required this.from,
    required this.pull,
    required this.reveal,
    required this.child,
  });

  final bool shown;

  /// 收着的时候用 Tab 键也能走到，走到就露出来。
  final bool reachable;

  /// 现在有没有这一块，比如第一张没有「上一张」。
  final bool enabled;
  final Offset from;
  final ValueNotifier<double> pull;
  final Animation<double> reveal;
  final Widget child;

  @override
  State<_Floating> createState() => _FloatingState();
}

class _FloatingState extends State<_Floating> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final _Floating(:enabled, :reachable) = widget;
    final shown = enabled && (widget.shown || reachable && _focused);
    final gone = !shown && !(enabled && reachable);
    final time = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      descendantsAreFocusable: !gone,
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: IgnorePointer(
        ignoring: !shown,
        child: ExcludeSemantics(
          excluding: gone,
          child: AnimatedSlide(
            offset: shown ? Offset.zero : widget.from,
            duration: time,
            curve: Curves.easeOut,
            child: AnimatedOpacity(
              opacity: shown ? 1 : 0,
              duration: time,
              child: AnimatedBuilder(
                animation: Listenable.merge([widget.pull, widget.reveal]),
                builder: (_, child) {
                  final fade = (widget.pull.value + widget.reveal.value) * 3;
                  final hidden = widget.reveal.value >= 1 / 3;
                  return ExcludeFocus(
                    excluding: hidden,
                    child: Offstage(
                      offstage: hidden,
                      child: Opacity(opacity: max(0, 1 - fade), child: child),
                    ),
                  );
                },
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 浮在图上的图标按钮，悬停提示写名字和快捷键。
class _FloatingButton extends StatelessWidget {
  const _FloatingButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.color,
    this.size = const Size(48, 44),
    this.radius = 10,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final Color? color;
  final Size size;
  final double radius;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(radius),
        onTap: onPressed,
        child: SizedBox.fromSize(
          size: size,
          child: Icon(icon, size: 22, color: color ?? Palette.text),
        ),
      ),
    ),
  );
}

/// 按下时决定列表能不能让出这次手势，滚到顶也要等下一次按下。
class _InfoDrag extends PrimaryPointerGestureRecognizer {
  _InfoDrag() : super(preAcceptSlopTolerance: null, postAcceptSlopTolerance: null);

  late bool Function() canStart;
  late bool Function(double) accepts;
  late void Function(double, [double?]) onDrag;
  late VelocityTracker _velocity;
  bool _dragging = false;

  @override
  String get debugDescription => 'gallery details';

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    if (event.pointer != primaryPointer || event.kind == PointerDeviceKind.mouse || !canStart()) {
      if (_dragging) onDrag(0, 0);
      _dragging = false;
      resolve(GestureDisposition.rejected);
      stopTrackingPointer(primaryPointer!);
      return;
    }
    _velocity = VelocityTracker.withKind(event.kind)..addPosition(event.timeStamp, event.position);
  }

  @override
  void handlePrimaryPointer(PointerEvent event) {
    final delta = event.position - initialPosition!.global;
    if (event is PointerMoveEvent) {
      _velocity.addPosition(event.timeStamp, event.position);
      if (!_dragging) {
        if (delta.distance < 8) return;
        if (delta.dy.abs() <= delta.dx.abs() || !accepts(delta.dy)) {
          resolve(GestureDisposition.rejected);
          return;
        }
        resolve(GestureDisposition.accepted);
        _dragging = true;
      }
      onDrag(delta.dy);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      if (!_dragging) {
        resolve(GestureDisposition.rejected);
      } else if (event is PointerCancelEvent) {
        onDrag(0, 0);
      } else {
        onDrag(delta.dy, _velocity.getVelocity().pixelsPerSecond.dy);
      }
      _dragging = false;
    }
  }
}

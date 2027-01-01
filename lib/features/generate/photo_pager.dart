import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';

/// 图库、输出区和全屏预览共用的看图区。
///
/// 触屏上左右滑换图、双指缩放，图正好放下时往下拖关掉；电脑上滚轮缩放。
/// 全屏时按键、按钮等改 [index] 也会滑过去，输出区只有手指翻页才滑动。
///
/// 缩放直接改图片的大小，不套变换：给 [builder] 的框就是图在屏幕上的样子，转场动画量得准。
class PhotoPager extends StatefulWidget {
  const PhotoPager({
    super.key,
    required this.ids,
    required this.index,
    required this.sizeOf,
    required this.builder,
    required this.onPage,
    this.embedded = false,
    this.zoomable = true,
    this.scaleUp = true,
    this.doubleTapScale,
    this.padding = EdgeInsets.zero,
    this.pull,
    this.onTap,
    this.onDismiss,
    this.details,
  });

  /// 每张图的标识，顺序就是翻页的顺序。
  final List<Object> ids;
  final int index;

  /// 图片的像素尺寸，用来算多大正好放下。
  final Size Function(int index) sizeOf;

  /// 画一张图，填满给它的框。[load] 是 false 时正在快速翻过去，先别解原图；
  /// 变成 true 以后不会再变回去，翻页途中不会退回占位的样子。
  final Widget Function(
    BuildContext context,
    int index, {
    required bool current,
    required bool load,
  })
  builder;

  /// 滑到了别的图。不给就不能翻，比如正在生成的预览。
  final ValueChanged<int>? onPage;

  /// 放在输出区里，沿用外面的底色，单击立即打开大图。
  final bool embedded;

  /// 生成页的输出区不能缩放：放大以后左右滑就成了挪图，不再换图。
  final bool zoomable;

  /// 小图也放大到占满。
  final bool scaleUp;

  /// 双击时看原始尺寸。生成页的全屏预览指定放大倍数。
  final double? doubleTapScale;

  /// 图片正好放下时四周留出的地方；放大后的图可以画到这里面。
  final EdgeInsets padding;

  /// 往下拖了多少（0 到 1），给外面的按钮跟着淡出。
  final ValueNotifier<double>? pull;

  final VoidCallback? onTap;
  final VoidCallback? onDismiss;

  /// 手机图库的参数在图下面，每页按自己的适应高度上移。
  final ({Animation<double> progress, double Function(int) rise})? details;

  static Size fitted(Size size, Size view, {bool scaleUp = true}) {
    if (size.isEmpty) return view;
    final ratio = min(view.width / size.width, view.height / size.height);
    return size * (scaleUp ? ratio : min(ratio, 1));
  }

  @override
  State<PhotoPager> createState() => PhotoPagerState();
}

enum _Drag { none, page, pull, done }

/// 相对「正好放下」的倍数，和图片中心离开原位的距离。
@immutable
class _Zoom {
  const _Zoom(this.scale, this.offset);

  static const fit = _Zoom(1, Offset.zero);

  final double scale;
  final Offset offset;

  static _Zoom lerp(_Zoom a, _Zoom b, double t) =>
      _Zoom(a.scale + (b.scale - a.scale) * t, Offset.lerp(a.offset, b.offset, t)!);
}

class PhotoPagerState extends State<PhotoPager> with TickerProviderStateMixin {
  static const _gap = 24.0;
  static const _maxScale = 16.0;

  /// 现在在第几页；滑动中是小数。
  late final _page = AnimationController.unbounded(vsync: this, value: widget.index.toDouble())
    ..addListener(_moved);
  late int _target = widget.index;

  late final _zoomTo = AnimationController(vsync: this);
  _Zoom _zoom = _Zoom.fit;
  _Zoom _from = _Zoom.fit, _to = _Zoom.fit;

  /// 换图时缩放归位：滑出去的那张保持原样，滑完再还原。
  (Object, _Zoom)? _leaving;

  /// 删掉正在看的那张后，旁边那张从哪边滑进来（1 右边，-1 左边）。
  late final _enter = AnimationController(vsync: this, value: 1);
  int _enterFrom = 1;

  late final _back = AnimationController(vsync: this);
  Offset _pull = Offset.zero, _pullFrom = Offset.zero;

  Size _size = Size.zero;
  _Drag _drag = _Drag.none;
  Offset _dragged = Offset.zero;
  Offset? _down;
  double _startScale = 1;

  /// 已经让外面读原图的那些页。
  final _loaded = <Object>{};

  int _fingers = 0;

  /// 这次按下以后有过两根手指：抬起一根后剩下的那根不翻页。
  bool _pinched = false;
  bool _touch = false;
  Offset _tapAt = Offset.zero;

  double get scale => _zoom.scale;

  @visibleForTesting
  Offset get offset => _zoom.offset;

  bool get _zoomed => _zoom.scale > 1;
  bool get _detailsVisible {
    final progress = widget.details?.progress;
    return progress != null && (progress.value > 0 || progress.isAnimating);
  }

  bool get canPullDetails => !_zoomed && (_page.value - _target).abs() <= 0.01;

  void fit() {
    _zoomTo.stop();
    if (_drag == _Drag.pull) _drag = _Drag.done;
    if (_zoom.scale == 1 && _pull == Offset.zero && _leaving == null) return;
    _back.stop();
    setState(() {
      if (_pull != Offset.zero) _setPull(Offset.zero);
      _zoom = _Zoom.fit;
      _leaving = null;
    });
  }

  Duration _time(int ms) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : Duration(milliseconds: ms);

  @override
  void initState() {
    super.initState();
    _zoomTo.addListener(() {
      _zoom = _zoomTo.isCompleted
          ? _to
          : _Zoom.lerp(_from, _to, Curves.easeOutCubic.transform(_zoomTo.value));
    });
    _back.addListener(() {
      _setPull(Offset.lerp(_pullFrom, Offset.zero, Curves.easeOutCubic.transform(_back.value))!);
    });
  }

  @override
  void dispose() {
    _page.dispose();
    _zoomTo.dispose();
    _enter.dispose();
    _back.dispose();
    super.dispose();
  }

  void _moved() {
    if (!_page.isAnimating && _drag != _Drag.page) _leaving = null;
  }

  @override
  void didUpdateWidget(PhotoPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget;
    if (widget.ids.isEmpty) return;
    if (old.details == null && _detailsVisible) fit();
    if (!identical(old.ids, widget.ids) && old.ids.isNotEmpty) {
      // 松手时 _target 已经指向新图，输出区只有这次选择接着滑。
      final from = widget.embedded ? _target : old.index;
      final id = old.ids[from];
      final at = widget.embedded ? widget.index : widget.ids.indexOf(id);
      if (at < 0 || widget.ids[at] != id) {
        _target = widget.index;
        _leaving = null;
        _zoomTo.stop();
        _zoom = _Zoom.fit;
        _page.value = widget.index.toDouble();
        if (widget.embedded) {
          _drag = _Drag.done;
          return;
        }
        _enterFrom = widget.index < old.index ? -1 : 1;
        _enter
          ..duration = _time(240)
          ..forward(from: 0);
        return;
      }
      if (at != from) {
        // 历史头部插图时，手指还按着就只平移页码。
        _target += at - from;
        _page.value += at - from;
        final dragging = widget.embedded && _drag == _Drag.page;
        if (!dragging && _page.value != _target && widget.index == _target) {
          _goTo(_target);
        }
      }
    }
    if (widget.index != _target) _goTo(widget.index);
  }

  void _goTo(int index) {
    if (index != _target) {
      if (_target < widget.ids.length && _zoom.scale != 1) _leaving = (widget.ids[_target], _zoom);
      _zoomTo.stop();
      _zoom = _Zoom.fit;
    }
    _target = index;
    _page.animateTo(index.toDouble(), duration: _time(240), curve: Curves.easeOutCubic);
  }

  // ---- 尺寸 ----

  Rect get _view {
    final p = widget.padding;
    return Rect.fromLTRB(
      p.left,
      p.top,
      max(p.left + 1, _size.width - p.right),
      max(p.top + 1, _size.height - p.bottom),
    );
  }

  /// 翻一页走多远。右边有参数栏时只在它左边翻。
  double get _extent => _view.right + _gap;

  Size _fit(int index) =>
      PhotoPager.fitted(widget.sizeOf(index), _view.size, scaleUp: widget.scaleUp);

  /// 放大后图盖满的那个方向，边缘不离开窗口；没盖满的方向居中。
  Offset _clamp(_Zoom zoom) {
    if (_size.isEmpty || widget.ids.isEmpty) return zoom.offset;
    final size = _fit(_target) * zoom.scale;
    final view = _view;
    double axis(double offset, double extent, double low, double high, double center) =>
        extent <= high - low
        ? 0
        : offset.clamp(high - center - extent / 2, low - center + extent / 2);

    return Offset(
      axis(zoom.offset.dx, size.width, view.left, view.right, view.center.dx),
      axis(zoom.offset.dy, size.height, view.top, view.bottom, view.center.dy),
    );
  }

  /// 缩放到 [scale]，屏幕上 [at] 那一点不动。
  _Zoom _around(Offset at, double scale) {
    final focal = at - _view.center;
    return _Zoom(scale, focal - (focal - _zoom.offset) * (scale / _zoom.scale));
  }

  void _animateZoom(_Zoom to, {int ms = 220}) {
    _from = _zoom;
    _to = _Zoom(to.scale, _clamp(to));
    _zoomTo
      ..duration = _time(ms)
      ..forward(from: 0);
  }

  void _setPull(Offset value) {
    _pull = value;
    widget.pull?.value = (value.dy / (_size.height * 0.45)).clamp(0.0, 1.0);
  }

  // ---- 手势 ----

  void _start(ScaleStartDetails d) {
    final zooming = widget.embedded && (_pinched || _zoomed);
    if (!zooming) _page.stop();
    _zoomTo.stop();
    _back.stop();
    _startScale = _zoom.scale;
    _dragged = Offset.zero;
    // 上一次翻页还没停稳就又按住了：接着翻。
    _drag = !zooming && (_page.value - _target).abs() > 0.01 ? _Drag.page : _Drag.none;
  }

  void _update(ScaleUpdateDetails d) {
    final down = _down;
    _down = null;
    final delta = down == null ? d.focalPointDelta : d.localFocalPoint - down;
    if (d.pointerCount > 1 && _drag != _Drag.page && _drag != _Drag.pull) {
      _pinched = true;
      if (_detailsVisible || !widget.zoomable) return;
      setState(() {
        final scale = _limitScale(_startScale * d.scale);
        final next = _around(d.localFocalPoint - delta, scale);
        final moved = _Zoom(scale, next.offset + delta);
        _zoom = _Zoom(scale, _clamp(moved));
      });
      return;
    }
    if (_drag != _Drag.page && _drag != _Drag.pull && _zoomed) {
      setState(() {
        _zoom = _Zoom(_zoom.scale, _clamp(_Zoom(_zoom.scale, _zoom.offset + delta)));
      });
      return;
    }
    if (!_touch || (_pinched && _drag == _Drag.none)) return;
    _dragged += delta;
    if (_drag == _Drag.none && _dragged.distance > 0) {
      if (widget.onPage != null && _dragged.dx.abs() >= _dragged.dy.abs()) {
        _drag = _Drag.page;
      } else if (_dragged.dy > 0 && !_detailsVisible && widget.onDismiss != null) {
        _drag = _Drag.pull;
      } else {
        _drag = _Drag.done;
      }
    }
    if (_drag == _Drag.page) {
      final last = widget.ids.length - 1;
      final past = _page.value < 0 || _page.value > last;
      final outward = _page.value == 0 && delta.dx > 0 || _page.value == last && delta.dx < 0;
      _page.value -= delta.dx / _extent * (past || widget.embedded && outward ? 0.35 : 1);
    } else if (_drag == _Drag.pull) {
      setState(() => _setPull(Offset(_pull.dx + delta.dx, max(0, _pull.dy + delta.dy))));
    }
  }

  void _end(ScaleEndDetails d) {
    final speed = d.velocity.pixelsPerSecond;
    final drag = _drag;
    _drag = _Drag.none;
    if (drag == _Drag.page) {
      if (widget.embedded && d.pointerCount > 0) {
        _goTo(_target);
        return;
      }
      final off = _page.value - _target;
      var next = _target;
      if (speed.dx.abs() > 300) {
        // 往回甩的话留在原来那张。
        if (speed.dx < 0 && off > 0) next++;
        if (speed.dx > 0 && off < 0) next--;
      } else if (off.abs() > 0.3) {
        next += off > 0 ? 1 : -1;
      }
      next = next.clamp(0, widget.ids.length - 1);
      final turned = next != _target;
      _goTo(next);
      if (turned) widget.onPage?.call(next);
    } else if (drag == _Drag.pull) {
      if (_pull.dy > 110 || speed.dy > 700) {
        widget.onDismiss!();
      } else {
        _pullFrom = _pull;
        _back
          ..duration = _time(200)
          ..forward(from: 0);
      }
    } else if ((!widget.embedded || d.pointerCount == 0) && _zoomed && speed.distance > 100) {
      _animateZoom(_Zoom(_zoom.scale, _zoom.offset + speed * 0.12), ms: 360);
    }
  }

  void _doubleTap() {
    if (_detailsVisible) return;
    if (_zoom.scale != 1) {
      _animateZoom(_Zoom.fit);
      return;
    }
    final original = widget.sizeOf(_target);
    if (original.isEmpty) return;
    final scale = widget.doubleTapScale ?? original.width / _fit(_target).width;
    _animateZoom(scale > 1 ? _around(_tapAt, _limitScale(scale)) : _Zoom(scale, Offset.zero));
  }

  // 已经按原始尺寸显示的小图可以往上放大，但不能再缩小。
  double _limitScale(double scale) => scale.clamp(min(1.0, _zoom.scale), _maxScale);

  void _zoomBy(Offset at, double factor) {
    _zoomTo.stop();
    setState(() {
      final next = _around(at, _limitScale(_zoom.scale * factor));
      _zoom = _Zoom(next.scale, _clamp(next));
    });
  }

  void _signal(PointerSignalEvent event) {
    if (_detailsVisible || !widget.zoomable) return;
    final factor = switch (event) {
      PointerScrollEvent(:final scrollDelta) when scrollDelta.dy != 0 => exp(
        -scrollDelta.dy * 0.0015,
      ),
      PointerScaleEvent(:final scale) => scale,
      _ => null,
    };
    if (factor == null) return;
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (_) => _zoomBy(event.localPosition, factor),
    );
  }

  // ---- 界面 ----

  Widget _photo(BuildContext context, int i, double page) {
    final id = widget.ids[i];
    final current = i == _target;
    final zoom = current
        ? _zoom
        : _leaving?.$1 == id
        ? _leaving!.$2
        : _Zoom.fit;
    final entering = (1 - Curves.easeOutCubic.transform(_enter.value)) * _enterFrom * _extent;
    var center = _view.center + (current ? _clamp(zoom) : zoom.offset);
    var scale = zoom.scale;
    if (current && _pull != Offset.zero) {
      center += _pull;
      scale *= 1 - 0.4 * (_pull.dy / _size.height).clamp(0.0, 1.0);
    }
    final size = _fit(i) * scale;
    final load = widget.embedded ? current : (i - page).abs() < 0.01;
    if (load || (!_page.isAnimating && _drag != _Drag.page)) _loaded.add(id);
    Widget photo = widget.builder(context, i, current: current, load: _loaded.contains(id));
    if (widget.details case final details?) {
      final rise = details.rise(i);
      photo = AnimatedBuilder(
        animation: details.progress,
        builder: (_, child) =>
            Transform.translate(offset: Offset(0, -rise * details.progress.value), child: child),
        child: photo,
      );
    }
    return Positioned(
      key: ValueKey(id),
      left: (i - page) * _extent + entering,
      top: 0,
      width: _view.right,
      height: _size.height,
      child: ClipRect(
        child: Stack(
          children: [
            Positioned.fromRect(
              rect: Rect.fromCenter(center: center, width: size.width, height: size.height),
              child: photo,
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _size = constraints.biggest;
        return Listener(
          onPointerDown: (e) {
            if (_fingers++ == 0) _pinched = false;
            if (widget.embedded) {
              _pinched = _fingers > 1;
              _down = _pinched ? null : e.localPosition;
            }
            _touch = e.kind != PointerDeviceKind.mouse;
          },
          onPointerUp: (_) => _fingers = max(0, _fingers - 1),
          onPointerCancel: (_) => _fingers = max(0, _fingers - 1),
          onPointerSignal: _signal,
          // 缩放手势要拖过两倍的 touchSlop 才开始，默认的 36 像素翻页显得迟钝。
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: 10)),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: widget.embedded ? DragStartBehavior.down : DragStartBehavior.start,
              onTap: widget.embedded && widget.onTap != null
                  ? () {
                      if (!_pinched) widget.onTap!();
                    }
                  : widget.onTap,
              onDoubleTapDown: widget.embedded ? null : (d) => _tapAt = d.localPosition,
              onDoubleTap: widget.embedded ? null : _doubleTap,
              onScaleStart: _start,
              onScaleUpdate: _update,
              onScaleEnd: _end,
              child: AnimatedBuilder(
                animation: Listenable.merge([_page, _zoomTo, _enter, _back]),
                builder: (context, _) {
                  final page = _page.value;
                  final last = widget.ids.length - 1;
                  final pages = {
                    for (final i in [page.floor(), page.ceil(), _target - 1, _target, _target + 1])
                      if (i >= 0 && i <= last) i,
                  }.toList()..sort();
                  _loaded.retainAll([for (final i in pages) widget.ids[i]]);
                  final entering = _enter.value < 1;
                  // 旁边那张排在参数栏底下，参数栏拿走时不能露出来。
                  final row = Align(
                    alignment: Alignment.centerLeft,
                    child: SizedBox(
                      width: _view.right,
                      child: Stack(
                        children: [
                          for (final i in pages)
                            if (!entering || (i - _target) * _enterFrom >= 0)
                              _photo(context, i, page),
                        ],
                      ),
                    ),
                  );
                  if (widget.embedded) return row;
                  final faded = 1 - (_pull.dy / (_size.height * 0.45)).clamp(0.0, 1.0);
                  return ColoredBox(
                    color: Palette.background.withValues(alpha: faded),
                    child: row,
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

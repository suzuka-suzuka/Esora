import 'dart:math';
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
import 'generation_shortcuts.dart';
import 'image_area.dart' show PinsRail, TransparencyPainter;
import 'output_picture.dart';
import 'widgets.dart';

/// 官网的钉图板：一块可以平移、缩放的板子，上面放钉住的图、便签和箭头。
///
/// [feed] 为 true 时是官网默认的输出画布：钉图板在左边，右边一列是最近几批生成的图
/// （最新的在最上面，同一批的并排），选中哪张镜头就移到哪批。滚轮上下移动，
/// Ctrl+滚轮缩放（用户设置里可以锁定镜头、关掉动画）。
class PinBoardView extends StatefulWidget {
  const PinBoardView({super.key, required this.controller, this.feed = false});

  final GenerateController controller;
  final bool feed;

  @override
  State<PinBoardView> createState() => _PinBoardViewState();
}

/// 拖动时的对齐参考线（板子坐标）。
typedef _Guide = ({bool vertical, double pos, double start, double end});

/// 板子的一条边或一个角。
typedef _Edge = ({int x, int y});

typedef _Slot = (HistoryEntry?, Rect, Object, int);

class _PinBoardViewState extends State<PinBoardView> with SingleTickerProviderStateMixin {
  double _scale = 0.4;
  Offset _offset = Offset.zero;
  String? _fittedBoard;
  Size _size = Size.zero;

  bool _arrowMode = false;
  Offset? _arrowStart;
  Offset? _arrowEnd;
  String? _arrowFrom;
  String? _selectedArrow;
  List<_Guide> _guides = const [];
  String? _hover;

  /// 点中的图或便签（描一圈边，按 Delete 删掉）；和 [_selectedArrow] 只会有一个。
  String? _selectedItem;

  /// 鼠标下面的箭头（高亮，光标变成手）。
  String? _hoverArrow;

  /// 看全部时鼠标在板子上（光标变成手，点了去钉图板）。
  bool _hoverBoard = false;

  /// 点了板子以后拿到焦点，才收得到 Delete 键。
  final _focus = FocusNode(debugLabel: tr.pinboard);

  // 拖动中的东西：开始时的位置和累计的移动（板子坐标）。
  Rect? _dragStartRect;
  Offset _dragTotal = Offset.zero;

  /// 这次拖动记过撤销没有（一次拖动只记一步，在真正动起来时记）。
  bool _dragRecorded = false;

  /// 正在拖缩放柄的那样东西：拖的时候鼠标跑出去了缩放柄也要留着，不然拖到一半就断了。
  String? _resizing;

  /// 鼠标停在上面的、正在拖的板子的边或角（x、y 各取 -1 / 0 / 1：左 / 不动 / 右，上 / 不动 / 下）。
  _Edge? _frameHover;
  _Edge? _frameDrag;

  GenerateController get _c => widget.controller;
  PinBoard get _board => _c.activeBoard;

  // ------------------------------------------------------------- 输出画布

  /// 生成的图那一列离钉图板右边至少多远（板子坐标；官网是一列居中摆在离板子很远的地方，
  /// 缩小看时两边隔得太开，一批图多了还会压到板子上；我们靠着板子从左往右排）。
  /// 实际的距离看画面大小再拉开，框住哪一批时板子都不从画面左边露出来，见 [_feedLayout]。
  static const _feedGap = 240.0;

  /// 看着生成的图时，板子右边到画面左边外面至少还差这么多（屏幕像素）。
  static const _boardOffscreen = 24.0;

  /// 同一批之间和两批之间的间隔（板子坐标，量的官网）。
  static const _imageGap = 66.0;
  static const _batchGap = 373.0;
  Object? get _pendingKey => _c.live?.id;

  /// 镜头现在对着哪一批（或生成中的那批、钉图板）。
  Object? _focused;
  bool _placed = false;

  /// 上次跟过去的目标（钉图板、生成中的那批、选中的那批）。只有它变了镜头才自己跟过去，
  /// 所以双击看全部、点窄条以后不会被拉回来。
  Object? _target;

  /// 上次排版时各批的范围（板子坐标），见 [_keepFeedInPlace]。
  Map<Object, Rect>? _lastGroups;

  /// 双击空白处「看全部」时镜头框着的东西。
  static const _overviewKey = #overview;
  bool? _scaleUp;

  /// 正在看全部（输出画布双击以后，还没去别处）。这时点钉图板就过去，板上的东西不能拖。
  bool get _overviewing => widget.feed && _focused == _overviewKey;

  late final AnimationController _camera = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
  )..addListener(_cameraTick);
  double _fromScale = 1, _toScale = 1;
  Offset _fromOffset = Offset.zero, _toOffset = Offset.zero;

  bool get _locked => widget.feed && _c.settings.lockViewerCamera;

  void _cameraTick() {
    final t = Curves.easeOutCubic.transform(_camera.value);
    setState(() {
      _scale = lerpDouble(_fromScale, _toScale, t)!;
      _offset = Offset.lerp(_fromOffset, _toOffset, t)!;
    });
  }

  /// 选中的那批图四周留的边（屏幕像素）。
  static const _focusMargin = 20.0;

  /// 镜头框住 [world] 大小的一块时的缩放（参数同 [_lookAt]）。
  double _scaleToFit(Size world, {double? fill}) {
    final room = fill == null
        ? Size(max(_size.width - 2 * _focusMargin, 1), max(_size.height - 2 * _focusMargin, 1))
        : Size(_size.width * min(fill + 0.12, 0.95), _size.height * fill);
    final maxScale = fill == null && _c.settings.imageScaleUp ? 4.0 : 1.0;
    return min(
      min(room.width / world.width, room.height / world.height),
      maxScale,
    ).clamp(0.03, 4.0);
  }

  /// 把镜头移到 [world] 这块（照官网有动画，开了「减少动画」时直接跳过去）。
  /// 不给 [fill] 时这块尽量占满画面，只留 [_focusMargin] 的边（官网只占七成，空得太多）；
  /// 小图要不要放大到占满看「小图放大显示」。给了 [fill] 就按比例放（看整块钉图板时用）。
  void _lookAt(Rect world, {double? fill}) {
    if (_size.isEmpty || world.isEmpty) return;
    final (s, o) = _cameraFor(world, fill: fill);
    _moveCamera(s, o);
  }

  /// 框住 [world] 这块时镜头的缩放和偏移（参数同 [_lookAt]）。
  (double, Offset) _cameraFor(Rect world, {double? fill}) {
    final s = _scaleToFit(world.size, fill: fill);
    return (s, Offset(_size.width / 2, _size.height / 2) - world.center * s);
  }

  /// 首次排版或窗口大小变化时，直接对准正在看的那块。在排版时调用，不能 setState。
  void _refocus(Map<Object, Rect> groups) {
    final focused = _focused;
    if (focused == null || _size.isEmpty) return;
    final rect = _rectFor(focused, groups);
    if (rect == null || rect.isEmpty) return;
    _camera.stop();
    final (s, o) = _cameraFor(rect, fill: _fillFor(focused));
    _scale = s;
    _offset = o;
    _placed = true;
  }

  /// 镜头移到缩放 [s]、偏移 [o]（有动画，同 [_lookAt]）。
  void _moveCamera(double s, Offset o) {
    // 已经在那了（比如看全部时又双击）：不动，也不白跑一遍动画。
    final there = (s - _scale).abs() < 1e-6 && (o - _offset).distance < 0.5;
    if (_placed && there && !_camera.isAnimating) return;
    if (_c.settings.reducedMotion || MediaQuery.disableAnimationsOf(context) || !_placed) {
      _camera.stop();
      setState(() {
        _scale = s;
        _offset = o;
      });
      _placed = true;
      return;
    }
    _fromScale = _scale;
    _fromOffset = _offset;
    _toScale = s;
    _toOffset = o;
    _camera.forward(from: 0);
  }

  @override
  void dispose() {
    _camera.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// 输出画布上各张图的位置（板子坐标）：生成中的那批在最上面，每批从左往右排，靠着钉图板，
  /// 最上面那批的底边和板子对齐。
  ({List<_Slot> slots, Map<Object, Rect> groups}) _feedLayout() {
    final rows = <(Object, List<(HistoryEntry?, double, double)>)>[];
    final live = _c.live;
    if (live != null) {
      rows.add((
        live.id,
        [
          if (live.variationOf case final source?)
            (source, source.width.toDouble(), source.height.toDouble()),
          for (final _ in live.frames) (null, live.width.toDouble(), live.height.toDouble()),
        ],
      ));
    }
    for (final batch in _c.recentBatches()) {
      rows.add((
        batch.first.batch,
        [for (final e in batch) (e, e.width.toDouble(), e.height.toDouble())],
      ));
    }

    final sizes = [
      for (final (_, items) in rows)
        Size(
          items.fold(0.0, (a, i) => a + i.$2) + _imageGap * (items.length - 1).clamp(0, 99),
          items.fold(0.0, (a, i) => max(a, i.$3)),
        ),
    ];
    // 镜头框住一批时那批在画面正中，左边还看得见一段；生成的图离板子要比这段远，
    // 板子才不会从画面左边露出一截（竖图、小图左右空得多，要离得更远）。
    var gap = _feedGap;
    if (!_size.isEmpty) {
      for (final size in sizes) {
        final s = _scaleToFit(size);
        gap = max(gap, (_size.width / s - size.width) / 2 + _boardOffscreen / s);
      }
    }
    // 板上的东西可以拖到框外面，从最右边那样东西算起。
    final left = (_boardShown ? _contentBounds().right : _frame.right) + gap.ceilToDouble();
    final slots = <_Slot>[];
    final groups = <Object, Rect>{};
    // 最新的一批（生成中的那批）底边和板子默认那块的底边对齐（官网把板子摆在最新一批旁边）。
    var y = sizes.isEmpty ? 0.0 : pinBoardHeight - sizes.first.height;
    for (final (i, (key, items)) in rows.indexed) {
      final Size(:width, :height) = sizes[i];
      var x = left;
      for (final (index, (e, w, h)) in items.indexed) {
        slots.add((
          e,
          Rect.fromLTWH(x, y + (height - h) / 2, w, h),
          key,
          key == _pendingKey ? index : e!.index,
        ));
        x += w + _imageGap;
      }
      groups[key] = Rect.fromLTWH(left, y, width, height);
      y += height + _batchGap;
    }
    return (slots: slots, groups: groups);
  }

  /// 排版变了（生成中的那批插在最上面、批次进出、画面大小变了）时镜头跟着各批一起挪，
  /// 画面还停在原来那张（官网的 shiftWorldY：按前后都在的第一批挪了多少来挪镜头）。
  /// 钉图板的位置不跟着排版动，所以看着板子时不挪。
  void _keepFeedInPlace(Map<Object, Rect> groups) {
    final last = _lastGroups;
    _lastGroups = groups;
    if (last == null || !_placed || _focused == #board) return;
    final scale = _camera.isAnimating ? _toScale : _scale;
    final offset = _camera.isAnimating ? _toOffset : _offset;
    for (final MapEntry(:key, value: rect) in groups.entries) {
      final before = last[key];
      if (before == null) continue;
      if (_focused == key && before.size != rect.size) _target = null;
      final seen = (before.topLeft * scale + offset) & (before.size * scale);
      if (!seen.overlaps(Offset.zero & _size)) continue;
      final shift = rect.topLeft - before.topLeft;
      if (shift == Offset.zero) return;
      // 屏幕位置 = 板子坐标 × 缩放 + 偏移：图挪了 shift，偏移就反着挪 shift × 缩放。
      _offset -= shift * _scale;
      if (_camera.isAnimating) {
        _fromOffset -= shift * _fromScale;
        _toOffset -= shift * _toScale;
      }
      return;
    }
  }

  /// 现在该看哪块：钉图板、生成中的那批（照官网，生成中点了别的图就看别的），或者选中的那批。
  Object? _currentTarget(Map<Object, Rect> groups) {
    if (_c.viewingPins) return #board;
    if (_c.showingGeneration && groups.containsKey(_pendingKey)) return _pendingKey;
    return _c.selected?.batch;
  }

  /// 输出画布上画不画钉图板：哪块板上都没东西时不画（也去不了），正在板上时留着
  /// （在板上拿掉最后一张图，板子不会一下没了，还能撤销）。
  bool get _boardShown => !widget.feed || _c.hasPins || _c.viewingPins;

  /// 镜头框住 [key] 那块时的范围：钉图板、看全部，或者某一批。
  Rect? _rectFor(Object? key, Map<Object, Rect> groups) {
    if (key == #board) return _boardShown ? _contentBounds().inflate(60) : null;
    if (key == _overviewKey) {
      var all = _boardShown ? _contentBounds() : null;
      for (final r in groups.values) {
        all = all?.expandToInclude(r) ?? r;
      }
      return all;
    }
    return groups[key];
  }

  static double? _fillFor(Object? key) => key == #board || key == _overviewKey ? 0.9 : null;

  /// 镜头移过去框住 [key] 那块，记下现在框着它。
  void _frameOn(Object key, Map<Object, Rect> groups) {
    final rect = _rectFor(key, groups);
    if (rect == null) return;
    _focused = key;
    _lookAt(rect, fill: _fillFor(key));
  }

  /// 选中的图换了、开始生成了、要看钉图板了：镜头跟过去。
  /// 看钉图板时一直停在板上，直到点「回到生成的图」、选了别的图或者新图生成出来。
  void _followFocus(Map<Object, Rect> groups, {required bool resized}) {
    final target = _currentTarget(groups);
    if (target != null && target != _target && _rectFor(target, groups) != null) {
      _target = target;
      _focused = target;
      if (_placed && !resized) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _focused == target) _frameOn(target, _feedLayout().groups);
        });
      }
    }
    // 从窄窗口切回输出画布时会新建组件。第一帧就要把图放进视口，否则会先画出空画布。
    if (!_placed || resized) _refocus(groups);
  }

  /// 「去钉图板」窄条。
  void _goToBoard() {
    _target = #board;
    _frameOn(#board, _feedLayout().groups);
    _c.showPinBoard(true);
  }

  /// 「回到生成的图」窄条：回到生成中的那批或选中的那批，都没有就回到最新的一批。
  void _goToImages() {
    final groups = _feedLayout().groups;
    final key = _c.showingGeneration && groups.containsKey(_pendingKey)
        ? _pendingKey
        : _c.selected?.batch ?? groups.keys.firstOrNull;
    if (key == null) return;
    _target = key;
    _frameOn(key, groups);
    _c.showPinBoard(false);
  }

  /// 双击：
  /// - 在生成的图上：选中它，镜头框住它那批（和点它时一样大），放大看完从这里还原；
  /// - 在钉的图上：镜头回到整块钉图板（简洁视图的钉图板页是看整块板）；
  /// - 在空白处：只缩小看全部，已经在看全部时镜头本来就在那，不动（回去点图、点窄条）。
  /// 便签、板上东西旁边一点、板子的边、缩放柄自己认双击（选字、自动调整），这里不管；
  /// 看全部时它们都点不了，不用让。
  void _doubleTap(Offset at, List<_Slot> feed, Map<Object, Rect> groups) {
    final overview = _overviewing;
    final item = _itemAt(_toWorld(at));
    if (item is PinnedImage) {
      final r = _screenRect(item.rect);
      final handle = Rect.fromLTRB(r.right - 24, r.bottom - 24, r.right, r.bottom);
      if (!overview && !item.locked && handle.contains(at)) return;
      if (widget.feed) {
        _goToBoard();
      } else {
        setState(_fit);
      }
      return;
    }
    if (!overview && (_nearItem(at) || _nearFrameEdge(at))) return;
    for (final (entry, rect, _, _) in feed) {
      if (_screenRect(rect).contains(at)) return _restoreFeed(entry, groups);
    }
    if (!widget.feed) return setState(_fit);
    _frameOn(_overviewKey, groups);
    setState(() {});
  }

  /// 双击生成的图：选中它，镜头框住它那批。生成中的那张：回去看生成中的那批。
  /// 先记下要跟的目标再换选中，镜头就不会在重建时再跟一次。
  void _restoreFeed(HistoryEntry? entry, Map<Object, Rect> groups) {
    final key = entry?.batch ?? _pendingKey;
    if (key == null) return;
    if (entry != null) {
      _target = key;
      _c.select(entry);
    } else if (_c.pendingBatch) {
      _target = key;
      _c.followGeneration();
    }
    _frameOn(key, groups);
  }

  /// 看全部时点了板子：去钉图板。
  void _tapWhileOverview(TapUpDetails d) {
    if (!_overviewing || !_boardShown) return;
    if (_contentBounds().inflate(12 / _scale).contains(_toWorld(d.localPosition))) _goToBoard();
  }

  /// 点了输出画布上的一张图：选中它，镜头对准它那批（已经选中的也对准，照官网）。
  void _selectFeed(HistoryEntry entry) {
    _target = null;
    _c.select(entry);
  }

  /// 板子的框：没拖过边时跟着画布比例、包住板上的东西（官网），拖边改过就是改的大小。
  Rect get _frame => _c.boardFrame;

  /// 量到画布大小：记下宽高比，板子的框跟着变（官网）。每次 build 都记（可能刚从别的画布切过来），
  /// 不通知别人：用到它的只有这里和钉图时。
  void _measured(Size size) {
    if (!size.isEmpty) _c.pinCanvasAspect = size.width / size.height;
  }

  static const _grid = pinGrid;

  Offset _toWorld(Offset screen) => (screen - _offset) / _scale;
  Offset _toScreen(Offset world) => world * _scale + _offset;
  Rect _screenRect(Rect r) => Rect.fromPoints(_toScreen(r.topLeft), _toScreen(r.bottomRight));

  Rect _contentBounds() {
    var r = _frame;
    for (final x in _board.rects) {
      r = r.expandToInclude(x);
    }
    return r;
  }

  /// 把整块板（和超出板子的东西）放进视野。
  void _fit() {
    if (_size.isEmpty) return;
    final b = _contentBounds().inflate(40);
    final s = min(min(_size.width / b.width, _size.height / b.height), 1.0);
    _scale = s;
    _offset = Offset(_size.width / 2, _size.height / 2) - b.center * s;
  }

  void _zoom(double factor, Offset at) {
    final next = (_scale * factor).clamp(0.05, 4.0);
    final world = _toWorld(at);
    setState(() {
      _scale = next;
      _offset = at - world * next;
    });
  }

  Rect? _rectOf(BoardItem item) => switch (item) {
    PinnedImage p => p.rect,
    BoardNote n => n.rect,
    _ => null,
  };

  /// 鼠标下面最上层的图或便签。
  BoardItem? _itemAt(Offset world) {
    final items = [..._board.items]..sort((a, b) => b.z.compareTo(a.z));
    for (final i in items) {
      if (_rectOf(i)?.contains(world) ?? false) return i;
    }
    return null;
  }

  // ------------------------------------------------------------- 吸附

  /// 拖动时贴齐别的东西的边和中线、板子的边，再贴齐网格（和官网一样画出参考线）。
  Rect _snap(Rect r, String movingId, {bool resize = false}) {
    final targets = <Rect>[
      _frame,
      for (final i in _board.items)
        if (i.id != movingId && _rectOf(i) != null) _rectOf(i)!,
    ];
    final threshold = 8 / _scale;
    final guides = <_Guide>[];

    ({double delta, double pos, Rect target})? best(List<double> mine, bool vertical) {
      ({double delta, double pos, Rect target})? found;
      for (final t in targets) {
        final theirs = vertical ? [t.left, t.center.dx, t.right] : [t.top, t.center.dy, t.bottom];
        for (final m in mine) {
          for (final p in theirs) {
            final d = p - m;
            if (d.abs() <= threshold && (found == null || d.abs() < found.delta.abs())) {
              found = (delta: d, pos: p, target: t);
            }
          }
        }
      }
      return found;
    }

    final xs = resize ? [r.right] : [r.left, r.center.dx, r.right];
    final ys = resize ? [r.bottom] : [r.top, r.center.dy, r.bottom];
    var dx = 0.0, dy = 0.0;
    final bx = best(xs, true), by = best(ys, false);
    if (bx != null) {
      dx = bx.delta;
    } else {
      final edge = resize ? r.right : r.left;
      final g = (edge / _grid).round() * _grid - edge;
      if (g.abs() <= 4 / _scale) dx = g;
    }
    if (by != null) {
      dy = by.delta;
    } else {
      final edge = resize ? r.bottom : r.top;
      final g = (edge / _grid).round() * _grid - edge;
      if (g.abs() <= 4 / _scale) dy = g;
    }
    final out = resize
        ? Rect.fromLTRB(r.left, r.top, r.right + dx, r.bottom + dy)
        : r.shift(Offset(dx, dy));
    if (bx != null) {
      guides.add((
        vertical: true,
        pos: bx.pos,
        start: min(out.top, bx.target.top),
        end: max(out.bottom, bx.target.bottom),
      ));
    }
    if (by != null) {
      guides.add((
        vertical: false,
        pos: by.pos,
        start: min(out.left, by.target.left),
        end: max(out.right, by.target.right),
      ));
    }
    _guides = guides;
    return out;
  }

  // ------------------------------------------------------------- 拖动

  void _moveStart(BoardItem item) {
    _c.bringToFront(item.id);
    _dragStartRect = _rectOf(item);
    _dragTotal = Offset.zero;
    _dragRecorded = false;
  }

  void _recordDrag() {
    if (_dragRecorded) return;
    _dragRecorded = true;
    _c.recordBoardUndo();
  }

  void _moveUpdate(BoardItem item, Offset delta) {
    final start = _dragStartRect;
    if (start == null) return;
    _recordDrag();
    _dragTotal += delta / _scale;
    final r = _snap(start.shift(_dragTotal), item.id);
    switch (item) {
      case PinnedImage p:
        p
          ..x = r.left.roundToDouble()
          ..y = r.top.roundToDouble();
      case BoardNote n:
        n
          ..x = r.left.roundToDouble()
          ..y = r.top.roundToDouble();
      default:
    }
    setState(() {});
  }

  void _resizeUpdate(BoardItem item, Offset delta) {
    final start = _dragStartRect;
    if (start == null) return;
    _recordDrag();
    _dragTotal += delta / _scale;
    switch (item) {
      case PinnedImage p:
        final w = max(80.0, start.width + _dragTotal.dx);
        final r = _snap(
          Rect.fromLTWH(start.left, start.top, w, w * start.height / start.width),
          p.id,
          resize: true,
        );
        p.width = max(80.0, r.width).roundToDouble();
      case BoardNote n:
        final r = _snap(
          Rect.fromLTWH(
            start.left,
            start.top,
            max(160.0, start.width + _dragTotal.dx),
            max(80.0, start.height + _dragTotal.dy),
          ),
          n.id,
          resize: true,
        );
        n
          ..width = max(160.0, r.width).roundToDouble()
          ..height = max(80.0, r.height).roundToDouble();
      default:
    }
    setState(() {});
  }

  /// 拖动、缩放结束（或被打断）：收起参考线；真的动过才通知外面并存盘。
  /// 拖动中只刷新钉图板这一块，不让整个生成页跟着每一下鼠标移动重建（以前很卡）。
  void _dragEnd() {
    _dragStartRect = null;
    setState(() {
      _guides = const [];
      _resizing = null;
      _frameDrag = null;
    });
    if (_dragRecorded) _c.boardChanged();
    _dragRecorded = false;
  }

  /// 双击缩放柄：图恢复默认宽度；便签按文字高度自动调整。
  void _autoSize(BoardItem item) {
    _c.recordBoardUndo();
    switch (item) {
      case PinnedImage p:
        p.width = pinImageWidth;
      case BoardNote n:
        // 宽和高都按文字来：宽按最长的一行（太长的折到 [_noteMaxWidth]），高按折好以后的行数。
        // 用和输入框一样的字体量，左右各留 16，再给光标和误差留一点。
        final style = Theme.of(context).textTheme.bodyLarge!.merge(_noteStyle);
        final text = n.text.isEmpty ? ' ' : n.text;
        TextPainter measure(double maxWidth) => TextPainter(
          text: TextSpan(text: text, style: style),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: maxWidth);
        final natural = measure(double.infinity);
        final width = (natural.width + 32 + 12).clamp(160.0, _noteMaxWidth).ceilToDouble();
        natural.dispose();
        final wrapped = measure(width - 32 - 12);
        n
          ..width = width
          ..height = max(80.0, wrapped.height + 28 + 4 + 16 + 12).ceilToDouble();
        wrapped.dispose();
      default:
    }
    _c.boardChanged();
  }

  // ------------------------------------------------------------- 板子的边

  void _frameDragStart(_Edge edge) {
    _dragStartRect = _frame;
    _dragTotal = Offset.zero;
    _dragRecorded = false;
    setState(() => _frameDrag = edge);
  }

  /// 拖板子的边或角：边对齐网格，不小于 [pinBoardMinWidth] × [pinBoardMinHeight]。
  void _frameDragUpdate(_Edge edge, Offset delta) {
    final start = _dragStartRect;
    if (start == null) return;
    _dragTotal += delta / _scale;
    double snap(double v) => (v / _grid).roundToDouble() * _grid;
    var l = start.left, t = start.top, r = start.right, b = start.bottom;
    if (edge.x < 0) l = min(snap(l + _dragTotal.dx), r - pinBoardMinWidth);
    if (edge.x > 0) r = max(snap(r + _dragTotal.dx), l + pinBoardMinWidth);
    if (edge.y < 0) t = min(snap(t + _dragTotal.dy), b - pinBoardMinHeight);
    if (edge.y > 0) b = max(snap(b + _dragTotal.dy), t + pinBoardMinHeight);
    final next = Rect.fromLTRB(l, t, r, b);
    if (next == _frame) return;
    // 拖过以后就是固定大小，不再自动调整（双击边回到自动）。
    _recordDrag();
    _board.customFrame = next;
    setState(() {});
  }

  /// 屏幕上 [screen] 这一点在不在板子的边上（里外各 12 像素）。
  bool _nearFrameEdge(Offset screen) {
    if (!_boardShown) return false;
    final f = _screenRect(_frame);
    return f.inflate(12).contains(screen) && !f.deflate(12).contains(screen);
  }

  /// 板子四条边、四个角上拖动改大小的地方（看不见，鼠标移上去边框变色、光标变成双箭头）。
  /// 放在板上东西的下面：钉的图贴着边时点图还是拖图。
  List<Widget> _frameHandles() {
    final f = _screenRect(_frame);
    const t = 12.0, c = 20.0;
    Widget handle(_Edge edge, Rect rect) {
      final cursor = edge.y == 0
          ? SystemMouseCursors.resizeLeftRight
          : edge.x == 0
          ? SystemMouseCursors.resizeUpDown
          : edge.x == edge.y
          ? SystemMouseCursors.resizeUpLeftDownRight
          : SystemMouseCursors.resizeUpRightDownLeft;
      Widget child = MouseRegion(
        cursor: cursor,
        onEnter: (_) => setState(() => _frameHover = edge),
        onExit: (_) => setState(() => _frameHover = _frameHover == edge ? null : _frameHover),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onPanStart: (_) => _frameDragStart(edge),
          onPanUpdate: (d) => _frameDragUpdate(edge, d.delta),
          onPanEnd: (_) => _dragEnd(),
          onPanCancel: _dragEnd,
          onDoubleTap: _c.autoSizeBoard,
          child: const SizedBox.expand(),
        ),
      );
      if (edge.x != 0 && edge.y != 0) {
        child = Tooltip(
          message: tr.resizeHint,
          waitDuration: const Duration(milliseconds: 600),
          child: child,
        );
      }
      return Positioned.fromRect(
        key: ValueKey('frame-edge:${edge.x},${edge.y}'),
        rect: rect,
        child: IgnorePointer(ignoring: _arrowMode || _overviewing, child: child),
      );
    }

    return [
      handle((x: -1, y: 0), Rect.fromLTRB(f.left - t / 2, f.top, f.left + t / 2, f.bottom)),
      handle((x: 1, y: 0), Rect.fromLTRB(f.right - t / 2, f.top, f.right + t / 2, f.bottom)),
      handle((x: 0, y: -1), Rect.fromLTRB(f.left, f.top - t / 2, f.right, f.top + t / 2)),
      handle((x: 0, y: 1), Rect.fromLTRB(f.left, f.bottom - t / 2, f.right, f.bottom + t / 2)),
      for (final (x, y) in const [(-1, -1), (1, -1), (-1, 1), (1, 1)])
        handle(
          (x: x, y: y),
          Rect.fromCenter(
            center: Offset(x < 0 ? f.left : f.right, y < 0 ? f.top : f.bottom),
            width: c,
            height: c,
          ),
        ),
    ];
  }

  // ------------------------------------------------------------- 箭头

  /// 箭头一端在板子上的位置：连着东西时取朝向另一端的边上的点。
  Offset? _endPoint(ArrowEnd end, Offset toward) {
    if (end.point != null) return end.point;
    final item = _board.byId(end.itemId!);
    final r = item == null ? null : _rectOf(item);
    if (r == null) return null;
    return _edgePoint(r, toward);
  }

  Offset? _center(ArrowEnd end) {
    if (end.point != null) return end.point;
    final item = _board.byId(end.itemId!);
    return item == null ? null : _rectOf(item)?.center;
  }

  static Offset _edgePoint(Rect r, Offset toward) {
    final c = r.center;
    final d = toward - c;
    if (d.dx == 0 && d.dy == 0) return c;
    final tx = d.dx == 0 ? double.infinity : (r.width / 2) / d.dx.abs();
    final ty = d.dy == 0 ? double.infinity : (r.height / 2) / d.dy.abs();
    return c + d * min(tx, ty);
  }

  (Offset, Offset)? _arrowLine(BoardArrow a) {
    final fc = _center(a.from), tc = _center(a.to);
    if (fc == null || tc == null) return null;
    final from = _endPoint(a.from, tc), to = _endPoint(a.to, fc);
    if (from == null || to == null) return null;
    return (from, to);
  }

  String? _arrowAt(Offset screen) {
    for (final a in _board.arrows) {
      final line = _arrowLine(a);
      if (line == null) continue;
      final p = _toScreen(line.$1), q = _toScreen(line.$2);
      if (_distanceToSegment(screen, p, q) <= 10) return a.id;
    }
    return null;
  }

  static double _distanceToSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len = ab.distanceSquared;
    if (len == 0) return (p - a).distance;
    final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  // ------------------------------------------------------------- 选中和删除

  /// 按下鼠标（或手指）：点中图、便签就选中它，点中箭头就选中箭头，点空白处取消选中。
  /// 用按下而不是点击，选中马上出来（点击要等双击的时间过了才算）。
  void _pointerDown(PointerDownEvent e) {
    if (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryMouseButton) return;
    final world = _toWorld(e.localPosition);
    // 看全部时不选板上的东西（点板子是去钉图板）。
    final overview = _overviewing;
    final item = overview ? null : _itemAt(world);
    final arrow = item == null && !overview ? _arrowAt(e.localPosition) : null;
    // 输出画布上点在板子外面（生成的图那边）：把焦点还回去，免得看不见板子时按键还在改它。
    final onBoard =
        !widget.feed ||
        item != null ||
        arrow != null ||
        (_boardShown && _contentBounds().inflate(12 / _scale).contains(world));
    // 在便签的文字里点：让输入框拿焦点打字；别的地方让板子拿焦点收 Delete、Ctrl+Z。
    final inNoteText = item is BoardNote && world.dy > item.y + 28;
    if (!onBoard) {
      if (_focus.hasFocus) _focus.unfocus();
    } else if (!inNoteText) {
      _focus.requestFocus();
    }
    if (item?.id == _selectedItem && arrow == _selectedArrow) return;
    setState(() {
      _selectedItem = item?.id;
      _selectedArrow = arrow;
    });
  }

  void _pointerHover(PointerHoverEvent e) {
    final world = _toWorld(e.localPosition);
    final overview = _overviewing;
    final arrow = overview || _itemAt(world) != null ? null : _arrowAt(e.localPosition);
    final board = overview && _boardShown && _contentBounds().inflate(12 / _scale).contains(world);
    if (arrow != _hoverArrow || board != _hoverBoard) {
      setState(() {
        _hoverArrow = arrow;
        _hoverBoard = board;
      });
    }
  }

  /// Delete / Backspace 删掉选中的图、便签或箭头；Esc 取消选中；
  /// Ctrl+Z 撤销，Ctrl+Y 或 Ctrl+Shift+Z 重做（按住会连续撤销）。
  /// 焦点在便签的输入框里时不管（按键会先经过这里，再到改文字的快捷键，那时是撤销文字）。
  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent || !node.hasPrimaryFocus) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed || keys.isMetaPressed) {
      final z = e.logicalKey == LogicalKeyboardKey.keyZ;
      if (!z && e.logicalKey != LogicalKeyboardKey.keyY) return KeyEventResult.ignored;
      final changed = z && !keys.isShiftPressed ? _c.undoBoard() : _c.redoBoard();
      if (changed) setState(_dropMissingSelection);
      return KeyEventResult.handled;
    }
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final id = _selectedArrow ?? _selectedItem;
    final exists = id != null && _board.byId(id) != null;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) {
      if (!exists) return KeyEventResult.ignored;
      _c.removeBoardItem(id);
      setState(() => _selectedArrow = _selectedItem = null);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && exists) {
      setState(() => _selectedArrow = _selectedItem = null);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Offset? _doubleTapAt;

  /// 屏幕上 [screen] 这一点在不在板上某样东西上（四周再放宽 16 像素）。
  bool _nearItem(Offset screen) {
    for (final i in _board.items) {
      final r = _rectOf(i);
      if (r != null && _screenRect(r).inflate(16).contains(screen)) return true;
    }
    return false;
  }

  /// 撤销以后选中的东西可能不在了。
  void _dropMissingSelection() {
    if (_selectedItem != null && _board.byId(_selectedItem!) == null) _selectedItem = null;
    if (_selectedArrow != null && _board.byId(_selectedArrow!) == null) _selectedArrow = null;
  }

  void _arrowPanStart(Offset local) {
    final world = _toWorld(local);
    _arrowFrom = _itemAt(world)?.id;
    setState(() {
      _arrowStart = world;
      _arrowEnd = world;
    });
  }

  void _arrowPanEnd() {
    final start = _arrowStart, end = _arrowEnd;
    if (start != null && end != null) {
      final toItem = _itemAt(end)?.id;
      final long = (end - start).distance * _scale > 12;
      if (long && !(toItem != null && toItem == _arrowFrom)) {
        _c.addArrow(
          _arrowFrom != null ? ArrowEnd.item(_arrowFrom!) : ArrowEnd.point(start),
          toItem != null ? ArrowEnd.item(toItem) : ArrowEnd.point(end),
        );
      }
    }
    setState(() {
      _arrowStart = _arrowEnd = null;
      _arrowFrom = null;
    });
  }

  // ------------------------------------------------------------- 界面

  @override
  Widget build(BuildContext context) {
    final board = _board;
    if (widget.feed) {
      return LayoutBuilder(
        builder: (context, box) {
          final size = box.biggest;
          final scaleUp = _c.settings.imageScaleUp;
          _measured(size);
          final resized = size != _size || scaleUp != _scaleUp;
          _size = size;
          _scaleUp = scaleUp;
          // 生成的图离钉图板多远看画面大小，所以在知道大小以后再排。
          final feed = _feedLayout();
          _keepFeedInPlace(feed.groups);
          _followFocus(feed.groups, resized: resized);
          final frame = _screenRect(_frame);
          // 窄条：在钉图板上时右边一条回到生成的图；看着生成的图时左边一条去钉图板；
          // 双击看全部时两条都有。板上什么都没有时没有钉图板，也就没有去钉图板的那条。
          final onBoard = _focused == #board;
          final overview = _focused == _overviewKey;
          final shown = _boardShown;
          final toBoard = !onBoard && shown;
          final toImages = (onBoard || overview) && feed.groups.isNotEmpty;
          return ClipRect(
            child: Stack(
              children: [
                Positioned.fill(
                  child: _canvas(board, feed: feed.slots, groups: feed.groups),
                ),
                if (toBoard)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    child: Center(child: PinsRail(toPins: true, onTap: _goToBoard)),
                  ),
                if (toImages)
                  Positioned(
                    right: 0,
                    top: 0,
                    bottom: 0,
                    child: Center(child: PinsRail(toPins: false, onTap: _goToImages)),
                  ),
                if (shown)
                  Positioned(
                    left: frame.left,
                    top: frame.top - 46,
                    width: max(frame.width, 360),
                    child: _Header(
                      controller: _c,
                      arrowMode: _arrowMode,
                      floating: true,
                      onAddNote: () {
                        final note = _c.addNote(_frame.center);
                        _c.bringToFront(note.id);
                      },
                      onToggleArrow: () => setState(() {
                        _arrowMode = !_arrowMode;
                        _selectedArrow = null;
                      }),
                    ),
                  ),
              ],
            ),
          );
        },
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(
          controller: _c,
          arrowMode: _arrowMode,
          onAddNote: () {
            final center = _toWorld(Offset(_size.width / 2, _size.height / 2));
            final note = _c.addNote(center);
            _c.bringToFront(note.id);
          },
          onToggleArrow: () => setState(() {
            _arrowMode = !_arrowMode;
            _selectedArrow = null;
          }),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              final size = box.biggest;
              _measured(size);
              if (size != _size || _fittedBoard != board.id) {
                final first = _fittedBoard != board.id;
                _size = size;
                if (first) {
                  _fittedBoard = board.id;
                  _fit();
                }
              }
              return ClipRect(child: _canvas(board));
            },
          ),
        ),
      ],
    );
  }

  Widget _canvas(
    PinBoard board, {
    List<_Slot> feed = const [],
    Map<Object, Rect> groups = const {},
  }) {
    final items = [...board.items.where((i) => i is! BoardArrow)]
      ..sort((a, b) => a.z.compareTo(b.z));
    final selected = _selectedArrow == null
        ? null
        : board.arrows.where((a) => a.id == _selectedArrow).firstOrNull;
    final selectedLine = selected == null ? null : _arrowLine(selected);
    final shown = _boardShown;
    final overview = _overviewing;
    var lastScale = 1.0;
    final listener = Listener(
      onPointerDown: _pointerDown,
      onPointerHover: _pointerHover,
      onPointerSignal: (e) {
        if (e is! PointerScrollEvent || _locked) return;
        _camera.stop();
        final ctrl = HardwareKeyboard.instance.isControlPressed;
        if (!widget.feed || ctrl) {
          _zoom(e.scrollDelta.dy > 0 ? 0.9 : 1.1, e.localPosition);
        } else {
          // 输出画布：滚轮上下移动，按住 Shift 左右移动（官网）。
          final d = HardwareKeyboard.instance.isShiftPressed
              ? Offset(e.scrollDelta.dy, 0)
              : e.scrollDelta;
          setState(() => _offset -= d);
        }
      },
      onPointerPanZoomUpdate: (e) {
        // 触控板：两指移动、捏合缩放。
        if (_locked) return;
        _camera.stop();
        setState(() => _offset += e.panDelta);
        if (e.scale != 1) _zoom(e.scale / lastScale, e.localPosition);
        lastScale = e.scale;
      },
      onPointerPanZoomEnd: (_) => lastScale = 1,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
        onDoubleTap: () {
          final at = _doubleTapAt;
          if (_locked || at == null) return;
          _doubleTap(at, feed, groups);
        },
        onTapUp: overview && shown ? _tapWhileOverview : null,
        // 用 scale 手势：一根手指（或鼠标）拖动平移，两根手指捏合缩放（触屏）。
        onScaleStart: (d) {
          lastScale = 1;
          _camera.stop();
          if (_arrowMode) _arrowPanStart(d.localFocalPoint);
        },
        onScaleUpdate: (d) {
          if (_arrowMode) {
            setState(() => _arrowEnd = _toWorld(d.localFocalPoint));
            return;
          }
          if (_locked) return;
          setState(() => _offset += d.focalPointDelta);
          if (d.pointerCount > 1 && d.scale != lastScale) {
            _zoom(d.scale / lastScale, d.localFocalPoint);
            lastScale = d.scale;
          }
        },
        onScaleEnd: (_) {
          if (_arrowMode) _arrowPanEnd();
        },
        child: Stack(
          children: [
            if (shown)
              Positioned.fill(
                child: CustomPaint(
                  painter: _BoardPainter(
                    _screenRect(_frame),
                    _grid * _scale,
                    _offset,
                    hot: _frameHover != null || _frameDrag != null,
                  ),
                ),
              ),
            for (final slot in feed) _feedItem(slot),
            if (shown) ..._frameHandles(),
            for (final item in items) _item(item),
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _ArrowPainter(
                    lines: [
                      for (final a in board.arrows)
                        if (_arrowLine(a) case final l?)
                          (
                            _toScreen(l.$1),
                            _toScreen(l.$2),
                            a.id == _selectedArrow || a.id == _hoverArrow,
                          ),
                      if (_arrowStart != null && _arrowEnd != null)
                        (_toScreen(_arrowStart!), _toScreen(_arrowEnd!), true),
                    ],
                    guides: [
                      for (final g in _guides)
                        g.vertical
                            ? (_toScreen(Offset(g.pos, g.start)), _toScreen(Offset(g.pos, g.end)))
                            : (_toScreen(Offset(g.start, g.pos)), _toScreen(Offset(g.end, g.pos))),
                    ],
                  ),
                ),
              ),
            ),
            if (selected != null && selectedLine != null)
              Positioned(
                left: _toScreen((selectedLine.$1 + selectedLine.$2) / 2).dx - 14,
                top: _toScreen((selectedLine.$1 + selectedLine.$2) / 2).dy - 14,
                child: _RoundButton(
                  icon: Icons.close,
                  tooltip: tr.deleteArrow,
                  onPressed: () {
                    _c.removeBoardItem(selected.id);
                    setState(() => _selectedArrow = null);
                  },
                ),
              ),
            if (board.items.isEmpty && !widget.feed)
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: Text(
                      tr.pinboardHint,
                      style: TextStyle(color: Palette.faint, fontSize: 14),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return Focus(
      focusNode: _focus,
      onKeyEvent: _onKey,
      child: MouseRegion(
        cursor: _hoverArrow != null || (_hoverBoard && overview)
            ? SystemMouseCursors.click
            : MouseCursor.defer,
        child: listener,
      ),
    );
  }

  /// 输出画布上的一张图（[entry] 为空时是还在生成的那张）。点一下选中，鼠标移上去右上角有钉图按钮。
  Widget _feedItem(_Slot slot) {
    final (entry, world, batch, index) = slot;
    final rect = _screenRect(world);
    final settings = _c.settings;
    final live = entry == null ? _c.live : null;
    final sample = index - (live?.firstIndex ?? 0);
    final selected = entry != null && _c.selected == entry && !_c.showingGeneration;
    final shown = selected && _c.showingOriginal ? entry.original ?? entry : entry;
    final pinned = entry != null && _c.isPinned(entry);
    final key = 'feed:${identityHashCode(entry)}';
    final hover = entry != null && _hover == key;
    final frame = live?.frames[sample];
    final empty = frame != null && !frame.hasImage && live?.backing == null;
    return Positioned.fromRect(
      key: ValueKey((batch, index)),
      rect: rect,
      child: MouseRegion(
        onEnter: entry == null ? null : (_) => setState(() => _hover = key),
        onExit: (_) => setState(() => _hover = _hover == key ? null : _hover),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: entry == null ? _c.followGeneration : () => _selectFeed(entry),
          child: Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              CustomPaint(
                painter: empty ? null : TransparencyPainter(settings.transparencyBackground),
                child: OutputPicture(
                  settings: settings,
                  entry: shown,
                  live: live,
                  sample: live == null ? null : sample,
                  errorBuilder: (_, _, _) => ColoredBox(
                    color: Palette.raised,
                    child: Center(child: Icon(Icons.broken_image_outlined, color: Palette.faint)),
                  ),
                ),
              ),
              if (selected)
                IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.all(color: Palette.accent.withValues(alpha: 0.8), width: 2),
                    ),
                  ),
                ),
              // 变体那批最前面的原图（官网标 ORIGINAL）。
              if (entry != null && (entry.variationOriginal || batch == _pendingKey))
                Positioned(
                  left: 10,
                  top: 10,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Palette.background.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        child: Text(
                          tr.sourceImage,
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ),
                ),
              if (entry != null && (hover || pinned))
                Positioned(
                  right: 6,
                  top: 6,
                  child: _RoundButton(
                    icon: pinned ? Icons.push_pin : Icons.push_pin_outlined,
                    tooltip: pinned ? tr.unpin : tr.pinToBoard,
                    active: pinned,
                    onPressed: () => _c.togglePin(entry),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _item(BoardItem item) {
    final rect = _screenRect(_rectOf(item)!);
    final locked = switch (item) {
      PinnedImage p => p.locked,
      BoardNote n => n.locked,
      _ => false,
    };
    final hover = _hover == item.id;
    Widget body = switch (item) {
      PinnedImage p => ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: Image(
          image: p.entry.image,
          fit: BoxFit.fill,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => ColoredBox(
            color: Palette.raised,
            child: Center(child: Icon(Icons.broken_image_outlined, color: Palette.faint)),
          ),
        ),
      ),
      BoardNote n => _NoteBody(
        key: ValueKey(n.id),
        note: n,
        scale: _scale,
        onChanged: (t) {
          n.text = t;
          _c.boardChanged();
        },
        onBeginEdit: _c.recordBoardUndo,
        onFocus: () => _c.bringToFront(n.id),
      ),
      _ => const SizedBox(),
    };
    // 拖动从按下的地方算起，跟手（默认要过了判定距离才开始算，东西会落后鼠标一截）。
    final mover = GestureDetector(
      behavior: HitTestBehavior.translucent,
      dragStartBehavior: DragStartBehavior.down,
      onPanStart: locked || _arrowMode ? null : (_) => _moveStart(item),
      onPanUpdate: locked || _arrowMode ? null : (d) => _moveUpdate(item, d.delta),
      onPanEnd: locked || _arrowMode ? null : (_) => _dragEnd(),
      onPanCancel: locked || _arrowMode ? null : _dragEnd,
      onTap: () => _c.bringToFront(item.id),
    );
    return Positioned.fromRect(
      key: ValueKey(item.id),
      rect: rect,
      // 看全部时板上的东西不能点、不能拖：点板子就是去钉图板。
      child: IgnorePointer(
        ignoring: _arrowMode || _overviewing,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = item.id),
          onExit: (_) => setState(() => _hover = _hover == item.id ? null : _hover),
          child: Stack(
            clipBehavior: Clip.none,
            fit: StackFit.expand,
            children: [
              if (item is PinnedImage) ...[
                body,
                mover,
              ] else ...[
                const IgnorePointer(child: _NoteFrame()),
                mover,
                body,
              ],
              // 下面几层时有时无，都带 key：不带的话按位置对，鼠标移开、按钮那排没了以后
              // 缩放柄会对到按钮原来的位置上被重建，正在拖的缩放就断了（以前缩放卡、参考线留着不消失）。
              // 选中了：描一圈边（按 Delete 删掉）。
              if (_selectedItem == item.id)
                IgnorePointer(
                  key: const ValueKey('selected-outline'),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: Palette.accent, width: 2),
                    ),
                  ),
                ),
              if (hover || locked)
                Positioned(
                  key: const ValueKey('item-buttons'),
                  left: 4,
                  top: 4,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (item is PinnedImage) ...[
                        _RoundButton(
                          icon: Icons.open_in_new,
                          tooltip: tr.goToImage,
                          onPressed: () => _c.goToPinnedImage(item),
                        ),
                        const SizedBox(width: 3),
                      ],
                      _RoundButton(
                        icon: locked ? Icons.lock : Icons.lock_open,
                        tooltip: locked ? tr.unlock : tr.lockPosition,
                        active: locked,
                        onPressed: () => _c.toggleLock(item.id),
                      ),
                      const SizedBox(width: 3),
                      _RoundButton(
                        icon: Icons.close,
                        tooltip: tr.removeFromBoard,
                        onPressed: () => _c.removeBoardItem(item.id),
                      ),
                    ],
                  ),
                ),
              // 缩放柄整个放在框里面（以前伸出去 6 像素，伸出去那截点不到，
              // 双击会落到画布上变成看全部），点得到的范围比看到的大一圈。
              if ((hover || _resizing == item.id) && !locked)
                Positioned(
                  key: const ValueKey('resize-corner'),
                  right: 0,
                  bottom: 0,
                  child: Tooltip(
                    message: tr.scaleHint,
                    waitDuration: const Duration(milliseconds: 600),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.resizeDownRight,
                      child: GestureDetector(
                        key: const ValueKey('resize-handle'),
                        behavior: HitTestBehavior.opaque,
                        dragStartBehavior: DragStartBehavior.down,
                        onPanStart: (_) {
                          _moveStart(item);
                          setState(() => _resizing = item.id);
                        },
                        onPanUpdate: (d) => _resizeUpdate(item, d.delta),
                        onPanEnd: (_) => _dragEnd(),
                        onPanCancel: _dragEnd,
                        onDoubleTap: () => _autoSize(item),
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: Align(
                            alignment: Alignment.bottomRight,
                            child: Container(
                              width: 16,
                              height: 16,
                              margin: const EdgeInsets.all(2),
                              decoration: BoxDecoration(
                                color: Palette.raised,
                                borderRadius: BorderRadius.circular(3),
                                border: Border.all(color: Palette.faint, width: 0.8),
                              ),
                              child: const Icon(Icons.open_in_full, size: 10),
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
      ),
    );
  }
}

/// 便签的卡片底色和顶上那条拖动的地方。
class _NoteFrame extends StatelessWidget {
  const _NoteFrame();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xFF2A2E52),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: const Color(0x99ffffff), width: 0.8),
        boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 6, offset: Offset(0, 2))],
      ),
      child: const SizedBox.expand(),
    );
  }
}

/// 便签的字（板子坐标，跟着板子一起缩放）。
const _noteStyle = TextStyle(fontSize: 28, height: 1.35, color: Colors.white);

/// 自动调整大小时便签最宽多宽，再长的行折下来。
const _noteMaxWidth = 800.0;

/// 便签：顶上一条可以拖动，下面是文字（按板子的缩放一起缩放）。
class _NoteBody extends StatefulWidget {
  const _NoteBody({
    super.key,
    required this.note,
    required this.scale,
    required this.onChanged,
    required this.onBeginEdit,
    required this.onFocus,
  });

  final BoardNote note;
  final double scale;
  final ValueChanged<String> onChanged;

  /// 这次点进来以后第一次改字之前（记一步撤销：一次连续打字只算一步）。
  final VoidCallback onBeginEdit;
  final VoidCallback onFocus;

  @override
  State<_NoteBody> createState() => _NoteBodyState();
}

class _NoteBodyState extends State<_NoteBody> {
  late final _text = TextEditingController(text: widget.note.text);
  final _focus = FocusNode();

  /// 这次点进来以后改过字没有。
  bool _edited = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) return;
      _edited = false;
      widget.onFocus();
    });
    if (widget.note.text.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  /// 撤销、重做改了便签的字：输入框跟着换。
  @override
  void didUpdateWidget(_NoteBody old) {
    super.didUpdateWidget(old);
    final text = widget.note.text;
    if (text != _text.text) {
      _text.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed(String text) {
    if (!_edited) {
      _edited = true;
      widget.onBeginEdit();
    }
    widget.onChanged(text);
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.note;
    return IgnorePointer(
      ignoring: false,
      child: Padding(
        padding: EdgeInsets.only(top: 28 * widget.scale),
        child: FittedBox(
          fit: BoxFit.fill,
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: n.width,
            height: n.height - 28,
            child: Material(
              color: Colors.transparent,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: TextField(
                  controller: _text,
                  focusNode: _focus,
                  readOnly: n.locked,
                  maxLines: null,
                  expands: true,
                  style: _noteStyle,
                  cursorColor: Colors.white,
                  decoration: InputDecoration(
                    hintText: context.l10n.note,
                    hintStyle: const TextStyle(fontSize: 28, color: Color(0x80ffffff)),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    filled: false,
                    isCollapsed: true,
                  ),
                  onChanged: _changed,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Palette.panel.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: onPressed,
          child: SizedBox(
            width: 26,
            height: 26,
            child: Icon(icon, size: 14, color: active ? Palette.accent : Palette.text),
          ),
        ),
      ),
    );
  }
}

/// 顶上一条：左边选板子，右边加便签、画箭头。
class _Header extends StatelessWidget {
  const _Header({
    required this.controller,
    required this.arrowMode,
    required this.onAddNote,
    required this.onToggleArrow,
    this.floating = false,
  });

  final GenerateController controller;
  final bool arrowMode;
  final VoidCallback onAddNote;
  final VoidCallback onToggleArrow;

  /// 在输出画布上：贴在钉图板框的上面。
  final bool floating;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return SizedBox(
      height: floating ? 40 : 48,
      child: Row(
        children: [
          _BoardMenu(controller: c),
          if (floating) const SizedBox(width: 12) else const Spacer(),
          FlatIconButton(
            icon: Icons.sticky_note_2_outlined,
            tooltip: context.l10n.addNote,
            size: 38,
            iconSize: 20,
            onPressed: onAddNote,
          ),
          const SizedBox(width: 4),
          Material(
            color: arrowMode ? Palette.raised : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
            child: FlatIconButton(
              icon: Icons.north_east,
              tooltip: context.l10n.drawArrow,
              size: 38,
              iconSize: 20,
              color: arrowMode ? Palette.accent : null,
              onPressed: onToggleArrow,
            ),
          ),
        ],
      ),
    );
  }
}

/// 「📌 钉图板 ⌄」：换板子、改名、删掉、新建。
class _BoardMenu extends StatelessWidget {
  const _BoardMenu({required this.controller});

  final GenerateController controller;

  String _name(PinBoard b) => b.name.isEmpty ? tr.pinboard : b.name;

  Future<void> _rename(BuildContext context, PinBoard board) async {
    final text = TextEditingController(text: board.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr.rename),
        content: TextField(
          controller: text,
          autofocus: true,
          decoration: InputDecoration(hintText: tr.pinboard),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr.cancel)),
          FilledButton(onPressed: () => Navigator.pop(context, text.text), child: Text(tr.confirm)),
        ],
      ),
    );
    text.dispose();
    if (name != null) controller.renameBoard(board.id, name);
  }

  /// 「3 张图、1 张便签」：板上有什么（没有的那样不写）。
  static String _contents(PinBoard board) {
    final parts = [
      if (board.pins.isNotEmpty) tr.boardImages(board.pins.length),
      if (board.notes.isNotEmpty) tr.boardNotes(board.notes.length),
      if (board.arrows.isNotEmpty) tr.boardArrows(board.arrows.length),
    ];
    return parts.length < 2
        ? parts.join()
        : tr.andList(parts.sublist(0, parts.length - 1).join(tr.listSeparator), parts.last);
  }

  Future<bool> _confirm(BuildContext context, String title, String content, String action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr.neverMind)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(action)),
        ],
      ),
    );
    return ok == true;
  }

  /// 删整块板不能撤销，先问一下（官网直接删）。空板直接删。
  Future<void> _delete(BuildContext context, PinBoard board) async {
    if (board.items.isNotEmpty &&
        !await _confirm(
          context,
          tr.deleteBoardTitle(_name(board)),
          tr.deleteBoardHint(_contents(board)),
          tr.deleteItem,
        )) {
      return;
    }
    controller.deleteBoard(board.id);
  }

  /// 一次拿掉当前这块板上所有东西（只剩一块板时删不了板，就用这个）。
  Future<void> _clear(BuildContext context, PinBoard board) async {
    if (!await _confirm(
      context,
      tr.clearBoardTitle(_name(board)),
      tr.clearBoardHint(_contents(board)),
      tr.clear,
    )) {
      return;
    }
    controller.clearBoard();
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final active = c.activeBoard;
    return MenuAnchor(
      alignmentOffset: const Offset(0, 4),
      menuChildren: [
        for (final b in c.pinBoards)
          SizedBox(
            width: 240,
            child: Row(
              children: [
                Expanded(
                  child: MenuItemButton(
                    onPressed: () => c.setActiveBoard(b.id),
                    child: Text(
                      _name(b),
                      style: TextStyle(
                        fontWeight: b.id == active.id ? FontWeight.w700 : FontWeight.w400,
                        color: b.id == active.id ? Palette.accent : Palette.text,
                      ),
                    ),
                  ),
                ),
                FlatIconButton(
                  icon: Icons.edit_outlined,
                  tooltip: context.l10n.rename,
                  size: 30,
                  iconSize: 14,
                  onPressed: () => _rename(context, b),
                ),
                if (c.pinBoards.length > 1)
                  FlatIconButton(
                    icon: Icons.delete_outline,
                    tooltip: context.l10n.deleteBoard,
                    size: 30,
                    iconSize: 14,
                    onPressed: () => _delete(context, b),
                  ),
                const SizedBox(width: 4),
              ],
            ),
          ),
        const Divider(height: 8),
        MenuItemButton(
          leadingIcon: const Icon(Icons.add, size: 16),
          onPressed: c.addBoard,
          child: Text(context.l10n.newBoard),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.delete_sweep_outlined, size: 16),
          onPressed: active.items.isEmpty ? null : () => _clear(context, active),
          child: Text(context.l10n.clearBoard),
        ),
      ],
      builder: (context, menu, _) => InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: () => GenerationShortcuts.toggleMenu(context, menu),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.push_pin_outlined, size: 18),
              const SizedBox(width: 8),
              Text(
                _name(active),
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 4),
              Icon(Icons.keyboard_arrow_down, size: 20, color: Palette.muted),
            ],
          ),
        ),
      ),
    );
  }
}

/// 板子的底色和网格。[hot]：鼠标停在边上或正在拖边，边框变色。
class _BoardPainter extends CustomPainter {
  final theme = Palette.current;
  _BoardPainter(this.frame, this.cell, this.origin, {this.hot = false});

  final Rect frame;
  final double cell;

  /// 板子坐标原点在屏幕上的位置：网格线画在板子坐标 [pinGrid] 的整数倍上，和拖动时贴齐的一样
  /// （框四周留边，边不一定在网格线上）。
  final Offset origin;
  final bool hot;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(frame, const Radius.circular(6)),
      Paint()..color = Palette.panel,
    );
    if (cell >= 6) {
      final line = Paint()
        ..color = Palette.border.withValues(alpha: 0.45)
        ..strokeWidth = 0.6;
      // 框里面第一条网格线。
      double first(double edge, double zero) =>
          zero + ((edge - zero) / cell + 1e-6).floorToDouble() * cell + cell;
      for (var x = first(frame.left, origin.dx); x < frame.right - 0.5; x += cell) {
        canvas.drawLine(Offset(x, frame.top), Offset(x, frame.bottom), line);
      }
      for (var y = first(frame.top, origin.dy); y < frame.bottom - 0.5; y += cell) {
        canvas.drawLine(Offset(frame.left, y), Offset(frame.right, y), line);
      }
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(frame, const Radius.circular(6)),
      Paint()
        ..color = hot ? Palette.accent : Palette.border
        ..style = PaintingStyle.stroke
        ..strokeWidth = hot ? 2 : 1,
    );
  }

  @override
  bool shouldRepaint(_BoardPainter old) =>
      old.theme != theme ||
      old.frame != frame ||
      old.cell != cell ||
      old.origin != origin ||
      old.hot != hot;
}

/// 箭头和对齐参考线。
class _ArrowPainter extends CustomPainter {
  _ArrowPainter({required this.lines, required this.guides});

  final List<(Offset, Offset, bool)> lines;
  final List<(Offset, Offset)> guides;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (a, b, hot) in lines) {
      final paint = Paint()
        ..color = hot ? Palette.accent : Palette.text
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(a, b, paint);
      final d = b - a;
      if (d.distance < 1) continue;
      final dir = d / d.distance;
      final normal = Offset(-dir.dy, dir.dx);
      final head = Path()
        ..moveTo(b.dx, b.dy)
        ..lineTo((b - dir * 14 + normal * 7).dx, (b - dir * 14 + normal * 7).dy)
        ..lineTo((b - dir * 14 - normal * 7).dx, (b - dir * 14 - normal * 7).dy)
        ..close();
      canvas.drawPath(head, Paint()..color = paint.color);
    }
    final guide = Paint()
      ..color = Palette.accent.withValues(alpha: 0.8)
      ..strokeWidth = 1;
    for (final (a, b) in guides) {
      canvas.drawLine(a, b, guide);
    }
  }

  @override
  bool shouldRepaint(_ArrowPainter old) => true;
}

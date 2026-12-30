import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/generation.dart';
import '../../app/palette.dart';
import '../../core/settings.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
import 'image_area.dart' show TransparencyPainter;
import 'output_picture.dart';
import 'widgets.dart';

/// 对比模式（官网没有；照 Lightroom 的比较视图、Capture One 的对比图做的）：
/// 左边是参照图（当前钉图板上的一张），固定不动；右边是当前选中的图，在历史栏里换图只换右边。
/// 并排时两张图贴着中间排，间距固定（竖图不会各自在半边居中、隔得老远）。
/// 两格的缩放、平移可以一起动；也可以叠在一起拖分割线看；按住空格右边临时换成参照图。
/// 下面列出两张图参数的不同。
class CompareView extends StatefulWidget {
  const CompareView({super.key, required this.controller});

  final GenerateController controller;

  @override
  State<CompareView> createState() => _CompareViewState();
}

/// 一格的镜头：[zoom] 是相对「整张放进格子」的倍数，[center] 是格子中间对着图上哪一点（0 到 1）。
/// 用比例记，两张尺寸不一样的图同步时也对着同一处。
class _Cam {
  double zoom = 1;
  Offset center = const Offset(0.5, 0.5);

  void copyFrom(_Cam o) {
    zoom = o.zoom;
    center = o.center;
  }

  void reset() {
    zoom = 1;
    center = const Offset(0.5, 0.5);
  }
}

/// 一格里图的摆法（格子里的坐标）：[view] 是露出来的那块，[image] 是整张图，超出 [view] 的剪掉。
typedef _Placed = ({Rect view, Rect image});

/// 一格里显示的图。
class _Shown {
  _Shown(this.entry, {this.live});

  final HistoryEntry? entry;
  final LiveBatch? live;
  int get width => live?.width ?? entry!.width;
  int get height => live?.height ?? entry!.height;
}

class _CompareViewState extends State<CompareView> {
  final _leftCam = _Cam(), _ownRightCam = _Cam();
  final _focus = FocusNode(debugLabel: tr.compare);

  /// 按住空格：右边临时显示参照图。
  bool _peek = false;

  /// 叠在一起看时分割线的位置（0 到 1）。
  double _split = 0.5;

  /// 并排时两格中间的缝，也就是两张图之间的距离。
  static const _gap = 12.0;

  GenerateController get _c => widget.controller;
  AppSettings get _s => _c.settings;
  bool get _wipe => _s.compareMode == 'wipe';

  /// 叠在一起看时只有一个镜头；并排时看同步开没开。
  _Cam get _rightCam => _wipe || _s.compareSync ? _leftCam : _ownRightCam;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.space) {
      final down = e is! KeyUpEvent;
      if (down != _peek) setState(() => _peek = down);
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    var delta = 0;
    if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowLeft) delta = -1;
    if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowRight) delta = 1;
    if (delta == 0) return KeyEventResult.ignored;
    _c.selectAdjacent(delta);
    return KeyEventResult.handled;
  }

  void _setMode(String mode) {
    if (_s.compareMode == mode) return;
    _s.compareMode = mode;
    _c.settingsChanged();
  }

  void _toggleSync() {
    // 关掉同步时右边先接着左边现在的样子，不跳。
    if (_s.compareSync) _ownRightCam.copyFrom(_leftCam);
    _s.compareSync = !_s.compareSync;
    _c.settingsChanged();
  }

  // ------------------------------------------------------------- 镜头

  /// 整张图按 [cam] 的缩放显示多大。缩放 1 时整张放进格子（关了「小图放大显示」时不放大）。
  Size _size(Size box, _Cam cam, _Shown s) {
    final w = s.width.toDouble(), h = s.height.toDouble();
    var fit = min(box.width / w, box.height / h);
    if (!_s.imageScaleUp) fit = min(fit, 1.0);
    return Size(w * fit * cam.zoom, h * fit * cam.zoom);
  }

  /// [s] 在 [box] 大小的格子里按 [cam] 摆的位置。
  /// 露出来的那块不超过格子，图比格子窄（矮）时就是图那么大，贴着 [anchor] 那边：
  /// 并排时左边那张贴右边、右边那张贴左边（-1 贴左，0 居中，1 贴右），
  /// 两张图之间总是隔着两格中间那条缝，放大、平移都不变。
  /// 图总是盖满露出来的那块，拖不出空白。
  _Placed _place(Size box, _Cam cam, _Shown s, double anchor) {
    final size = _size(box, cam, s);
    final vw = min(size.width, box.width), vh = min(size.height, box.height);
    final view = Rect.fromLTWH((box.width - vw) * (anchor + 1) / 2, (box.height - vh) / 2, vw, vh);
    final c = _within(cam.center, view.size, size);
    return (
      view: view,
      image: Rect.fromLTWH(
        view.center.dx - c.dx * size.width,
        view.center.dy - c.dy * size.height,
        size.width,
        size.height,
      ),
    );
  }

  /// 镜头中心能到哪：露出来的那块不碰到图外面。
  static Offset _within(Offset center, Size view, Size image) {
    double axis(double c, double visible) {
      final half = visible / 2;
      return half >= 0.5 ? 0.5 : c.clamp(half, 1 - half);
    }

    return Offset(
      axis(center.dx, view.width / image.width),
      axis(center.dy, view.height / image.height),
    );
  }

  void _clamp(_Cam cam, Size box, _Shown s) {
    final size = _size(box, cam, s);
    final view = Size(min(size.width, box.width), min(size.height, box.height));
    cam.center = _within(cam.center, view, size);
  }

  /// 以 [at] 为中心缩放：鼠标下面那一点尽量不动（图还没格子宽时往外边长，横着做不到）。
  void _zoomAt(_Cam cam, Size box, _Shown s, double anchor, Offset at, double factor) {
    final zoom = (cam.zoom * factor).clamp(1.0, 16.0);
    if (zoom == cam.zoom) return;
    // 同步时镜头是两张图共用的，先按这张图能到的范围收一下，从看到的样子开始缩放。
    _clamp(cam, box, s);
    final before = _place(box, cam, s, anchor).image;
    final u = (at.dx - before.left) / before.width, v = (at.dy - before.top) / before.height;
    cam.zoom = zoom;
    final after = _place(box, cam, s, anchor);
    cam.center = Offset(
      u + (after.view.center.dx - at.dx) / after.image.width,
      v + (after.view.center.dy - at.dy) / after.image.height,
    );
    _clamp(cam, box, s);
    setState(() {});
  }

  void _pan(_Cam cam, Size box, _Shown s, Offset delta) {
    if (cam.zoom <= 1) return;
    _clamp(cam, box, s);
    final size = _size(box, cam, s);
    cam.center -= Offset(delta.dx / size.width, delta.dy / size.height);
    _clamp(cam, box, s);
    setState(() {});
  }

  /// 能缩放、拖动的一格：滚轮或触控板捏合缩放（以鼠标为中心），拖动平移，双击复原。
  Widget _interactive({
    required _Cam cam,
    required _Shown? shown,
    required Size box,
    required double anchor,
    required Widget child,
  }) {
    var lastScale = 1.0;
    return Listener(
      onPointerSignal: (e) {
        if (e is! PointerScrollEvent || shown == null) return;
        final factor = e.scrollDelta.dy > 0 ? 1 / 1.15 : 1.15;
        _zoomAt(cam, box, shown, anchor, e.localPosition, factor);
      },
      onPointerPanZoomUpdate: (e) {
        if (shown == null) return;
        _pan(cam, box, shown, e.panDelta);
        if (e.scale != lastScale) {
          _zoomAt(cam, box, shown, anchor, e.localPosition, e.scale / lastScale);
        }
        lastScale = e.scale;
      },
      onPointerPanZoomEnd: (_) => lastScale = 1,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: () => setState(() {
          _leftCam.reset();
          _ownRightCam.reset();
        }),
        onScaleStart: (_) => lastScale = 1,
        onScaleUpdate: (d) {
          if (shown == null) return;
          _pan(cam, box, shown, d.focalPointDelta);
          if (d.pointerCount > 1 && d.scale != lastScale) {
            _zoomAt(cam, box, shown, anchor, d.localFocalPoint, d.scale / lastScale);
            lastScale = d.scale;
          }
        },
        child: MouseRegion(
          cursor: cam.zoom > 1 ? SystemMouseCursors.grab : MouseCursor.defer,
          child: child,
        ),
      ),
    );
  }

  // ------------------------------------------------------------- 画图

  /// 一张图，只露出 [p] 的 view 那块。透明底只画露出来的那块（放大十几倍时整张图画格子太多）。
  Widget _layer(_Shown s, _Placed p) {
    // 放得很大时不做平滑，看得清像素。
    final pixelated = p.image.width / s.width >= 2;
    final previous = s.live == null ? null : _c.selected;
    final image = OutputPicture(
      key: ObjectKey(s.live?.id ?? s.entry!.batch),
      settings: _s,
      entry: s.entry,
      live: s.live,
      placeholder: previous == null ? null : () => Image(image: previous.image, fit: BoxFit.fill),
      quality: pixelated ? FilterQuality.none : FilterQuality.medium,
      errorBuilder: (_, _, _) => ColoredBox(
        color: Palette.raised,
        child: Center(child: Icon(Icons.broken_image_outlined, color: Palette.faint)),
      ),
    );
    return Positioned.fromRect(
      rect: p.view,
      child: CustomPaint(
        painter: TransparencyPainter(_s.transparencyBackground),
        child: ClipRect(
          child: Stack(
            clipBehavior: Clip.none,
            children: [Positioned.fromRect(rect: p.image.shift(-p.view.topLeft), child: image)],
          ),
        ),
      ),
    );
  }

  Widget _tag(String text) => IgnorePointer(
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Palette.panel.withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(text, style: TextStyle(fontSize: 12, color: Palette.muted)),
    ),
  );

  /// 并排时的一格。[anchor]：左边那格 1（图贴右边），右边那格 -1（图贴左边）。
  /// 标签和转圈放在露出来那块靠外的角上，不挡中间对比的地方。
  Widget _pane({
    required Key key,
    required _Cam cam,
    required _Shown? shown,
    required String label,
    required double anchor,
  }) {
    return ClipRect(
      key: key,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final box = constraints.biggest;
          final placed = shown == null ? null : _place(box, cam, shown, anchor);
          final view = placed?.view ?? Offset.zero & box;
          final outerLeft = anchor > 0;
          return _interactive(
            cam: cam,
            shown: shown,
            box: box,
            anchor: anchor,
            child: Stack(
              children: [
                if (shown != null && placed != null)
                  _layer(shown, placed)
                else
                  Positioned.fill(
                    child: Center(child: Icon(Icons.auto_awesome, size: 48, color: Palette.raised)),
                  ),
                Positioned(
                  left: outerLeft ? view.left + 8 : null,
                  right: outerLeft ? null : box.width - view.right + 8,
                  top: view.top + 8,
                  child: _tag(label),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 叠在一起：参照图在分割线左边，当前图在右边，拖分割线左右刷着看。
  Widget _wipeView({required _Shown ref, required _Shown? current}) {
    return ClipRect(
      key: const ValueKey('compare-wipe'),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final box = constraints.biggest;
          final x = (_split * box.width).clamp(0.0, box.width);
          final cam = _leftCam;
          final right = _peek ? ref : current;
          final pr = _place(box, cam, ref, 0);
          final pc = right == null ? null : _place(box, cam, right, 0);
          final cv = pc?.view ?? Offset.zero & box;
          return Stack(
            children: [
              Positioned.fill(
                child: _interactive(
                  cam: cam,
                  shown: current ?? ref,
                  box: box,
                  anchor: 0,
                  child: Stack(
                    children: [
                      if (right != null && pc != null) _layer(right, pc),
                      Positioned.fill(
                        child: ClipRect(
                          clipper: _ClipLeft(_peek ? box.width : x),
                          child: Stack(children: [_layer(ref, pr)]),
                        ),
                      ),
                      Positioned(
                        left: pr.view.left + 8,
                        top: pr.view.top + 8,
                        child: _tag(tr.referenceImageShort),
                      ),
                      if (!_peek)
                        Positioned(
                          right: box.width - cv.right + 8,
                          top: cv.top + 8,
                          child: _tag(tr.current),
                        ),
                    ],
                  ),
                ),
              ),
              if (!_peek)
                Positioned(
                  key: const ValueKey('compare-divider'),
                  left: x - 12,
                  top: 0,
                  bottom: 0,
                  width: 24,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.resizeLeftRight,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragUpdate: (d) => setState(
                        () => _split = (_split + d.delta.dx / box.width).clamp(0.0, 1.0),
                      ),
                      child: Center(
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Container(width: 2, color: Palette.accent),
                            Container(
                              width: 22,
                              height: 40,
                              decoration: BoxDecoration(
                                color: Palette.panel,
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(color: Palette.accent),
                              ),
                              child: const Icon(Icons.drag_indicator, size: 14),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------- 界面

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final refPin = c.compareRef;
    if (refPin == null) return const SizedBox();
    final refEntry = refPin.entry;
    final ref = _Shown(refEntry);

    // 右边：生成中有预览时看预览，否则看选中的那张（按住眼睛时看原图）。
    final entry = c.selected;
    final live = c.showingGeneration ? c.live : null;
    _Shown? current;
    if (live != null && live.current.hasImage) {
      current = _Shown(null, live: live);
    } else if (entry != null) {
      current = _Shown(c.showingOriginal ? entry.original ?? entry : entry);
    }

    final Widget panes;
    if (_wipe) {
      panes = _wipeView(ref: ref, current: current);
    } else {
      panes = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _pane(
              key: const ValueKey('compare-ref'),
              cam: _leftCam,
              shown: ref,
              label: context.l10n.referenceImageShort,
              anchor: 1,
            ),
          ),
          const SizedBox(width: _gap),
          Expanded(
            child: _pane(
              key: const ValueKey('compare-current'),
              cam: _rightCam,
              shown: _peek ? ref : current,
              label: _peek ? context.l10n.referenceImageShort : context.l10n.current,
              anchor: -1,
            ),
          ),
        ],
      );
    }

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      onFocusChange: (on) {
        if (!on && _peek) setState(() => _peek = false);
      },
      child: Listener(
        onPointerDown: (_) => _focus.requestFocus(),
        child: LayoutBuilder(
          builder: (context, bounds) {
            // 矮窗口内避免差异列表把两张对比图压成一条。
            final compact = bounds.maxHeight < 240;
            final diff = entry == null ? null : diffParams(refEntry, entry);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _Toolbar(
                  controller: c,
                  refPin: refPin,
                  onMode: _setMode,
                  onToggleSync: _toggleSync,
                  showDiff: !compact
                      ? null
                      : () => showModalBottomSheet<void>(
                          context: context,
                          backgroundColor: Palette.panel,
                          isScrollControlled: true,
                          showDragHandle: true,
                          builder: (context) => SafeArea(
                            top: false,
                            child: SizedBox(
                              width: double.infinity,
                              height: MediaQuery.sizeOf(context).height * .52,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Padding(
                                    padding: EdgeInsets.fromLTRB(12, 0, 12, 6),
                                    child: Text(
                                      context.l10n.parameterDiff,
                                      style: TextStyle(fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  Expanded(child: _DiffPanel(diff: diff)),
                                ],
                              ),
                            ),
                          ),
                        ),
                ),
                const SizedBox(height: 8),
                Expanded(child: panes),
                if (_s.compareDiff && !compact) ...[
                  const SizedBox(height: 8),
                  _DiffPanel(diff: diff),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 只留左边 [width] 宽。
class _ClipLeft extends CustomClipper<Rect> {
  const _ClipLeft(this.width);

  final double width;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, width.clamp(0, size.width), size.height);

  @override
  bool shouldReclip(_ClipLeft old) => old.width != width;
}

/// 对比模式顶上一条：左边选参照图（当前钉图板上的图），右边并排 / 分割线、同步、
/// 把当前这张当参照、参数差异、退出。
class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.controller,
    required this.refPin,
    required this.onMode,
    required this.onToggleSync,
    this.showDiff,
  });

  final VoidCallback? showDiff;
  final GenerateController controller;
  final PinnedImage refPin;
  final ValueChanged<String> onMode;
  final VoidCallback onToggleSync;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final s = c.settings;
    final wipe = s.compareMode == 'wipe';
    final entry = c.selected;
    Widget toggle(IconData icon, String tip, bool on, VoidCallback? onTap, {Key? key}) => Material(
      key: key,
      color: on ? Palette.raised : Colors.transparent,
      borderRadius: BorderRadius.circular(4),
      child: FlatIconButton(
        icon: icon,
        tooltip: tip,
        size: 34,
        iconSize: 18,
        color: on ? Palette.accent : null,
        onPressed: onTap,
      ),
    );
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          if (MediaQuery.sizeOf(context).width > 360) ...[
            Icon(Icons.push_pin, size: 16, color: Palette.accent),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: 6,
                children: [
                  for (final p in c.activeBoard.pins)
                    _Thumb(
                      key: ValueKey('compare-thumb:${p.id}'),
                      pin: p,
                      selected: p.id == refPin.id,
                      onTap: () => c.setCompareRef(p.id),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          toggle(
            Icons.keyboard_double_arrow_left,
            context.l10n.useRightAsReference,
            false,
            entry == null || entry == refPin.entry ? null : c.compareWithCurrent,
          ),
          const SizedBox(width: 8),
          toggle(Icons.view_column_outlined, context.l10n.sideBySide, !wipe, () => onMode('side')),
          toggle(Icons.compare, context.l10n.wipeCompare, wipe, () => onMode('wipe')),
          toggle(
            s.compareSync || wipe ? Icons.link : Icons.link_off,
            context.l10n.syncCompare,
            s.compareSync || wipe,
            wipe ? null : onToggleSync,
          ),
          const SizedBox(width: 8),
          toggle(
            Icons.difference_outlined,
            context.l10n.parameterDiff,
            s.compareDiff && showDiff == null,
            showDiff ??
                () {
                  s.compareDiff = !s.compareDiff;
                  c.settingsChanged();
                },
          ),
          toggle(Icons.close, context.l10n.exitCompare, false, c.toggleCompare),
        ],
      ),
    );
  }
}

/// 选参照图的小缩略图。
class _Thumb extends StatelessWidget {
  const _Thumb({super.key, required this.pin, required this.selected, required this.onTap});

  final PinnedImage pin;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const h = 36.0;
    final w = (h * pin.entry.width / max(1, pin.entry.height)).clamp(20.0, 72.0);
    return Tooltip(
      message: selected ? context.l10n.comparisonImage : context.l10n.useForComparison,
      waitDuration: const Duration(milliseconds: 500),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(4),
        child: Container(
          width: w + 4,
          height: h + 4,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: selected ? Palette.accent : Colors.transparent, width: 2),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: Image(
              image: pin.entry.image,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              filterQuality: FilterQuality.medium,
              errorBuilder: (_, _, _) => ColoredBox(color: Palette.raised),
            ),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------- 参数差异

/// 两张图参数的不同（参照 → 当前）。
class ParamDiff {
  const ParamDiff({required this.tags, required this.values, this.known = true});

  /// 两张都有参数。有一张没有时只比尺寸和处理。
  final bool known;

  /// 按逗号分开的提示词：哪一栏、参照有当前没有的词、当前多出来的词。
  final List<({String label, List<String> removed, List<String> added})> tags;

  /// 其它参数：哪一项、参照的值、当前的值。
  final List<({String label, String from, String to})> values;

  bool get same => tags.isEmpty && values.isEmpty;
}

/// 比较两张图的参数：提示词、负面、各角色按逗号分开比哪些词多了少了；其它列出不一样的项。
/// 有一张没有参数时（[HistoryEntry.hasParams]）只比尺寸和处理。
ParamDiff diffParams(HistoryEntry ref, HistoryEntry cur) {
  final a = ref.params, b = cur.params;
  final known = ref.hasParams && cur.hasParams;
  final tags = <({String label, List<String> removed, List<String> added})>[];
  void words(String label, String from, String to) {
    List<String> split(String s) => [
      for (final w in s.split(RegExp(r'[,\n]')))
        if (w.trim().isNotEmpty) w.trim().replaceAll(RegExp(r'\s+'), ' '),
    ];
    final x = split(from), y = split(to);
    final xs = x.toSet(), ys = y.toSet();
    final removed = [
      for (final w in x.toSet())
        if (!ys.contains(w)) w,
    ];
    final added = [
      for (final w in y.toSet())
        if (!xs.contains(w)) w,
    ];
    if (removed.isNotEmpty || added.isNotEmpty) {
      tags.add((label: label, removed: removed, added: added));
    }
  }

  if (known) {
    words(tr.prompt, a.prompt, b.prompt);
    words(tr.negativeShort, a.negativePrompt, b.negativePrompt);
    for (var i = 0; i < max(a.characters.length, b.characters.length); i++) {
      final ca = i < a.characters.length ? a.characters[i] : null;
      final cb = i < b.characters.length ? b.characters[i] : null;
      words(tr.characterNumber(i + 1), ca?.prompt ?? '', cb?.prompt ?? '');
      words(tr.characterNegative(i + 1), ca?.uc ?? '', cb?.uc ?? '');
    }
  }

  final values = <({String label, String from, String to})>[];
  void value(String label, Object? from, Object? to) {
    final x = _show(from), y = _show(to);
    if (x != y) values.add((label: label, from: x, to: y));
  }

  if (known) {
    value(tr.model, a.model.label, b.model.label);
    if (a.model.hasEffort || b.model.hasEffort) value(tr.effort, a.effort.label, b.effort.label);
  }
  value(tr.dimensions, '${ref.width} × ${ref.height}', '${cur.width} × ${cur.height}');
  if (known) {
    value(tr.seed, ref.seed, cur.seed);
    value(tr.steps, a.steps, b.steps);
    value(tr.guidance, a.scale, b.scale);
    value(tr.rescale, a.cfgRescale, b.cfgRescale);
    value(tr.sampler, a.sampler.label, b.sampler.label);
    value(tr.noiseSchedule, a.noiseSchedule.label, b.noiseSchedule.label);
    value(tr.qualityTags, a.quality.label, b.quality.label);
    value(tr.negativePreset, a.ucPreset.label, b.ucPreset.label);
    value('Variety+', a.varietyPlus, b.varietyPlus);
    value(tr.method, ref.action.label, cur.action.label);
    if (ref.action == GenerateAction.img2img || cur.action == GenerateAction.img2img) {
      value(tr.strength, a.strength, b.strength);
      value(tr.noise, a.noise, b.noise);
    }
  }
  value(tr.processing, ref.tool ?? tr.none, cur.tool ?? tr.none);
  return ParamDiff(tags: tags, values: values, known: known);
}

String _show(Object? v) => switch (v) {
  null => tr.none,
  true => tr.on,
  false => tr.off,
  double d => d.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), ''),
  _ => '$v',
};

/// 对比模式下面的参数差异：少了的词标红划掉，多了的词标绿，其它参数写「参照 → 当前」。
class _DiffPanel extends StatelessWidget {
  const _DiffPanel({required this.diff});

  /// 右边没有图时为空。
  final ParamDiff? diff;

  @override
  Widget build(BuildContext context) {
    final diff = this.diff;
    final label = TextStyle(fontSize: 12, color: Palette.faint);
    final text = TextStyle(fontSize: 12.5, color: Palette.text);
    // 固定高度：换图时差异多一行少一行，上面两格不跟着变大变小。
    return Container(
      key: const ValueKey('compare-diff'),
      height: 84,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(color: Palette.panel, borderRadius: BorderRadius.circular(6)),
      child: diff == null
          ? null
          : diff.same
          ? Text(
              diff.known ? context.l10n.identicalParameters : context.l10n.noParametersToCompare,
              style: label,
            )
          : SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  for (final t in diff.tags)
                    Text.rich(
                      TextSpan(
                        style: text,
                        children: [
                          TextSpan(text: '${t.label}  ', style: label),
                          for (final w in t.removed)
                            TextSpan(
                              text: '－$w   ',
                              style: TextStyle(
                                color: Palette.dangerText,
                                decoration: TextDecoration.lineThrough,
                                decorationColor: Palette.dangerText,
                              ),
                            ),
                          for (final w in t.added)
                            TextSpan(
                              text: '＋$w   ',
                              style: TextStyle(color: Palette.added),
                            ),
                        ],
                      ),
                    ),
                  if (diff.values.isNotEmpty)
                    Wrap(
                      spacing: 18,
                      runSpacing: 4,
                      children: [
                        for (final v in diff.values)
                          Text.rich(
                            TextSpan(
                              style: text,
                              children: [
                                TextSpan(text: '${v.label}  ', style: label),
                                TextSpan(text: v.from),
                                TextSpan(text: ' → ', style: label),
                                TextSpan(text: v.to),
                              ],
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
    );
  }
}

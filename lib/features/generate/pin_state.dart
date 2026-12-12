part of 'generate_controller.dart';

/// 官网钉图板的常量：默认板子 1680 × 920，钉上去的图宽 416，间隔 48，一块板最多 50 张图。
const pinBoardWidth = 1680.0;
const pinBoardHeight = 920.0;

/// 画布和 1680:920 一样宽或更宽时，新钉的图放在这块里（板子坐标）。
const pinBoardDefaultBox = Rect.fromLTWH(0, 0, pinBoardWidth, pinBoardHeight);

/// 自动调整的框在东西四周留的边（官网：左右 56，上 20，下 56）。
const pinFramePadSide = 56.0;
const pinFramePadTop = 20.0;
const pinFramePadBottom = 56.0;

/// [r] 四周留出 [pinFramePadSide] 这些边。
Rect padPinFrame(Rect r) => Rect.fromLTRB(
  r.left - pinFramePadSide,
  r.top - pinFramePadTop,
  r.right + pinFramePadSide,
  r.bottom + pinFramePadBottom,
);

/// 框里面去掉留边、能放图的地方。
Rect _unpadPinFrame(Rect r) => Rect.fromLTRB(
  r.left + pinFramePadSide,
  r.top + pinFramePadTop,
  r.right - pinFramePadSide,
  r.bottom - pinFramePadBottom,
);

/// 空板、画布和 1680:920 一样宽或更宽时板子的框：[pinBoardDefaultBox] 四周留边。
const pinBoardFrame = Rect.fromLTRB(
  -pinFramePadSide,
  -pinFramePadTop,
  pinBoardWidth + pinFramePadSide,
  pinBoardHeight + pinFramePadBottom,
);

/// 板子最宽的长宽比（1680:920）和最窄的（官网 0.55）。
const pinBoardMaxAspect = pinBoardWidth / pinBoardHeight;
const pinBoardMinAspect = 0.55;

/// 官网板子默认的那块：面积和 1680 × 920 一样，长宽比跟着画布（[aspect] 是画布的宽 / 高，
/// 夹在 [pinBoardMinAspect] 到 [pinBoardMaxAspect] 之间，不知道时按最宽的），右下角固定在 (1680, 920)。
/// 新钉的图从它的右下角开始放。
Rect pinBoardBox([double? aspect]) {
  final a = aspect == null || !aspect.isFinite || aspect <= 0
      ? pinBoardMaxAspect
      : aspect.clamp(pinBoardMinAspect, pinBoardMaxAspect);
  final w = sqrt(pinBoardWidth * pinBoardHeight * a).roundToDouble();
  final h = (w / a).roundToDouble();
  return Rect.fromLTRB(pinBoardWidth - w, pinBoardHeight - h, pinBoardWidth, pinBoardHeight);
}

/// 板上网格一格多大；拖板子的边、自动长大时边都对齐到网格上。
const pinGrid = 40.0;

/// 拖板子的边时最小能缩到多大。
const pinBoardMinWidth = 480.0;
const pinBoardMinHeight = 320.0;
const pinImageWidth = 416.0;
const pinGap = 48.0;
const pinBoardLimit = 50;

/// 每块钉图板最多能撤销几步。
const pinUndoLimit = 50;

/// 钉图板上的一样东西：图、便签或箭头。
sealed class BoardItem {
  BoardItem(this.id, this.z);

  final String id;

  /// 叠放次序，大的在上面。
  int z;
}

/// 钉上去的图（官网的 pin），高度按图的比例算。
class PinnedImage extends BoardItem {
  PinnedImage(
    super.id,
    super.z, {
    required this.entry,
    required this.x,
    required this.y,
    this.width = pinImageWidth,
  });

  final HistoryEntry entry;
  double x;
  double y;
  double width;
  bool locked = false;

  double get height => max(1, (width * entry.height / max(1, entry.width)).roundToDouble());
  Rect get rect => Rect.fromLTWH(x, y, width, height);
}

/// 便签（官网默认 460 × 300）。
class BoardNote extends BoardItem {
  BoardNote(
    super.id,
    super.z, {
    required this.x,
    required this.y,
    this.width = 460,
    this.height = 300,
  });

  double x;
  double y;
  double width;
  double height;
  String text = '';
  bool locked = false;

  Rect get rect => Rect.fromLTWH(x, y, width, height);
}

/// 箭头的一端：连在某样东西上，或者只是板上的一个点。
class ArrowEnd {
  const ArrowEnd.item(String this.itemId) : point = null;
  const ArrowEnd.point(Offset this.point) : itemId = null;

  final String? itemId;
  final Offset? point;
}

class BoardArrow extends BoardItem {
  BoardArrow(super.id, super.z, {required this.from, required this.to});

  final ArrowEnd from;
  final ArrowEnd to;
}

/// 拷贝一样东西（撤销记录里存的是拷贝，之后板上再改也不影响）。
BoardItem _cloneItem(BoardItem i) => switch (i) {
  PinnedImage p => PinnedImage(
    p.id,
    p.z,
    entry: p.entry,
    x: p.x,
    y: p.y,
    width: p.width,
  )..locked = p.locked,
  BoardNote n =>
    BoardNote(n.id, n.z, x: n.x, y: n.y, width: n.width, height: n.height)
      ..text = n.text
      ..locked = n.locked,
  BoardArrow a => BoardArrow(a.id, a.z, from: a.from, to: a.to),
};

class PinBoard {
  PinBoard(this.id, this.name);

  final String id;

  /// 名字；第一块没起名时显示成「钉图板」。
  String name;
  final List<BoardItem> items = [];

  /// 拖边改过的框（板子坐标）。没改过时为空：框自动调整（官网的「自動調整」），
  /// 跟着画布比例（[pinBoardBox]），再包住板上的图和便签，四周留边。双击边回到自动。
  Rect? customFrame;

  /// 板子的框。[aspect] 是画布的宽 / 高，自动调整时用。
  Rect frameFor([double? aspect]) => customFrame ?? autoPinFrame(this, aspect);

  Iterable<PinnedImage> get pins => items.whereType<PinnedImage>();
  Iterable<BoardNote> get notes => items.whereType<BoardNote>();
  Iterable<BoardArrow> get arrows => items.whereType<BoardArrow>();

  BoardItem? byId(String id) => items.where((e) => e.id == id).firstOrNull;

  /// 图和便签占的地方（新钉的图要避开它们）。
  List<Rect> get rects => [
    for (final i in items)
      if (i is PinnedImage) i.rect else if (i is BoardNote) i.rect,
  ];

  int get topZ => items.fold(0, (m, e) => max(m, e.z));
}

/// 一步撤销记的东西：改之前板上所有东西的拷贝和拖边改过的框（没改过为空）。
typedef _BoardStep = ({List<BoardItem> items, Rect? frame});

/// 官网新钉一张图时放的位置：从 [box]（自动调整的板子是 [pinBoardBox]，拖边改过的是它的框去掉留边）
/// 右下角开始，一列列往左找空位，每列从下往上叠。一排放不下时往左边、上面放：
/// 往左排得越宽，每列能往上叠得越高（按 [box] 的长宽比）。
Offset placeNewPin(List<Rect> rects, double height, [Rect box = pinBoardDefaultBox]) {
  // 按左上角为原点算。
  final origin = box.topLeft;
  final local = [for (final r in rects) r.shift(-origin)];
  final bw = box.width, bh = box.height;
  var left = 0.0;
  for (final r in local) {
    left = min(left, r.left);
  }
  var right = bw;
  for (var n = 0; n < 500; n++) {
    final x = right - pinImageWidth;
    final span = bw - min(left, x);
    final top = bh - max(bh, span * bh / bw);
    final column = local.where((r) => r.left < x + pinImageWidth && r.right > x).toList();
    var y = bh - height;
    var moved = true;
    while (moved) {
      moved = false;
      for (final r in column) {
        if (y < r.bottom && y + height > r.top) {
          y = r.top - pinGap - height;
          moved = true;
        }
      }
    }
    if (column.isEmpty || y >= top) return origin + Offset(x, y);
    right = min(right - pinImageWidth - pinGap, column.map((r) => r.left).reduce(min) - pinGap);
  }
  return origin + Offset(bw - pinImageWidth, bh - height);
}

/// 拖边改过的板子装不下 [rects]：往外长到装得下，长出去的边对齐网格（往外取），没动的边不变。
/// 都在板子里时原样返回。
Rect growPinFrame(Rect frame, Iterable<Rect> rects) {
  var u = frame;
  for (final r in rects) {
    u = u.expandToInclude(r);
  }
  if (u == frame) return frame;
  double down(double v) => ((v + 1e-6) / pinGrid).floorToDouble() * pinGrid;
  double up(double v) => ((v - 1e-6) / pinGrid).ceilToDouble() * pinGrid;
  return Rect.fromLTRB(
    u.left < frame.left ? down(u.left) : frame.left,
    u.top < frame.top ? down(u.top) : frame.top,
    u.right > frame.right ? up(u.right) : frame.right,
    u.bottom > frame.bottom ? up(u.bottom) : frame.bottom,
  );
}

/// 自动调整的框（官网）：默认那块（[pinBoardBox]，跟着画布比例）和板上的图、便签合起来，
/// 四周留边（[padPinFrame]）。拿掉、挪回来时跟着缩回去。
Rect autoPinFrame(PinBoard board, [double? aspect]) =>
    padPinFrame(board.rects.fold(pinBoardBox(aspect), (u, r) => u.expandToInclude(r)));

/// 钉图板的操作。
extension PinActions on GenerateController {
  PinBoard get activeBoard =>
      pinBoards.firstWhere((b) => b.id == activeBoardId, orElse: () => pinBoards.first);

  /// 有没有哪块板上钉了东西（官网据此显示去钉图板的入口）。
  bool get hasPins => pinBoards.any((b) => b.items.isNotEmpty);

  bool isPinned(HistoryEntry entry) => activeBoard.pins.any((p) => p.entry == entry);

  /// 当前这块板的框（自动调整时跟着 [pinCanvasAspect]）。
  Rect get boardFrame => activeBoard.frameFor(pinCanvasAspect);

  // ----------------------------------------------------------- 对比模式

  /// 对比模式（官网没有）：图片区分成两格，左边是参照图（当前钉图板上的一张），
  /// 右边是当前选中的图，换图只换右边。板上没图时不算开着。
  bool get comparing => _comparing && activeBoard.pins.isNotEmpty;

  /// 对比的参照图：选的那张；没选或者它不在板上了，就用最新钉的那张。
  PinnedImage? get compareRef {
    final pins = activeBoard.pins;
    return pins.where((p) => p.id == compareRefId).firstOrNull ?? pins.lastOrNull;
  }

  /// 图片区的「对比」按钮：开或关对比模式。板上还没有图时，先把当前这张钉上当参照。
  void toggleCompare() {
    if (comparing) {
      _comparing = false;
      notifyListeners();
      return;
    }
    if (activeBoard.pins.isEmpty) {
      final e = selected;
      if (e == null) return;
      togglePin(e);
      final pin = activeBoard.pins.lastOrNull;
      if (pin == null) return;
      compareRefId = pin.id;
    }
    _comparing = true;
    viewingPins = false;
    notifyListeners();
  }

  /// 换一张钉图当参照。
  void setCompareRef(String pinId) {
    if (compareRefId == pinId) return;
    compareRefId = pinId;
    notifyListeners();
  }

  /// 把右边正在看的这张当参照（还没钉就先钉上）。
  void compareWithCurrent() {
    final e = selected;
    if (e == null) return;
    if (!isPinned(e)) togglePin(e);
    final pin = activeBoard.pins.where((p) => p.entry == e).firstOrNull;
    if (pin == null) return;
    compareRefId = pin.id;
    notifyListeners();
  }

  /// 对比模式里用方向键换图：[delta] 为 -1 是历史里上面一张（更新的），1 是下面一张。
  void selectAdjacent(int delta) {
    if (history.isEmpty) return;
    final i = selected == null ? -1 : history.indexOf(selected!);
    final next = i < 0 ? 0 : (i + delta).clamp(0, history.length - 1);
    if (next == i) return;
    select(history[next]);
  }

  String _newId() => '${DateTime.now().microsecondsSinceEpoch}-${_pinSeq++}';

  /// 图片下方的「钉图」按钮：钉到当前的板上，已经钉了就拿掉。
  void togglePin(HistoryEntry entry) {
    final board = activeBoard;
    final existing = board.pins.where((p) => p.entry == entry).firstOrNull;
    if (existing != null) {
      removeBoardItem(existing.id);
      return;
    }
    if (board.pins.length >= pinBoardLimit) {
      _fail('这块钉图板已经钉满 $pinBoardLimit 张了。先拿掉一张，或者新建一块板。');
      return;
    }
    final height = max(
      1.0,
      (pinImageWidth * max(1e-4, entry.height / max(1, entry.width))).roundToDouble(),
    );
    final custom = board.customFrame;
    final at = placeNewPin(
      board.rects,
      height,
      custom == null ? pinBoardBox(pinCanvasAspect) : _unpadPinFrame(custom),
    );
    recordBoardUndo();
    final pin = PinnedImage(_newId(), board.topZ + 1, entry: entry, x: at.dx, y: at.dy);
    board.items.add(pin);
    // 拖边改过的板子放不下、落到外面时，跟着长大把它连留边装进去（自动调整的本来就包住所有东西）。
    if (custom != null) board.customFrame = growPinFrame(custom, [padPinFrame(pin.rect)]);
    _boardsChanged();
  }

  /// 双击板子的边：回到自动调整（官网「ダブルクリックで自動調整」）。
  void autoSizeBoard() {
    final board = activeBoard;
    if (board.customFrame == null) return;
    recordBoardUndo();
    board.customFrame = null;
    _boardsChanged();
  }

  /// 在 [center] 处加一张便签。
  BoardNote addNote(Offset center) {
    final board = activeBoard;
    recordBoardUndo();
    final note = BoardNote(
      _newId(),
      board.topZ + 1,
      x: (center.dx - 230).roundToDouble(),
      y: (center.dy - 150).roundToDouble(),
    );
    board.items.add(note);
    _boardsChanged();
    return note;
  }

  void addArrow(ArrowEnd from, ArrowEnd to) {
    final board = activeBoard;
    recordBoardUndo();
    board.items.add(BoardArrow(_newId(), board.topZ + 1, from: from, to: to));
    _boardsChanged();
  }

  /// 拖动、缩放、改便签文字之后刷新。
  void boardChanged() => _boardsChanged();

  void bringToFront(String id) {
    final board = activeBoard;
    final item = board.byId(id);
    if (item == null || item.z == board.topZ) return;
    item.z = board.topZ + 1;
    _boardsChanged();
  }

  void toggleLock(String id) {
    final item = activeBoard.byId(id);
    if (item is! PinnedImage && item is! BoardNote) return;
    recordBoardUndo();
    if (item is PinnedImage) item.locked = !item.locked;
    if (item is BoardNote) item.locked = !item.locked;
    _boardsChanged();
  }

  /// 拿掉一样东西，连着它的箭头一起拿掉（和官网一样）。
  void removeBoardItem(String id) {
    if (activeBoard.byId(id) == null) return;
    recordBoardUndo();
    activeBoard.items.removeWhere(
      (e) => e.id == id || (e is BoardArrow && (e.from.itemId == id || e.to.itemId == id)),
    );
    _boardsChanged();
  }

  /// 清空当前这块板：钉的图、便签、箭头都拿掉，板子回到自动调整。能撤销。
  void clearBoard() {
    final board = activeBoard;
    if (board.items.isEmpty && board.customFrame == null) return;
    recordBoardUndo();
    board.items.clear();
    board.customFrame = null;
    _boardsChanged();
  }

  /// 新建一块板（官网叫「板 N」）并切过去。
  void addBoard() {
    final board = PinBoard(_newId(), '钉图板 ${pinBoards.length + 1}');
    pinBoards.add(board);
    activeBoardId = board.id;
    _boardsChanged();
  }

  void renameBoard(String id, String name) {
    final board = pinBoards.where((b) => b.id == id).firstOrNull;
    if (board == null) return;
    board.name = name.trim();
    _boardsChanged();
  }

  /// 删掉一块板；只剩一块时不让删。
  void deleteBoard(String id) {
    if (pinBoards.length <= 1) return;
    final i = pinBoards.indexWhere((b) => b.id == id);
    if (i < 0) return;
    pinBoards.removeAt(i);
    _boardUndo.remove(id);
    _boardRedo.remove(id);
    if (activeBoardId == id) activeBoardId = pinBoards[max(0, i - 1)].id;
    _boardsChanged();
  }

  void setActiveBoard(String id) {
    if (activeBoardId == id) return;
    activeBoardId = id;
    _boardsChanged();
  }

  // ----------------------------------------------------------- 撤销 / 重做

  /// 改当前这块板之前调用：记下现在的样子，之后可以撤销回来。新的改动会清掉重做。
  void recordBoardUndo() {
    final board = activeBoard;
    _pushBoardStep(_boardUndo, board);
    _boardRedo.remove(board.id);
  }

  bool get canUndoBoard => _boardUndo[activeBoardId]?.isNotEmpty ?? false;
  bool get canRedoBoard => _boardRedo[activeBoardId]?.isNotEmpty ?? false;

  /// Ctrl+Z：当前这块板回到上一步。没有能撤销的时返回 false。
  bool undoBoard() => _stepBoard(_boardUndo, _boardRedo);

  /// Ctrl+Y / Ctrl+Shift+Z：重做撤销掉的那一步。
  bool redoBoard() => _stepBoard(_boardRedo, _boardUndo);

  void _pushBoardStep(Map<String, List<_BoardStep>> stacks, PinBoard board) {
    final stack = stacks.putIfAbsent(board.id, () => [])
      ..add((items: [for (final i in board.items) _cloneItem(i)], frame: board.customFrame));
    if (stack.length > pinUndoLimit) stack.removeAt(0);
  }

  bool _stepBoard(Map<String, List<_BoardStep>> from, Map<String, List<_BoardStep>> to) {
    final board = activeBoard;
    final stack = from[board.id];
    if (stack == null || stack.isEmpty) return false;
    _pushBoardStep(to, board);
    final step = stack.removeLast();
    board.customFrame = step.frame;
    // 这期间从历史里拿掉的图不再钉回来，连着它们的箭头也不要。
    final inHistory = history.toSet();
    final kept = [
      for (final i in step.items)
        if (i is! PinnedImage || inHistory.contains(i.entry)) i,
    ];
    final ids = {for (final i in kept) i.id};
    bool attached(ArrowEnd e) => e.itemId == null || ids.contains(e.itemId);
    board.items
      ..clear()
      ..addAll([
        for (final i in kept)
          if (i is! BoardArrow || (attached(i.from) && attached(i.to))) i,
      ]);
    _boardsChanged();
    return true;
  }

  /// 图片区切到钉图板或切回生成的图。
  void showPinBoard(bool on) {
    if (viewingPins == on) return;
    viewingPins = on;
    // 去看钉图板时退出对比，也不再看生成中的那批（官网看钉图板也是换了选中的那组）。
    if (on) {
      _comparing = false;
      followingGeneration = false;
    }
    notifyListeners();
  }

  /// 钉上的图左上角「去看原图」：选中它，切回生成的图。
  void goToPinnedImage(PinnedImage pin) {
    selected = pin.entry;
    viewingPins = false;
    followingGeneration = false;
    notifyListeners();
  }

  /// 历史里删掉的图从所有板上拿掉（官网的钉图只认历史里还有的图）。
  void _unpinGone(Set<HistoryEntry> gone) {
    for (final board in pinBoards) {
      final ids = {
        for (final p in board.pins)
          if (gone.contains(p.entry)) p.id,
      };
      board.items.removeWhere(
        (e) =>
            ids.contains(e.id) ||
            (e is BoardArrow && (ids.contains(e.from.itemId) || ids.contains(e.to.itemId))),
      );
    }
    if (activeBoard.pins.isEmpty) _comparing = false;
    _scheduleBoardSave();
  }
}

// ------------------------------------------------------------- 存盘

/// 把所有钉图板编成 JSON。钉上的图记文件路径（没存上文件的图记不住，不记）。
Map<String, Object?> _encodeBoards(GenerateController c) {
  Map<String, Object?> end(ArrowEnd e) =>
      e.itemId != null ? {'item': e.itemId} : {'x': e.point!.dx, 'y': e.point!.dy};
  return {
    'version': 1,
    'active': c.activeBoardId,
    'boards': [
      for (final b in c.pinBoards)
        {
          'id': b.id,
          'name': b.name,
          // 拖边改过的框（官网也叫 size）；自动调整的不存。
          if (b.customFrame case final f?)
            'size': {'x': f.left, 'y': f.top, 'width': f.width, 'height': f.height},
          'items': [
            for (final i in b.items)
              switch (i) {
                PinnedImage p when p.entry.file != null => {
                  'type': 'pin',
                  'id': p.id,
                  'z': p.z,
                  'file': p.entry.file!.path,
                  'x': p.x,
                  'y': p.y,
                  'width': p.width,
                  'locked': p.locked,
                },
                BoardNote n => {
                  'type': 'note',
                  'id': n.id,
                  'z': n.z,
                  'x': n.x,
                  'y': n.y,
                  'width': n.width,
                  'height': n.height,
                  'text': n.text,
                  'locked': n.locked,
                },
                BoardArrow a => {
                  'type': 'arrow',
                  'id': a.id,
                  'z': a.z,
                  'from': end(a.from),
                  'to': end(a.to),
                },
                _ => null,
              },
          ].nonNulls.toList(),
        },
    ],
  };
}

/// 读回钉图板。钉上的图按文件路径对回历史里的那张，历史里已经没有的不钉；
/// 连着它们的箭头也一起去掉。读不懂的东西跳过。
void _restoreBoards(GenerateController c, Object? data) {
  if (data is! Map || data['boards'] is! List) return;
  final byPath = {
    for (final e in c.history)
      if (e.file != null) e.file!.path: e,
  };
  double? num_(Object? v) => v is num && v.isFinite ? v.toDouble() : null;
  ArrowEnd? end(Object? v) {
    if (v is! Map) return null;
    if (v['item'] case final String id) return ArrowEnd.item(id);
    final x = num_(v['x']), y = num_(v['y']);
    return x == null || y == null ? null : ArrowEnd.point(Offset(x, y));
  }

  final boards = <PinBoard>[];
  for (final b in data['boards'] as List) {
    if (b is! Map || b['id'] is! String) continue;
    final board = PinBoard(b['id'] as String, b['name'] is String ? b['name'] as String : '');
    final items = b['items'] is List ? b['items'] as List : const [];
    final arrows = <Map>[];
    for (final i in items) {
      if (i is! Map || i['id'] is! String) continue;
      final id = i['id'] as String;
      final z = i['z'] is int ? i['z'] as int : 0;
      final x = num_(i['x']), y = num_(i['y']);
      switch (i['type']) {
        case 'pin':
          final entry = byPath[i['file']];
          if (entry == null || x == null || y == null) continue;
          board.items.add(
            PinnedImage(id, z, entry: entry, x: x, y: y, width: num_(i['width']) ?? pinImageWidth)
              ..locked = i['locked'] == true,
          );
        case 'note':
          if (x == null || y == null) continue;
          board.items.add(
            BoardNote(
                id,
                z,
                x: x,
                y: y,
                width: num_(i['width']) ?? 460,
                height: num_(i['height']) ?? 300,
              )
              ..text = i['text'] is String ? i['text'] as String : ''
              ..locked = i['locked'] == true,
          );
        case 'arrow':
          arrows.add(i);
      }
    }
    // 箭头最后加：连着的东西没读回来就不要这根箭头。
    for (final a in arrows) {
      final from = end(a['from']), to = end(a['to']);
      if (from == null || to == null) continue;
      if ([from, to].any((e) => e.itemId != null && board.byId(e.itemId!) == null)) continue;
      board.items.add(
        BoardArrow(a['id'] as String, a['z'] is int ? a['z'] as int : 0, from: from, to: to),
      );
    }
    // 拖边改过的框。没有就是自动调整（上一版存的 frame 是自动长大的结果，不认，也按自动调整）。
    final f = b['size'];
    final fx = f is Map ? num_(f['x']) : null, fy = f is Map ? num_(f['y']) : null;
    final fw = f is Map ? num_(f['width']) : null, fh = f is Map ? num_(f['height']) : null;
    if (fx != null && fy != null && fw != null && fh != null && fw > 0 && fh > 0) {
      board.customFrame = Rect.fromLTWH(fx, fy, fw, fh);
    }
    boards.add(board);
  }
  if (boards.isEmpty) return;
  c.pinBoards
    ..clear()
    ..addAll(boards);
  final active = data['active'];
  c.activeBoardId = boards.any((b) => b.id == active) ? active as String : boards.first.id;
}

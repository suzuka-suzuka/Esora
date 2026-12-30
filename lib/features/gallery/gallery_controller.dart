import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/foundation.dart';

import '../../api/models.dart';
import '../../core/favorites.dart';
import '../../core/image_ops.dart';
import '../../core/image_store.dart';
import '../../core/recycle_bin.dart';
import '../../core/settings.dart';
import 'gallery_index.dart';

enum ScopeKind { all, favorites, folder }

/// 先选在哪儿看，再选其中的一个月或一天。
class GalleryScope {
  const GalleryScope._(this.kind, this.folder, this.month, this.day);
  const GalleryScope.all() : this._(ScopeKind.all, null, null, null);
  const GalleryScope.favorites() : this._(ScopeKind.favorites, null, null, null);
  const GalleryScope.folder(String folder) : this._(ScopeKind.folder, folder, null, null);

  final ScopeKind kind;
  final String? folder;
  final DateTime? month;
  final DateTime? day;

  GalleryScope _withDate(DateTime? month, [DateTime? day]) =>
      GalleryScope._(kind, folder, month, day);

  bool inPlace(GalleryItem item, Set<String> favorites) => switch (kind) {
    ScopeKind.all => true,
    ScopeKind.favorites => favorites.contains(galleryPathKey(item.path)),
    ScopeKind.folder => galleryPathKey(
      item.path,
    ).startsWith(galleryPathKey(folder!) + Platform.pathSeparator),
  };

  bool contains(GalleryItem item, Set<String> favorites) {
    if (!inPlace(item, favorites)) return false;
    if (month == null) return true;
    final t = item.time;
    return t.year == month!.year && t.month == month!.month && (day == null || t.day == day!.day);
  }

  bool samePlace(GalleryScope other) =>
      kind == other.kind &&
      (folder == null || galleryPathKey(other.folder!) == galleryPathKey(folder!));

  @override
  bool operator ==(Object other) =>
      other is GalleryScope && samePlace(other) && month == other.month && day == other.day;

  @override
  int get hashCode =>
      Object.hash(kind, month, day, folder == null ? null : galleryPathKey(folder!));
}

/// 同一天的图（按天分组显示）。
typedef GalleryDay = ({DateTime day, List<GalleryItem> items});

/// 图库：存图文件夹和另外加的文件夹里的图，筛选、选中、收藏、删除。
class GalleryController extends ChangeNotifier implements ImageFavorites {
  GalleryController({
    required this.settings,
    required this.imageStore,
    this.store,
    this.onSettingsChanged,
    this.recycle = moveToRecycleBin,
  });

  final AppSettings settings;
  final ImageStore imageStore;
  final GalleryStore? store;

  /// 收藏、文件夹、缩略图大小这些改了以后调用，由外面保存设置。
  final VoidCallback? onSettingsChanged;

  /// 把文件移到回收站，返回没移走的（测试时换成直接删）。
  final Future<List<String>> Function(List<String> paths) recycle;

  List<GalleryItem> _all = [];
  Map<String, GalleryItem> _known = {};
  bool loading = false;
  bool loaded = false;
  bool _again = false;
  Future<void>? _running;
  bool _disposed = false;

  GalleryScope _scope = const GalleryScope.all();
  String _query = '';
  ImageModel? _model;
  GalleryKind? _kind;

  /// 右边详情显示的那张（键是 [galleryPathKey]）。
  String? _focused;

  /// Ctrl / Shift 多选的几张；空的时候只有 [_focused] 那一张算选中。
  final Set<String> _selected = {};
  String? _anchor;

  List<GalleryItem>? _visible;
  List<GalleryDay>? _days;
  Set<String>? _favoriteKeys;

  // ---- 数据 ----

  List<String> get roots => [imageStore.root.path, ...settings.galleryFolders];

  /// 显示的图有几张（收藏文件夹里和原图重复的那份不算）。
  int get total => _shown.length;

  /// 看一遍文件夹：新的、改过的图读进来，不在了的拿掉。正在看时又叫了一次，看完再看一遍，
  /// 两次都看完才返回。
  Future<void> refresh() {
    if (_running != null) {
      _again = true;
      return _running!;
    }
    return _running = _refresh().whenComplete(() => _running = null);
  }

  Future<void> _refresh() async {
    loading = true;
    _notify();
    try {
      if (!loaded && store != null) _known = await store!.load();
      do {
        _again = false;
        final items = await scanGallery(roots, _known);
        final changed =
            items.length != _known.length ||
            items.any((i) => !identical(_known[galleryPathKey(i.path)], i));
        _known = {for (final i in items) galleryPathKey(i.path): i};
        _all = items;
        _shownCache = null;
        if (changed) await _saveIndex();
      } while (_again && !_disposed);
      if (settings.galleryFavorites.isNotEmpty && !_disposed) await _migrateFavorites();
    } finally {
      loading = false;
      loaded = true;
      _dataChanged();
    }
  }

  /// 索引只是缓存，存不上也不影响用。
  Future<void> _saveIndex() async {
    try {
      await store?.save(_all);
    } on FileSystemException {
      // 下次打开时重新读图。
    }
  }

  // ---- 筛选 ----

  GalleryScope get scope => _scope;
  set scope(GalleryScope v) {
    if (v == _scope) return;
    _scope = v;
    // 新范围里看不到的不再选中，免得按 Delete 删掉它们。
    final favorites = favoriteKeys;
    bool gone(String? key) => switch (_known[key]) {
      final item? => !v.contains(item, favorites),
      null => true,
    };
    _selected.removeWhere(gone);
    if (gone(_focused)) _focused = null;
    if (gone(_anchor)) _anchor = null;
    _filtersChanged();
  }

  void choosePlace(GalleryScope place) {
    if (place.kind == ScopeKind.all) {
      scope = const GalleryScope.all();
      return;
    }
    final next = scope.samePlace(place) ? const GalleryScope.all() : place;
    final dated = next._withDate(scope.month, scope.day);
    final favorites = favoriteKeys;
    scope = scope.month != null && _shown.any((i) => dated.contains(i, favorites)) ? dated : next;
  }

  void chooseMonth(DateTime month) {
    final m = DateTime(month.year, month.month);
    scope = scope._withDate(scope.month == m && scope.day == null ? null : m);
  }

  void chooseDay(DateTime day) {
    final d = DateTime(day.year, day.month, day.day);
    scope = scope._withDate(DateTime(d.year, d.month), scope.day == d ? null : d);
  }

  String get query => _query;
  set query(String v) {
    if (v == _query) return;
    _query = v;
    _filtersChanged();
  }

  ImageModel? get model => _model;
  set model(ImageModel? v) {
    _model = v;
    _filtersChanged();
  }

  GalleryKind? get kind => _kind;
  set kind(GalleryKind? v) {
    _kind = v;
    _filtersChanged();
  }

  bool get newestFirst => settings.galleryNewestFirst;
  set newestFirst(bool v) {
    settings.galleryNewestFirst = v;
    onSettingsChanged?.call();
    _filtersChanged();
  }

  /// 让滑块和图片单独跟着拖动，侧栏不用随之重新统计几千张图。
  int get thumbSize => settings.galleryThumbSize;
  late final _size = ValueNotifier((size: thumbSize, sizing: false));
  ValueListenable<({int size, bool sizing})> get thumbnailSize => _size;

  /// 拖滑块时只改界面，松手时（[save]）才存设置：每动一下都存的话，生成页也要跟着刷新一遍。
  void setThumbSize(int v, {bool save = true}) {
    v = v.clamp(96, 320);
    if (v == settings.galleryThumbSize && !save) return;
    settings.galleryThumbSize = v;
    _size.value = (size: v, sizing: !save);
    if (save) onSettingsChanged?.call();
  }

  /// 筛选后、按时间排好的图。
  List<GalleryItem> get visible => _visible ??= _filter();

  List<GalleryItem> _filter() {
    final terms = _query.toLowerCase().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    final favorites = favoriteKeys;
    final list = [
      for (final i in _shown)
        if (_scope.contains(i, favorites) &&
            (_model == null || i.model == _model) &&
            (_kind == null || i.kind == _kind) &&
            terms.every(i.searchText.contains))
          i,
    ];
    list.sort(
      (a, b) => newestFirst ? b.modified.compareTo(a.modified) : a.modified.compareTo(b.modified),
    );
    return list;
  }

  /// [visible] 按天分组。
  List<GalleryDay> get days => _days ??= _group();

  List<GalleryDay> _group() {
    final out = <GalleryDay>[];
    for (final item in visible) {
      final t = item.time;
      final day = DateTime(t.year, t.month, t.day);
      if (out.isEmpty || out.last.day != day) {
        out.add((day: day, items: [item]));
      } else {
        out.last.items.add(item);
      }
    }
    return out;
  }

  /// 有图的月份（新的在前）和每个月几张。
  List<({DateTime month, int count})> get months {
    final counts = <DateTime, int>{};
    final favorites = favoriteKeys;
    for (final i in _shown) {
      if (!scope.inPlace(i, favorites)) continue;
      final m = DateTime(i.time.year, i.time.month);
      counts[m] = (counts[m] ?? 0) + 1;
    }
    final keys = counts.keys.toList()..sort((a, b) => b.compareTo(a));
    return [for (final k in keys) (month: k, count: counts[k]!)];
  }

  /// 某个月里有图的日子（新的在前）。
  List<({DateTime day, int count})> daysOf(DateTime month) {
    final counts = <DateTime, int>{};
    final favorites = favoriteKeys;
    for (final i in _shown) {
      if (!scope.inPlace(i, favorites)) continue;
      final t = i.time;
      if (t.year != month.year || t.month != month.month) continue;
      final d = DateTime(t.year, t.month, t.day);
      counts[d] = (counts[d] ?? 0) + 1;
    }
    final keys = counts.keys.toList()..sort((a, b) => b.compareTo(a));
    return [for (final k in keys) (day: k, count: counts[k]!)];
  }

  /// 图里出现过的模型（按模型菜单的顺序）。
  List<ImageModel> get models {
    final present = {for (final i in _shown) ?i.model};
    return [
      for (final m in ImageModel.values)
        if (present.contains(m)) m,
    ];
  }

  int countIn(String folder) =>
      _shown.where((i) => GalleryScope.folder(folder).contains(i, const <String>{})).length;

  // ---- 收藏 ----
  //
  // 收藏就是存图文件夹下「收藏」文件夹里的图：收藏一张图时复制一份进去，修改时间和原图一样，
  // 靠「大小 + 修改时间」认出它是哪张图的收藏；取消收藏时把那份删掉。在资源管理器里往这个
  // 文件夹放图、删图，图库里也跟着变。和原图重复的那份不单独显示，原图上标星。

  static const favoritesFolderName = '收藏';

  String get favoritesPath =>
      '${imageStore.root.path}${Platform.pathSeparator}$favoritesFolderName';

  /// 在收藏文件夹里（是收藏的那一份）。
  bool isFavoriteCopy(GalleryItem item) {
    final key = galleryPathKey(item.path);
    final sep = Platform.pathSeparator;
    if (key.startsWith(galleryPathKey(favoritesPath) + sep)) return true;
    return settings.previousImageFolders.any(
      (path) => key.startsWith('${galleryPathKey(path)}$sep$favoritesFolderName$sep'),
    );
  }

  static String _sameImage(GalleryItem i) => '${i.size}|${i.modified}';

  List<GalleryItem>? _shownCache;
  Map<String, List<GalleryItem>> _copies = {};

  /// 显示的图：收藏文件夹里有原图的那份不显示；收藏文件夹里同一张有好几份时只显示一份。
  List<GalleryItem> get _shown {
    if (_shownCache case final shown?) return shown;
    final copies = <String, List<GalleryItem>>{};
    final outside = <String>{};
    for (final i in _all) {
      if (isFavoriteCopy(i)) {
        (copies[_sameImage(i)] ??= []).add(i);
      } else {
        outside.add(_sameImage(i));
      }
    }
    final onlyCopies = <String>{};
    _copies = copies;
    _favoriteKeys = null;
    return _shownCache = [
      for (final i in _all)
        if (!isFavoriteCopy(i) ||
            (!outside.contains(_sameImage(i)) && onlyCopies.add(_sameImage(i))))
          i,
    ];
  }

  Set<String> get favoriteKeys {
    final shown = _shown;
    return _favoriteKeys ??= {
      for (final i in shown)
        if (isFavorite(i)) galleryPathKey(i.path),
    };
  }

  int get favoriteCount => favoriteKeys.length;

  bool isFavorite(GalleryItem item) {
    _shown;
    return isFavoriteCopy(item) || _copies.containsKey(_sameImage(item));
  }

  @override
  bool isFavoriteFile(String path) {
    final item = _known[galleryPathKey(path)];
    return item != null && isFavorite(item);
  }

  /// 生成页工具条上的收藏按钮。图库还没读过时先读一遍（不然认不出已经收藏过）；
  /// 刚生成、图库还没读到的图现在读进来。
  @override
  Future<bool> toggleFavoriteFile(String path) async {
    if (!loaded) await refresh();
    var item = _known[galleryPathKey(path)];
    if (item == null) {
      final file = File(path);
      if (!file.existsSync()) return false;
      item = readGalleryItem(path, file.statSync());
      _put(item);
    }
    return await toggleFavorite([item]) == 0;
  }

  /// 都收藏了就都取消，不然都收藏。返回没做成的张数（文件被占用、盘满了）。
  Future<int> toggleFavorite(List<GalleryItem> items) async {
    if (items.isEmpty) return 0;
    final unfavorite = items.every(isFavorite);
    var failed = 0;
    for (final item in items) {
      try {
        if (unfavorite) {
          await _unfavorite(item);
        } else if (!isFavorite(item)) {
          _put(await _copyToFavorites(item));
        }
      } on FileSystemException {
        failed++;
      }
    }
    // 正在读文件夹时，读完再读一遍，免得刚复制的那份被读之前的结果盖掉。
    if (_running != null) _again = true;
    _dataChanged();
    await _saveIndex();
    return failed;
  }

  Future<GalleryItem> _copyToFavorites(GalleryItem item) async {
    final dir = await Directory(favoritesPath).create(recursive: true);
    final copy = await File(item.path).copy(_freePath(dir.path, item.name));
    // 修改时间和原图一样：排序时在一起，也靠它认出是哪张图的收藏。
    if ((await copy.lastModified()).millisecondsSinceEpoch != item.modified) {
      await copy.setLastModified(DateTime.fromMillisecondsSinceEpoch(item.modified));
    }
    return item.withPath(copy.path);
  }

  /// 删掉收藏文件夹里的那份。原图已经不在了（只剩这一份）时挪回存图文件夹，图不会丢。
  Future<void> _unfavorite(GalleryItem item) async {
    final id = _sameImage(item);
    final copies = [...?_copies[id]];
    if (copies.isEmpty) return;
    final hasOriginal = _all.any((i) => !isFavoriteCopy(i) && _sameImage(i) == id);
    var rest = copies;
    if (!hasOriginal) {
      final keep = copies.contains(item) ? item : copies.first;
      final moved = await File(keep.path)
          .rename(_freePath(File(keep.path).parent.parent.path, keep.name));
      _replace(keep, keep.withPath(moved.path));
      rest = [
        for (final c in copies)
          if (c != keep) c,
      ];
    }
    for (final c in rest) {
      final file = File(c.path);
      if (await file.exists()) await file.delete();
      _drop(c);
    }
  }

  /// [dir] 里叫 [name] 的文件已经有了时，换成「名字 (2).png」这样。
  static String _freePath(String dir, String name) {
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    var path = '$dir${Platform.pathSeparator}$name';
    for (var n = 2; File(path).existsSync(); n++) {
      path = '$dir${Platform.pathSeparator}$stem ($n)$ext';
    }
    return path;
  }

  /// 以前的收藏只在设置里记了路径，读图时复制进收藏文件夹。
  Future<void> _migrateFavorites() async {
    final left = <String>{};
    for (final path in settings.galleryFavorites) {
      final item = _known[galleryPathKey(path)];
      if (item == null || isFavorite(item)) continue;
      try {
        _put(await _copyToFavorites(item));
      } on FileSystemException {
        left.add(path);
      }
    }
    settings.galleryFavorites
      ..clear()
      ..addAll(left);
    onSettingsChanged?.call();
    await _saveIndex();
  }

  void _put(GalleryItem item) {
    _all = [..._all, item];
    _known[galleryPathKey(item.path)] = item;
    _shownCache = null;
  }

  void _drop(GalleryItem item) {
    final key = galleryPathKey(item.path);
    _all = [
      for (final i in _all)
        if (galleryPathKey(i.path) != key) i,
    ];
    _known.remove(key);
    _shownCache = null;
  }

  /// 图挪了地方：选中的、多选的也跟着换。
  void _replace(GalleryItem old, GalleryItem now) {
    final from = galleryPathKey(old.path);
    final to = galleryPathKey(now.path);
    _drop(old);
    _put(now);
    if (_focused == from) _focused = to;
    if (_anchor == from) _anchor = to;
    if (_selected.remove(from)) _selected.add(to);
  }

  // ---- 加图 ----

  /// 把图片复制进存图文件夹（算今天的图，原文件不动），选中第一张。已经在图库里的不再存一份。
  /// 返回新加了几张、几张没加成（不是图库认的格式、读不了、写不进去）。
  Future<({int added, int failed})> addImages(List<XFile> files) async {
    if (!loaded) await refresh();
    var added = 0;
    var failed = 0;
    GalleryItem? first;
    for (final f in files) {
      try {
        final key = galleryPathKey(f.path);
        // 手机相册给的名字偶尔没有扩展名，那就只看能不能读。
        final dot = f.name.lastIndexOf('.');
        if (dot >= 0 && !isGalleryImage(f.name)) {
          failed++;
          continue;
        }
        var item = _known[key];
        if (item == null) {
          final inside = roots.any(
            (r) => key.startsWith(galleryPathKey(r) + Platform.pathSeparator),
          );
          if (inside) {
            item = readGalleryItem(f.path, File(f.path).statSync());
          } else {
            final bytes = await f.readAsBytes();
            await readImageSize(bytes);
            final name = dot > 0 ? f.name.substring(0, dot) : f.name;
            final file = await imageStore.save(bytes, seed: 0, name: name);
            item = readGalleryItem(file.path, file.statSync());
            added++;
          }
          // 存的时候正好在读文件夹的话，可能已经读到了。
          if (!_known.containsKey(galleryPathKey(item.path))) _put(item);
        }
        first ??= item;
      } on Exception {
        failed++;
      }
    }
    if (first == null) return (added: added, failed: failed);
    // 正在读文件夹时，读完再读一遍，免得刚加的被读之前的结果盖掉。
    if (_running != null) _again = true;
    _selected.clear();
    _focused = _anchor = galleryPathKey(first.path);
    _dataChanged();
    await _saveIndex();
    return (added: added, failed: failed);
  }

  // ---- 文件夹 ----

  /// 新图和新收藏写到新位置，旧文件留在原处。如果之前在看某个目录，切回全部。
  Future<void> changeImageFolder(Directory target) async {
    final old = imageStore.root.path;
    final key = galleryPathKey(target.path);
    if (key == galleryPathKey(old)) return;
    await imageStore.changeRoot(target);
    if (_disposed) return;
    settings.imageFolder = key == galleryPathKey(imageStore.defaultRoot.path) ? null : target.path;
    settings.galleryFolders.removeWhere((f) => galleryPathKey(f) == key);
    settings.previousImageFolders.removeWhere((f) => galleryPathKey(f) == key);
    settings.galleryFolders.add(old);
    settings.previousImageFolders.add(old);
    _shownCache = null;
    _favoriteKeys = null;
    if (_scope.kind == ScopeKind.folder) scope = const GalleryScope.all();
    onSettingsChanged?.call();
    unawaited(refresh());
  }

  /// 加一个文件夹。已经在读的（或者是存图文件夹）返回 false。
  bool addFolder(String path) {
    final key = galleryPathKey(path);
    if (roots.any((r) => galleryPathKey(r) == key)) return false;
    settings.galleryFolders.add(path);
    onSettingsChanged?.call();
    unawaited(refresh());
    return true;
  }

  void removeFolder(String path) {
    final key = galleryPathKey(path);
    settings.galleryFolders.removeWhere((f) => galleryPathKey(f) == key);
    settings.previousImageFolders.removeWhere((f) => galleryPathKey(f) == key);
    if (_scope.kind == ScopeKind.folder && galleryPathKey(_scope.folder!) == key) {
      scope = const GalleryScope.all();
    }
    onSettingsChanged?.call();
    unawaited(refresh());
  }

  // ---- 选中 ----

  GalleryItem? get focused => _focused == null ? null : _known[_focused];

  /// 图库里这个文件现在的记录；删掉或挪走了是空的。
  GalleryItem? find(String path) => _known[galleryPathKey(path)];

  /// 多选了几张时是这几张（按显示顺序），不然是右边详情那一张。
  List<GalleryItem> get selection {
    if (_selected.isEmpty) return [?focused];
    return [
      for (final i in visible)
        if (_selected.contains(galleryPathKey(i.path))) i,
    ];
  }

  /// 区分点开预览的图片和用户长按或框选的图片。
  bool get hasExplicitSelection => _selected.isNotEmpty;

  void startSelection(GalleryItem item) {
    final key = galleryPathKey(item.path);
    _selected
      ..clear()
      ..add(key);
    _focused = _anchor = key;
    _notify();
  }

  bool isSelected(GalleryItem item) {
    final key = galleryPathKey(item.path);
    return _selected.isNotEmpty ? _selected.contains(key) : _focused == key;
  }

  /// 点一张图。[toggle]（Ctrl）加减一张，[range]（Shift）从上次点的那张选到这张。
  void tap(GalleryItem item, {bool toggle = false, bool range = false}) {
    final key = galleryPathKey(item.path);
    final list = visible;
    final anchor = _anchor;
    if (range && anchor != null) {
      final a = list.indexWhere((i) => galleryPathKey(i.path) == anchor);
      final b = list.indexOf(item);
      if (a >= 0 && b >= 0) {
        _selected
          ..clear()
          ..addAll(list.sublist(min(a, b), max(a, b) + 1).map((i) => galleryPathKey(i.path)));
        _focused = key;
        _notify();
        return;
      }
    }
    if (toggle) {
      if (_selected.isEmpty && _focused != null) _selected.add(_focused!);
      if (!_selected.remove(key)) _selected.add(key);
    } else {
      _selected.clear();
    }
    _focused = key;
    _anchor = key;
    _notify();
  }

  /// 只看这一张（看大图时翻页用）。
  void focus(GalleryItem item) {
    _selected.clear();
    _focused = _anchor = galleryPathKey(item.path);
    _notify();
  }

  /// 前后翻一张。返回翻到的那张。
  GalleryItem? step(int delta) {
    final list = visible;
    if (list.isEmpty) return null;
    final i = list.indexWhere((e) => galleryPathKey(e.path) == _focused);
    final next = list[i < 0 ? 0 : (i + delta).clamp(0, list.length - 1)];
    focus(next);
    return next;
  }

  void selectAll() {
    _selected
      ..clear()
      ..addAll(visible.map((i) => galleryPathKey(i.path)));
    _notify();
  }

  void clearSelection() {
    if (_selected.isEmpty) return;
    _selected.clear();
    _notify();
  }

  // ---- 删除 ----

  /// 移到回收站，收藏文件夹里的那份也一起。返回移走了的图；没移走的留着。
  Future<List<GalleryItem>> delete(List<GalleryItem> items) async {
    if (items.isEmpty) return const [];
    _shown;
    final targets = <String, GalleryItem>{
      for (final i in items) galleryPathKey(i.path): i,
      for (final i in items)
        for (final c in _copies[_sameImage(i)] ?? const <GalleryItem>[]) galleryPathKey(c.path): c,
    };
    final failed = (await recycle([for (final i in targets.values) i.path]))
        .map(galleryPathKey)
        .toSet();
    final removed = [
      for (final i in items)
        if (!failed.contains(galleryPathKey(i.path))) i,
    ];
    final gone = {
      for (final k in targets.keys)
        if (!failed.contains(k)) k,
    };
    if (gone.isEmpty) return removed;
    // 删掉的是正在看的那张时，换成它后面那张。
    final list = visible;
    var at = list.indexWhere((i) => galleryPathKey(i.path) == _focused);
    final rest = list.where((i) => !gone.contains(galleryPathKey(i.path))).toList();
    if (_focused != null && gone.contains(_focused)) {
      at = list.take(max(at, 0)).where((i) => !gone.contains(galleryPathKey(i.path))).length;
      _focused = rest.isEmpty ? null : galleryPathKey(rest[min(at, rest.length - 1)].path);
    }
    _selected.removeAll(gone);
    _all = _all.where((i) => !gone.contains(galleryPathKey(i.path))).toList();
    _known.removeWhere((k, _) => gone.contains(k));
    _dataChanged();
    await _saveIndex();
    return removed;
  }

  // ----

  void _filtersChanged() {
    _visible = null;
    _days = null;
    _notify();
  }

  void _dataChanged() {
    _shownCache = null;
    _favoriteKeys = null;
    if (_focused != null && !_known.containsKey(_focused)) _focused = null;
    _selected.removeWhere((k) => !_known.containsKey(k));
    _filtersChanged();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _size.dispose();
    super.dispose();
  }
}

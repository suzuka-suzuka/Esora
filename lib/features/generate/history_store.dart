import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../api/generation.dart';
import 'generate_controller.dart';

/// 把历史栏和钉图板存在本地，重开程序后还在。
///
/// 图片本身就是存图文件夹里的那些文件，历史里只记每张的文件路径、生成参数和批次。
/// 没存上文件的图不记；文件被删掉或挪走的图下次打开时不再出现。
/// 钉图板单独存一个文件（拖动、打字时改得勤，不用每次连历史一起重写），钉上的图按文件路径对回历史。
class HistoryStore {
  HistoryStore(this.file);

  /// 历史：`history.json`。
  final File file;

  /// 钉图板：和历史放在一起的 `pins.json`。
  File get boardsFile => File('${file.parent.path}${Platform.pathSeparator}pins.json');

  /// 启动时读到的历史（最新的在前）。
  List<HistoryEntry> initial = const [];

  /// 启动时读到的钉图板（还没对回历史的 JSON）。
  Object? initialBoards;

  /// 写文件一个接一个来，免得两次写同一个临时文件。
  Future<void> _writing = Future.value();

  /// Windows 上是 `%APPDATA%\Esora\Esora\history.json` 和 `pins.json`。
  static Future<HistoryStore> open() async {
    final dir = await getApplicationSupportDirectory();
    final store = HistoryStore(File('${dir.path}${Platform.pathSeparator}history.json'));
    store.initial = await store.load();
    store.initialBoards = await _readJson(store.boardsFile);
    return store;
  }

  /// 读一个 JSON 文件；没有或读不了时为空，坏了就挪成 `.broken`。
  static Future<Object?> _readJson(File file) async {
    try {
      if (!await file.exists()) return null;
      return jsonDecode(await file.readAsString());
    } on FormatException {
      try {
        await file.rename('${file.path}.broken');
      } on FileSystemException {
        // 挪不开就算了，下次存的时候会覆盖。
      }
    } on FileSystemException {
      // 读不了：这次从空的开始。
    }
    return null;
  }

  Future<List<HistoryEntry>> load() async {
    final data = await _readJson(file);
    if (data == null) return [];
    final paths = <String>{};
    _collectPaths(data, paths);
    final existing = <String>{};
    await Future.wait([
      for (final p in paths)
        File(p).exists().then((yes) {
          if (yes) existing.add(p);
        }),
    ]);
    return decodeHistory(data, exists: existing.contains);
  }

  /// 存下现在的历史。马上编码（之后历史再变也不影响这次），写文件排队进行。
  Future<void> save(List<HistoryEntry> history) =>
      _enqueue(file, jsonEncode(encodeHistory(history)));

  /// 存下钉图板（[json] 是已经编好的）。
  Future<void> saveBoards(Map<String, Object?> json) => _enqueue(boardsFile, jsonEncode(json));

  /// 等正在写的写完。
  Future<void> flush() => _writing;

  Future<void> _enqueue(File target, String text) =>
      _writing = _writing.then((_) => _write(target, text));

  /// 先写临时文件再替换，避免写一半断电把文件弄坏。
  static Future<void> _write(File target, String text) async {
    try {
      await target.parent.create(recursive: true);
      final temp = File('${target.path}.tmp');
      await temp.writeAsString(text, flush: true);
      await temp.rename(target.path);
    } on FileSystemException {
      // 存不上只是下次打开时是旧的。
    }
  }

  static void _collectPaths(Object? data, Set<String> out) {
    if (data is! Map) return;
    final entries = data['entries'];
    if (entries is! List) return;
    void visit(Object? e) {
      if (e is! Map) return;
      if (e['file'] case final String path) out.add(path);
      visit(e['original']);
    }

    entries.forEach(visit);
  }
}

/// 把历史编成 JSON。同一批的几张共用一份参数，只记一次。
Map<String, Object?> encodeHistory(List<HistoryEntry> history) {
  final paramsIndex = Map<GenerationParams, int>.identity();
  final params = <Map<String, Object?>>[];
  final batches = Map<Object, int>.identity();

  Map<String, Object?>? entry(HistoryEntry e) {
    final file = e.file;
    if (file == null) return null;
    final original = e.original == null ? null : entry(e.original!);
    return {
      'file': file.path,
      'params': paramsIndex.putIfAbsent(e.params, () {
        params.add(e.params.toJson());
        return params.length - 1;
      }),
      'seed': e.seed,
      'batch': batches.putIfAbsent(e.batch, () => batches.length),
      'index': e.index,
      'batchSize': e.batchSize,
      'action': e.action.name,
      'tool': ?e.toolId,
      'width': e.width,
      'height': e.height,
      'time': e.time.toIso8601String(),
      'original': ?original,
      'variant': ?e.variantId,
      'toolParams': ?e.toolParams,
      if (!e.hasParams) 'hasParams': false,
      if (e.variationOriginal) 'variationOriginal': true,
    };
  }

  return {
    'version': 1,
    'entries': [for (final e in history) ?entry(e)],
    'params': params,
  };
}

/// 从 JSON 读回历史（最新的在前）。[exists] 说某个文件还在不在，不在的图跳过。
/// 读不懂的条目也跳过，不影响别的。
List<HistoryEntry> decodeHistory(Object? data, {required bool Function(String path) exists}) {
  if (data is! Map) return [];
  final entries = data['entries'];
  final paramsJson = data['params'];
  if (entries is! List || paramsJson is! List) return [];

  final params = <int, GenerationParams>{};
  GenerationParams? paramsAt(Object? i) {
    if (i is! int || i < 0 || i >= paramsJson.length) return null;
    final json = paramsJson[i];
    if (json is! Map) return null;
    return params[i] ??= GenerationParams.fromJson(json.cast<String, Object?>());
  }

  final batches = <int, Object>{};
  // 原图一般比结果旧，排在后面：从最旧的读起，原图还在历史里时直接用那一张。
  final byPath = <String, HistoryEntry>{};

  /// 变体那批里的原图（[mirror]）和原来那张共用文件，要单独建一条，不按文件合并。
  HistoryEntry? entry(Object? e, {bool mirror = false}) {
    if (e is! Map) return null;
    final path = e['file'];
    if (path is! String || !exists(path)) return null;
    final known = mirror ? null : byPath[path];
    if (known != null) return known;
    try {
      final p = paramsAt(e['params']);
      final seed = e['seed'];
      if (p == null || seed is! int) return null;
      final batch = e['batch'];
      final action = GenerateAction.values.where((a) => a.name == e['action']).firstOrNull;
      final toolParams = e['toolParams'];
      int? positive(Object? v) => v is int && v > 0 ? v : null;
      return HistoryEntry(
        params: p,
        seed: seed,
        batchSize: positive(e['batchSize']) ?? 1,
        action: action ?? GenerateAction.generate,
        tool: e['tool'] as String?,
        file: File(path),
        width: positive(e['width']),
        height: positive(e['height']),
        original: entry(e['original']),
        variant: e['variant'] as String?,
        toolParams: toolParams is Map ? toolParams.cast<String, Object?>() : null,
        hasParams: e['hasParams'] == false ? false : null,
        index: e['index'] is int ? e['index'] as int : 0,
        variationOriginal: mirror,
        time: DateTime.tryParse(e['time'] as String? ?? ''),
        batch: batch is int ? batches.putIfAbsent(batch, Object.new) : null,
      );
    } on TypeError {
      return null;
    } on FormatException {
      return null;
    }
  }

  final out = <HistoryEntry>[];
  for (final e in entries.reversed) {
    final mirror = e is Map && e['variationOriginal'] == true;
    // 同一个文件出现两次时只留一张（变体那批里的原图除外）。
    if (!mirror && e is Map && byPath.containsKey(e['file'])) continue;
    final restored = entry(e, mirror: mirror);
    if (restored == null) continue;
    if (!mirror) byPath[restored.file!.path] = restored;
    out.add(restored);
  }

  // 一次返回几种的（移除背景的「蒙版 / 生成 / 混合」）重新连起来。
  final groups = Map<Object, List<HistoryEntry>>.identity();
  for (final e in out) {
    if (e.variantId != null) groups.putIfAbsent(e.batch, () => []).add(e);
  }
  for (final g in groups.values) {
    if (g.length < 2) continue;
    g.sort((a, b) => a.index.compareTo(b.index));
    for (final e in g) {
      e.variants = g;
    }
  }
  return out.reversed.toList();
}

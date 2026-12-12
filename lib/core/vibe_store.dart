import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../api/references.dart';

/// 把 Vibe 列表存在本地，重开程序后还在。官网存在浏览器里，V3 和 V4 / V4.5 两组分开存，这里也一样。
///
/// `lists.json` 记每组有哪几张（id、强度、信息提取、开关），每张的原图和编码按官网 .naiv4vibe
/// 的格式存在 `items\<id>.naiv4vibe`。
class VibeStore {
  VibeStore(this.dir);

  final Directory dir;

  /// 启动时读到的列表：分组名（v3 / v4）→ Vibe。
  Map<String, List<VibeReference>> initial = {};

  /// 每张最后写进文件时的样子，没变就不重写（原图可能很大）。
  final _written = Expando<String>();

  /// Windows 上是 `%APPDATA%\Esora\Esora\vibes`。
  static Future<VibeStore> open() async {
    final store = VibeStore(
      Directory('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}vibes'),
    );
    store.initial = await store.load();
    return store;
  }

  File get _lists => File(_join('lists.json'));

  File _item(String id) => File(_join('items${Platform.pathSeparator}$id.naiv4vibe'));

  String _join(String name) => '${dir.path}${Platform.pathSeparator}$name';

  static String _signature(VibeReference v) =>
      '${v.name}|${v.encodings.length}|${v.encodings.keys.join(',')}';

  Future<Map<String, List<VibeReference>>> load() async {
    final Object? data;
    try {
      if (!await _lists.exists()) return {};
      data = jsonDecode(await _lists.readAsString());
    } on Exception {
      return {};
    }
    if (data is! Map) return {};
    final groups = <String, List<VibeReference>>{};
    final items = <String, VibeReference?>{};
    for (final group in const ['v3', 'v4']) {
      final entries = data[group];
      if (entries is! List) continue;
      final list = groups[group] = [];
      for (final e in entries) {
        if (e is! Map || e['id'] is! String) continue;
        final id = e['id'] as String;
        if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(id)) continue;
        final item = items.containsKey(id) ? items[id] : items[id] = await _readItem(id);
        if (item == null) continue;
        final strength = e['strength'];
        final ie = e['information_extracted'];
        final v = VibeReference(
          image: item.image,
          thumbnail: item.thumbnail,
          name: item.name,
          strength: strength is num ? strength.toDouble() : item.strength,
          informationExtracted: ie is num && ie > 0 && ie <= 1 ? ie.toDouble() : 1,
          enabled: e['enabled'] != false,
          encodings: Map.of(item.encodings),
          id: id,
          createdAt: item.createdAt,
        );
        _written[v] = _signature(v);
        list.add(v);
      }
    }
    return groups;
  }

  Future<VibeReference?> _readItem(String id) async {
    try {
      final file = _item(id);
      if (!await file.exists()) return null;
      final list = parseVibeFile(await file.readAsString());
      return list.isEmpty ? null : list.first;
    } on Exception {
      return null;
    }
  }

  /// 存下所有分组。新加或改过（改名、多了编码）的才重写那张的文件；没有哪组再用到的文件删掉。
  Future<void> save(Map<String, List<VibeReference>> groups) async {
    try {
      await Directory(_join('items')).create(recursive: true);
      final keep = <String>{};
      final lists = <String, Object?>{'version': 1};
      for (final group in const ['v3', 'v4']) {
        final list = groups[group] ?? const [];
        lists[group] = [
          for (final v in list)
            {
              'id': v.id,
              'strength': v.strength,
              'information_extracted': v.informationExtracted,
              'enabled': v.enabled,
            },
        ];
        for (final v in list) {
          keep.add(v.id);
          final signature = _signature(v);
          if (_written[v] == signature && await _item(v.id).exists()) continue;
          final json = vibeToJson(v);
          if (json == null) continue;
          await _writeAtomically(_item(v.id), jsonEncode(json));
          _written[v] = signature;
        }
      }
      await _writeAtomically(_lists, const JsonEncoder.withIndent('  ').convert(lists));
      await for (final f in Directory(_join('items')).list()) {
        final name = f.uri.pathSegments.last;
        if (f is File && name.endsWith('.naiv4vibe')) {
          if (!keep.contains(name.substring(0, name.length - '.naiv4vibe'.length))) {
            await f.delete();
          }
        }
      }
    } on FileSystemException {
      // 存不上只是下次打开时少了这些 Vibe。
    }
  }

  static Future<void> _writeAtomically(File file, String text) async {
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(text, flush: true);
    await temp.rename(file.path);
  }
}

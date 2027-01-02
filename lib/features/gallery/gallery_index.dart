import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path_provider/path_provider.dart';

import '../../api/metadata_import.dart' show sourceModelOf;
import '../../api/models.dart';
import '../../core/image_fields.dart';
import '../../core/png_metadata.dart';
import '../../l10n/language.dart';

/// 图是怎么来的（图库里按这个筛）。
enum GalleryKind {
  generate,
  img2img,
  inpaint,
  director,
  none;

  String get label => switch (this) {
    GalleryKind.generate => tr.textToImage,
    GalleryKind.img2img => tr.imageToImage,
    GalleryKind.inpaint => tr.inpaint,
    GalleryKind.director => tr.directorTools,
    GalleryKind.none => tr.noParameters,
  };
}

/// 图库里的一张图：文件信息加上从图里读出来的生成参数。
class GalleryItem {
  GalleryItem({
    required this.path,
    required this.size,
    required this.modified,
    this.width = 0,
    this.height = 0,
    this.kind = GalleryKind.none,
    this.model,
    this.prompt = '',
    this.negative = '',
    this.characters = const [],
    this.seed,
    this.steps,
    this.scale,
    this.sampler,
    this.tool,
  });

  final String path;

  /// 文件大小（字节）和修改时间（毫秒），用来判断索引里记的还准不准。
  final int size;
  final int modified;
  final int width;
  final int height;
  final GalleryKind kind;
  final ImageModel? model;
  final String prompt;
  final String negative;
  final List<String> characters;
  final int? seed;
  final int? steps;
  final double? scale;

  /// 采样器的显示名。
  final String? sampler;

  /// 导演工具的结果只存工具 ID，后台扫描不依赖界面语言。
  final String? tool;

  DateTime get time => DateTime.fromMillisecondsSinceEpoch(modified);

  String get name => path.substring(path.lastIndexOf(Platform.pathSeparator) + 1);

  bool get hasParams => kind != GalleryKind.none && kind != GalleryKind.director;

  /// 宽高比；不知道尺寸（不是 PNG）时当方的。
  double get aspect => width > 0 && height > 0 ? width / height : 1;

  /// 「方式」那一栏和缩略图角上的标记：导演工具写工具名。
  String get kindLabel => imageToolLabel(tool) ?? kind.label;

  late final String searchText = [
    prompt,
    ...characters,
    if (seed != null) '$seed',
    name,
  ].join('\n').toLowerCase();

  /// 同一张图换了地方（复制进收藏文件夹、从里面挪出来）。
  GalleryItem withPath(String path) => GalleryItem(
    path: path,
    size: size,
    modified: modified,
    width: width,
    height: height,
    kind: kind,
    model: model,
    prompt: prompt,
    negative: negative,
    characters: characters,
    seed: seed,
    steps: steps,
    scale: scale,
    sampler: sampler,
    tool: tool,
  );

  Map<String, Object?> toJson() => {
    'path': path,
    'size': size,
    'modified': modified,
    'width': width,
    'height': height,
    'kind': kind.name,
    'model': ?model?.name,
    if (prompt.isNotEmpty) 'prompt': prompt,
    if (negative.isNotEmpty) 'negative': negative,
    if (characters.isNotEmpty) 'characters': characters,
    'seed': ?seed,
    'steps': ?steps,
    'scale': ?scale,
    'sampler': ?sampler,
    'tool': ?tool,
  };

  static GalleryItem? fromJson(Object? json) {
    if (json is! Map) return null;
    final path = json['path'];
    final size = json['size'];
    final modified = json['modified'];
    if (path is! String || size is! int || modified is! int) return null;
    int? n(String k) => json[k] is num ? (json[k] as num).toInt() : null;
    String s(String k) => json[k] is String ? json[k] as String : '';
    return GalleryItem(
      path: path,
      size: size,
      modified: modified,
      width: n('width') ?? 0,
      height: n('height') ?? 0,
      kind: GalleryKind.values.asNameMap()[json['kind']] ?? GalleryKind.none,
      model: ImageModel.values.asNameMap()[json['model']],
      prompt: s('prompt'),
      negative: s('negative'),
      characters: [
        if (json['characters'] case final List list)
          for (final c in list)
            if (c is String) c,
      ],
      seed: n('seed'),
      steps: n('steps'),
      scale: json['scale'] is num ? (json['scale'] as num).toDouble() : null,
      sampler: json['sampler'] is String ? json['sampler'] as String : null,
      tool: json['tool'] is String ? imageToolId(json['tool'] as String) : null,
    );
  }
}

/// 图库认的图片格式。
const galleryExtensions = {'png', 'jpg', 'jpeg', 'webp'};

bool isGalleryImage(String path) {
  final dot = path.lastIndexOf('.');
  return dot >= 0 && galleryExtensions.contains(path.substring(dot + 1).toLowerCase());
}

/// 读一张图的信息：NovelAI 写进去的参数，PNG 还有尺寸。
GalleryItem readGalleryItem(String path, FileStat stat) {
  final size = stat.size;
  final modified = stat.modified.millisecondsSinceEpoch;
  final info = path.toLowerCase().endsWith('.png') ? readPngInfo(path) : null;
  // 我们自己生成的图都有文字块，只读文件头；没有的才读整个文件找别处。
  var text = info?.text ?? const <String, String>{};
  if (!text.containsKey('Comment')) text = _readFields(path);
  final comment = naiComment(text);
  if (comment == null) {
    return GalleryItem(
      path: path,
      size: size,
      modified: modified,
      width: info?.width ?? 0,
      height: info?.height ?? 0,
    );
  }

  T? get<T>(String key) => comment[key] is T ? comment[key] as T : null;
  Map<String, Object?>? caption(String key) {
    final outer = comment[key];
    final inner = outer is Map ? outer['caption'] : null;
    return inner is Map ? inner.cast<String, Object?>() : null;
  }

  final reqType = get<String>('req_type');
  final kind = reqType != null
      ? GalleryKind.director
      : switch (get<String>('request_type')) {
          'Img2ImgRequest' => GalleryKind.img2img,
          'NativeInfillingRequest' => GalleryKind.inpaint,
          _ => GalleryKind.generate,
        };
  final positive = caption('v4_prompt');
  final characters = [
    if (positive?['char_captions'] case final List list)
      for (final c in list)
        if (c is Map && c['char_caption'] is String && (c['char_caption'] as String).isNotEmpty)
          c['char_caption'] as String,
  ];
  final source = sourceModelOf(text['Source'] ?? '');
  return GalleryItem(
    path: path,
    size: size,
    modified: modified,
    width: info?.width ?? 0,
    height: info?.height ?? 0,
    kind: kind,
    model: source.model,
    prompt:
        get<String>('prompt') ??
        (positive?['base_caption'] as String?) ??
        text['Description'] ??
        '',
    negative:
        get<String>('uc') ?? (caption('v4_negative_prompt')?['base_caption'] as String?) ?? '',
    characters: characters,
    seed: get<num>('seed')?.toInt(),
    steps: get<num>('steps')?.toInt(),
    scale: get<num>('scale')?.toDouble(),
    sampler: get<String>('sampler') == null
        ? null
        : Sampler.byId(get<String>('sampler'))?.label ?? get<String>('sampler'),
    tool: reqType,
  );
}

Map<String, String> _readFields(String path) {
  RandomAccessFile? file;
  try {
    file = File(path).openSync();
    // JPEG 的 EXIF 在最前面，也没有透明度，照片再大也只读开头。
    final jpeg = RegExp(r'\.jpe?g$', caseSensitive: false).hasMatch(path);
    return readImageFields(file.readSync(jpeg ? 1 << 17 : file.lengthSync()));
  } on FileSystemException {
    return const {};
  } finally {
    file?.closeSync();
  }
}

/// 放到后台读一张图，外面来的图可能要整张解码才找得到参数。
Future<GalleryItem> loadGalleryItem(String path) =>
    Isolate.run(() => readGalleryItem(path, File(path).statSync()));

/// 扫一遍这些文件夹（包括子文件夹）里的图。[known] 里记过、大小和修改时间都没变的直接用，
/// 只读新的和改过的。同一个文件只算一次。在后台 isolate 里跑。
Future<List<GalleryItem>> scanGallery(List<String> roots, Map<String, GalleryItem> known) =>
    Isolate.run(() => scanGallerySync(roots, known));

List<GalleryItem> scanGallerySync(List<String> roots, Map<String, GalleryItem> known) {
  final found = <String, GalleryItem>{};
  for (final root in roots) {
    final dir = Directory(root);
    if (!dir.existsSync()) continue;
    try {
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is! File || !isGalleryImage(entity.path)) continue;
        final key = galleryPathKey(entity.path);
        if (found.containsKey(key)) continue;
        final FileStat stat;
        try {
          stat = entity.statSync();
        } on FileSystemException {
          continue;
        }
        final old = known[key];
        found[key] =
            old != null &&
                old.size == stat.size &&
                old.modified == stat.modified.millisecondsSinceEpoch
            ? old
            : readGalleryItem(entity.path, stat);
      }
    } on FileSystemException {
      // 文件夹读到一半没权限之类：已经读到的照用。
    }
  }
  return found.values.toList();
}

/// 比较路径用的键：Windows 上不分大小写。
String galleryPathKey(String path) => Platform.isWindows ? path.toLowerCase() : path;

/// 图库的索引存在 `%APPDATA%\Esora\Esora\gallery_index.json`，下次打开不用把每张图重读一遍。
/// 只是缓存：删掉也没关系，会重新读。
class GalleryStore {
  GalleryStore(this.file);

  final File file;

  static Future<GalleryStore> open() async {
    final dir = await getApplicationSupportDirectory();
    return GalleryStore(File('${dir.path}${Platform.pathSeparator}gallery_index.json'));
  }

  Future<Map<String, GalleryItem>> load() async {
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is! Map) return {};
      final items = data['items'];
      if (items is! List) return {};
      // 第 1 版只认 PNG 文字块，当时没读到参数的图要重读一遍。
      final old = data['version'] == 1;
      return {
        for (final item in items.map(GalleryItem.fromJson).nonNulls)
          if (!old || item.kind != GalleryKind.none) galleryPathKey(item.path): item,
      };
    } on FileSystemException {
      return {};
    } on FormatException {
      return {};
    }
  }

  Future<void> save(List<GalleryItem> items) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(
      jsonEncode({
        'version': 2,
        'items': [for (final i in items) i.toJson()],
      }),
      flush: true,
    );
    await temp.rename(file.path);
  }
}

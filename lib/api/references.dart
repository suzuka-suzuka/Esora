import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../core/png_metadata.dart';
import 'generation.dart';

/// 一张 Vibe 参考。可以有原图（能按任意「信息提取」重新编码），
/// 也可以只有从 .naiv4vibe 文件或图片元数据里导入的编码。
///
/// 和官网一样每张有个 id：有原图时是原图 base64 的 SHA-256，只有编码时是编码的 SHA-256。
class VibeReference {
  VibeReference({
    this.image,
    this.thumbnail,
    this._name,
    this.strength = 0.6,
    this.informationExtracted = 1.0,
    this.enabled = true,
    Map<String, String>? encodings,
    this._id,
    DateTime? createdAt,
    this.sourceModel,
  }) : encodings = encodings ?? {},
       createdAt = createdAt ?? DateTime.now();

  /// 原图；只导入了编码的为空。
  final Uint8List? image;

  /// 显示用的小图；为空时用原图。
  final Uint8List? thumbnail;

  String? _name;

  /// 名字。官网默认取 id 的头尾各 6 位。
  String get name => _name ?? '${id.substring(0, 6)}-${id.substring(id.length - 6)}';
  set name(String value) => _name = value;

  /// 参考强度：越接近 1 越像参考图。
  double strength;

  /// 信息提取：越低越只保留构图，越高细节和画风也带过来。
  double informationExtracted;

  /// 官网每张 Vibe 都能单独关掉，关掉的不发送也不算钱。
  bool enabled;

  /// 已有的编码：「模型@信息提取」→ base64。
  final Map<String, String> encodings;

  final DateTime createdAt;

  /// 从 Vibe 文件导入时文件里记的模型（官网据此切换模型），其他情况为空。
  final String? sourceModel;

  String? _id;

  String get id => _id ??= image != null
      ? sha256.convert(utf8.encode(base64Encode(image!))).toString()
      : sha256.convert(utf8.encode(encodings.values.first)).toString();

  static String keyFor(String model, double informationExtracted) =>
      '$model@${informationExtracted.toStringAsFixed(3)}';

  String? encodingFor(String model) => encodings[keyFor(model, informationExtracted)];

  /// 只导入了编码时，这些「信息提取」值是现成的（换成别的值要原图才能重新编码）。
  List<double> availableExtractions(String model) => [
    for (final key in encodings.keys)
      if (key.startsWith('$model@')) double.parse(key.substring(model.length + 1)),
  ];

  /// 只有编码时能不能用在这个模型上（官网的 vibeWorksForModel）。有原图的都能用。
  bool worksFor(String model) =>
      image != null || encodings.keys.any((k) => k.startsWith('$model@'));

  Uint8List? get preview => thumbnail ?? image;
}

/// 一张精准参考。
class PreciseReference {
  PreciseReference({
    required this.image,
    this.type = ReferenceType.characterAndStyle,
    this.strength = 1.0,
    this.fidelity = 1.0,
    bool? sameOutfit,
    this.enabled = true,
    this.filename = '',
  }) : sameOutfit = sameOutfit ?? type.defaultSameOutfit;

  final Uint8List image;

  /// 官网每张都能单独关掉，关掉的不发送也不算钱。
  bool enabled;

  /// 原来的文件名，打包导出时用。
  String filename;
  ReferenceType type;

  /// 强度：V4.5 是 0 到 1，V5 是 0 到 5。
  double strength;

  /// 保真度（只有 V4.5）：1 时参考更难被提示词改掉。
  double fidelity;

  /// 保留原服装（只有 V5 的「角色」「角色和风格」）。
  bool sameOutfit;
}

/// 官网 Vibe 文件里编码按模型分组用的键。
const _modelKeys = {
  'v4-5full': 'nai-diffusion-4-5-full',
  'v4-5curated': 'nai-diffusion-4-5-curated',
  'v4full': 'nai-diffusion-4-full',
  'v4curated': 'nai-diffusion-4-curated-preview',
};

String? _modelFromKey(Object? key) {
  if (key is! String) return null;
  return _modelKeys[key] ?? (_modelKeys.containsValue(key) ? key : null);
}

String? _keyForModel(String model) {
  for (final e in _modelKeys.entries) {
    if (e.value == model) return e.key;
  }
  return null;
}

double _unit(Object? v, double fallback) => v is num && v >= 0 && v <= 1 ? v.toDouble() : fallback;

/// 官网参考强度可以手动输到范围外（包括负数），导入时照收。
double _strength(Object? v, double fallback) =>
    v is num && v.isFinite && v.abs() <= 100 ? v.toDouble() : fallback;

Uint8List? _imageData(Object? v) {
  if (v is! String || v.isEmpty) return null;
  final data = v
      .replaceFirst(RegExp(r'^data:image/[a-z]+;base64,'), '')
      .replaceAll(RegExp(r'\s'), '');
  try {
    return base64Decode(data);
  } on FormatException {
    return null;
  }
}

/// 读官网导出的 .naiv4vibe / .naiv4vibeBundle 文件。看不懂时抛 [FormatException]。
/// 文件里记了模型时，每张的 [VibeReference.sourceModel] 是那个模型。
List<VibeReference> parseVibeFile(String text) {
  final Object? data;
  try {
    data = jsonDecode(text.replaceFirst('\uFEFF', ''));
  } on FormatException {
    throw const FormatException('Vibe 文件不是有效的 JSON');
  }
  if (data is! Map) throw const FormatException('不是 NovelAI 的 Vibe 文件');
  final items = data['identifier'] == 'novelai-vibe-transfer-bundle' ? data['vibes'] : [data];
  if (items is! List || items.isEmpty) throw const FormatException('Vibe 文件里没有参考图');
  return [for (final item in items) _readVibe(item)];
}

/// 官网导出带 Vibe 的 PNG（「嵌入图片」）时把 Vibe 文件放在 naidata 文字块里（base64）。
/// 有的话返回 Vibe 文件内容。
String? vibeFileFromPng(Uint8List bytes) {
  final data = readPngText(bytes)['naidata'];
  if (data == null) return null;
  try {
    final text = utf8.decode(base64Decode(data.replaceAll(RegExp(r'\s'), '')));
    final json = jsonDecode(text);
    if (json is Map &&
        const [
          'novelai-vibe-transfer',
          'novelai-vibe-transfer-bundle',
        ].contains(json['identifier'])) {
      return text;
    }
  } on FormatException {
    return null;
  }
  return null;
}

VibeReference _readVibe(Object? item) {
  if (item is! Map ||
      !const ['novelai-vibe-transfer', 'naiv4vibe'].contains(item['identifier']) ||
      !const ['image', 'encoding'].contains(item['type'])) {
    throw const FormatException('不是 NovelAI 的 Vibe 文件');
  }
  final info = item['importInfo'] is Map ? item['importInfo'] as Map : const {};
  final encodings = <String, String>{};
  final groups = item['encodings'];
  if (groups is Map) {
    for (final group in groups.entries) {
      final model = _modelFromKey(group.key);
      if (model == null || group.value is! Map) continue;
      for (final variant in (group.value as Map).values) {
        if (variant is! Map || variant['encoding'] is! String) continue;
        final params = variant['params'] is Map ? variant['params'] as Map : const {};
        final ie = _unit(params['information_extracted'], _unit(info['information_extracted'], 1));
        encodings[VibeReference.keyFor(model, ie)] = (variant['encoding'] as String).replaceAll(
          RegExp(r'\s'),
          '',
        );
      }
    }
  }
  final image = item['type'] == 'image' ? _imageData(item['image']) : null;
  if (encodings.isEmpty && image == null) {
    throw const FormatException('这个 Vibe 既没有原图也没有能用的编码');
  }
  final id = item['id'];
  final created = item['createdAt'] is String
      ? DateTime.tryParse(item['createdAt'] as String)
      : null;
  final model = info['model'];
  return VibeReference(
    image: image,
    thumbnail: _imageData(item['thumbnail']),
    name: item['name'] is String && (item['name'] as String).isNotEmpty
        ? item['name'] as String
        : null,
    strength: _strength(info['strength'], 0.6),
    informationExtracted: _unit(info['information_extracted'], 1),
    encodings: encodings,
    id: id is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(id) ? id : null,
    createdAt: created,
    sourceModel: model is String && model.isNotEmpty ? model : null,
  );
}

/// 官网给编码分组用的参数指纹：参数按名字排序拼成「名字:值」再取 SHA-256。
String vibeParamsKey(double informationExtracted) {
  final ie = informationExtracted == informationExtracted.roundToDouble()
      ? informationExtracted.toInt().toString()
      : informationExtracted.toString();
  return sha256.convert(utf8.encode('information_extracted:$ie')).toString();
}

/// 按官网格式写出一张 Vibe（.naiv4vibe 的内容，也是本地保存的格式）。
///
/// [importInfo] 是官网导出时带的「用在哪个模型、强度多少」；
/// [asEncodingFor] 不为空时照官网「导出为编码」只留这个模型当前信息提取值的编码、不带原图，
/// 没有这份编码时返回 null。
Map<String, Object?>? vibeToJson(
  VibeReference v, {
  Map<String, Object?>? importInfo,
  String? asEncodingFor,
}) {
  if (asEncodingFor != null && v.image != null) {
    final encoding = v.encodingFor(asEncodingFor);
    final key = _keyForModel(asEncodingFor);
    if (encoding == null || key == null) return null;
    return {
      'identifier': 'novelai-vibe-transfer',
      'version': 1,
      'type': 'encoding',
      'id': sha256.convert(utf8.encode(encoding)).toString(),
      'encodings': {
        key: {
          'unknown': {
            'encoding': encoding,
            'params': {'information_extracted': v.informationExtracted},
          },
        },
      },
      'name': v.name,
      'createdAt': v.createdAt.toUtc().toIso8601String(),
      'importInfo': ?importInfo,
    };
  }
  final groups = <String, Map<String, Object?>>{};
  for (final e in v.encodings.entries) {
    final at = e.key.lastIndexOf('@');
    final key = _keyForModel(e.key.substring(0, at));
    if (key == null) continue;
    final ie = double.parse(e.key.substring(at + 1));
    final group = groups.putIfAbsent(key, () => {});
    // 只有编码的 Vibe 官网只认 unknown 这一份，放当前信息提取值的那份。
    final variant =
        v.image == null &&
            !group.containsKey('unknown') &&
            (ie - v.informationExtracted).abs() < 0.0005
        ? 'unknown'
        : vibeParamsKey(ie);
    group[variant] = {
      'encoding': e.value,
      'params': {'information_extracted': ie},
    };
  }
  if (v.image == null) {
    for (final group in groups.values) {
      if (!group.containsKey('unknown') && group.isNotEmpty) {
        group['unknown'] = group.remove(group.keys.first);
      }
    }
  }
  final thumb = v.thumbnail;
  return {
    'identifier': 'novelai-vibe-transfer',
    'version': 1,
    'type': v.image == null ? 'encoding' : 'image',
    if (v.image != null) 'image': base64Encode(v.image!),
    'id': v.id,
    'encodings': groups,
    'name': v.name,
    if (thumb != null) 'thumbnail': 'data:image/png;base64,${base64Encode(thumb)}',
    'createdAt': v.createdAt.toUtc().toIso8601String(),
    'importInfo': ?importInfo,
  };
}

/// 官网导出时每张带的 importInfo。
Map<String, Object?> vibeImportInfo(VibeReference v, String model) => {
  'model': model,
  'information_extracted': v.informationExtracted,
  'strength': v.strength,
};

/// 官网的 .naiv4vibebundle：几张 Vibe 打成一个文件。
Map<String, Object?> vibeBundleJson(List<Map<String, Object?>> vibes) => {
  'identifier': 'novelai-vibe-transfer-bundle',
  'version': 1,
  'vibes': vibes,
};

/// 生成参数元数据里带的 Vibe（只有编码，没有原图）。
List<VibeReference> vibesFromComment(Map<String, Object?> comment, String model) {
  final values = comment['reference_image_multiple'];
  if (values is! List || values.isEmpty) return const [];
  final strengths = comment['reference_strength_multiple'];
  final extracted = comment['reference_information_extracted_multiple'];
  return [
    for (final (i, v) in values.indexed)
      if (v is String && v.isNotEmpty)
        () {
          final ie = _unit(extracted is List && i < extracted.length ? extracted[i] : null, 1);
          return VibeReference(
            strength: _strength(
              strengths is List && i < strengths.length ? strengths[i] : null,
              0.6,
            ),
            informationExtracted: ie,
            encodings: {VibeReference.keyFor(model, ie): v},
          );
        }(),
  ];
}

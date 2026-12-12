import 'dart:math';

/// 官网片段和分类的默认颜色（灰）。
const defaultChunkColor = '#6B7280';

String newChunkId() {
  final r = Random.secure();
  return List.generate(16, (_) => r.nextInt(16).toRadixString(16)).join();
}

/// 一个提示词片段（官网的 Prompt Chunk）：提示词里写 `!macro:名字!` 引用，生成时展开成 [expansion]。
class PromptChunk {
  PromptChunk({
    String? id,
    required this.label,
    required this.expansion,
    this.color = defaultChunkColor,
    this.categoryId,
  }) : id = id ?? newChunkId();

  final String id;
  String label;
  String expansion;

  /// `#RRGGBB`。
  String color;

  /// 所在分类；为空是「未分类」。
  String? categoryId;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'expansion': expansion,
    'color': color,
    'categoryId': ?categoryId,
  };

  static PromptChunk? fromJson(Object? json) {
    if (json is! Map || json['label'] is! String || json['expansion'] is! String) return null;
    return PromptChunk(
      id: json['id'] is String ? json['id'] as String : null,
      label: json['label'] as String,
      expansion: json['expansion'] as String,
      color: isChunkColor(json['color']) ? json['color'] as String : defaultChunkColor,
      categoryId: json['categoryId'] is String ? json['categoryId'] as String : null,
    );
  }
}

/// 片段的分类（官网的 Category）：有名字和颜色，可以折叠。
class ChunkCategory {
  ChunkCategory({
    String? id,
    required this.label,
    this.color = defaultChunkColor,
    this.collapsed = false,
  }) : id = id ?? newChunkId();

  final String id;
  String label;
  String color;
  bool collapsed;

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'color': color,
    'collapsed': collapsed,
  };

  static ChunkCategory? fromJson(Object? json) {
    if (json is! Map || json['label'] is! String || json['id'] is! String) return null;
    return ChunkCategory(
      id: json['id'] as String,
      label: json['label'] as String,
      color: isChunkColor(json['color']) ? json['color'] as String : defaultChunkColor,
      collapsed: json['collapsed'] == true,
    );
  }
}

bool isChunkColor(Object? v) => v is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(v);

final _reference = RegExp(r'!macro:([^!]+)!');

/// 把 `!macro:名字!` 里名字是 [from] 的引用改成 [to]（片段改名时用）。
String renameChunkReferences(String text, String from, String to) =>
    text.replaceAllMapped(_reference, (m) => m[1]!.trim() == from ? '!macro:$to!' : m[0]!);

/// 把引用 [label] 的地方直接换成内容（官网删除片段时这样做，提示词不会断）。
String inlineChunkReferences(String text, String label, String expansion) =>
    text.replaceAllMapped(_reference, (m) => m[1]!.trim() == label ? expansion : m[0]!);

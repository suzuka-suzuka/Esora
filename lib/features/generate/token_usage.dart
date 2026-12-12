import '../../api/generation.dart';
import '../../core/tokenizers.dart';

// 照官网数每个提示词框用了多少词元：先展开片段，随机段取最长的选项，按 `|` 分段，
// 每段按官网的规则加上质量词或负面预设再数。V4 以后主提示词和各角色提示词共用一个上限
// （负面提示词也是），V3 每段各算各的。

/// 随机段 `||a|b||` 数词元时取最长的选项（官网也是）。
String longestRandomOptions(String text) {
  final parts = text.split('||');
  final out = StringBuffer();
  for (var i = 0; i < parts.length; i++) {
    out.write(
      i.isEven ? parts[i] : parts[i].split('|').reduce((a, b) => a.length > b.length ? a : b),
    );
  }
  return out.toString();
}

/// 没读好词表时的粗估：英文单词按长度拆，标点各算一个。
int estimateTokens(String text) {
  var tokens = 0;
  for (final m in RegExp(r"[A-Za-z]+|\d+|[^\sA-Za-z\d]").allMatches(text)) {
    final s = m[0]!;
    tokens += RegExp(r'^[A-Za-z]+$').hasMatch(s) ? (s.length + 5) ~/ 6 : 1;
  }
  return tokens;
}

/// 一个提示词框的词元条要显示的东西。
class TokenMeter {
  const TokenMeter({
    required this.counts,
    required this.others,
    required this.limit,
    required this.linked,
    required this.estimated,
  });

  /// 这个框各段的词元数。V4 以后只有一个数（各段加起来）；V3 用了 `|` 混合时有几段。
  final List<int> counts;

  /// 共用上限的其他框一共用了多少（V3 是 0）。
  final int others;
  final int limit;
  final bool linked;

  /// 词表还没读好，是粗估的。
  final bool estimated;

  int get own => counts.fold(0, (a, b) => a + b);
  int get total => own + others;

  /// 这个框自己有没有哪段超了（官网按这个弹「太长会被截掉」）。
  bool get overflows => counts.any((c) => c > limit);
}

/// 生图页所有提示词框的词元数。
class TokenUsage {
  TokenUsage({
    required this.limit,
    required this.linked,
    required this.estimated,
    required this.prompt,
    required this.negative,
    required this.characterPrompts,
    required this.characterNegatives,
  });

  final int limit;
  final bool linked;
  final bool estimated;
  final List<int> prompt;
  final List<int> negative;
  final List<int> characterPrompts;
  final List<int> characterNegatives;

  static int _sum(Iterable<int> list) => list.fold(0, (a, b) => a + b);

  TokenMeter _meter(List<int> own, int othersTotal) => TokenMeter(
    counts: own,
    others: linked ? othersTotal : 0,
    limit: limit,
    linked: linked,
    estimated: estimated,
  );

  TokenMeter get promptMeter => _meter(prompt, _sum(characterPrompts));
  TokenMeter get negativeMeter => _meter(negative, _sum(characterNegatives));

  TokenMeter characterMeter(int index, {required bool negative}) {
    final list = negative ? characterNegatives : characterPrompts;
    final main = negative ? this.negative : prompt;
    if (index < 0 || index >= list.length) return _meter([0], 0);
    final others = _sum(main) + _sum(list) - list[index];
    return _meter([list[index]], others);
  }
}

/// 照官网算 [p] 里每个框的词元数。[tokenizer] 为空时用粗估。
TokenUsage computeTokenUsage(
  GenerationParams p,
  Map<String, String> chunks, {
  PromptTokenizer? tokenizer,
}) {
  final model = p.model;
  final linked = model.hasCharacters;
  int count(String s) => tokenizer?.count(s) ?? estimateTokens(s);

  List<int> counts(String text, String Function(String part, int index) transform) {
    final parts = splitPromptParts(longestRandomOptions(expandMacros(text, chunks)));
    final c = [for (final (i, part) in parts.indexed) count(transform(part, i))];
    return linked ? [c.fold(0, (a, b) => a + b)] : c;
  }

  final suffix = qualitySuffix(p);
  final preset = p.effectiveUcPreset;
  return TokenUsage(
    limit: model.tokenLimit,
    linked: linked,
    estimated: tokenizer == null,
    prompt: counts(p.prompt, (s, i) => linked && i != 0 ? s : withSuffix(s, suffix)),
    negative: counts(
      p.negativePrompt,
      (s, i) => linked && i != 0 ? s : applyUcPreset(model, preset, p.prompt, s),
    ),
    characterPrompts: [
      for (final c in p.characters) c.enabled ? counts(c.prompt, (s, _) => s).first : 0,
    ],
    characterNegatives: [
      for (final c in p.characters) c.enabled ? counts(c.uc, (s, _) => s).first : 0,
    ],
  );
}

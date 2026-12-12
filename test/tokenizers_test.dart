import 'dart:io';

import 'package:esora/api/generation.dart';
import 'package:esora/core/tokenizers.dart';
import 'package:esora/features/generate/token_usage.dart';
import 'package:flutter_test/flutter_test.dart';

PromptTokenizer _load(TokenizerKind kind) =>
    PromptTokenizer.fromCompressed(kind, File(kind.asset).readAsBytesSync());

void main() {
  // 下面的数都是在官网页面的提示词框里输入同样的文字、读词元条得到的（2026-12-08）。
  const sample = 'a girl holding a sign that says "Hello, world!" <|endoftext|> 日本語のテキスト';

  test('V5（Qwen 3.5）：和官网的词元数一致', () {
    final t = _load(TokenizerKind.qwen);
    expect(
      t.count(
        '1girl, solo, long hair, looking at viewer, smile, very aesthetic, masterpiece, no text',
      ),
      21,
    );
    expect(
      t.count(
        '{masterpiece}, [[best quality]], 1.5::red eyes::, 1girl, very aesthetic, masterpiece, no text',
      ),
      28,
    );
    final usage = computeTokenUsage(
      GenerationParams(model: ImageModel.v5Curated, prompt: sample),
      const {},
      tokenizer: t,
    );
    // 官网按「|」分段（<|endoftext|> 里有两个），各段加起来。
    expect(usage.promptMeter.counts, [29]);
    expect(usage.limit, 703);
  });

  test('V4.5（T5）：和官网一致', () {
    final usage = computeTokenUsage(
      GenerationParams(model: ImageModel.v45Curated, prompt: sample),
      const {},
      tokenizer: _load(TokenizerKind.t5),
    );
    expect(usage.promptMeter.counts, [47]);
    expect(usage.limit, 512);
  });

  test('V3（CLIP）：每段各算一条，和官网一致', () {
    final usage = computeTokenUsage(
      GenerationParams(model: ImageModel.animeV3, prompt: sample),
      const {},
      tokenizer: _load(TokenizerKind.clip),
    );
    expect(usage.promptMeter.counts, [25, 14, 23]);
    expect(usage.promptMeter.linked, isFalse);
    expect(usage.limit, 225);
  });

  test('V4 以后主提示词和角色提示词共用上限；随机段按最长的选项算；片段先展开', () {
    final p = GenerationParams(
      model: ImageModel.v5Full,
      prompt: '!macro:hair!, ||cat|small dog||',
      characters: [
        CharacterPrompt(gender: CharacterGender.female, prompt: 'girl'),
        CharacterPrompt(gender: CharacterGender.male, prompt: 'boy', enabled: false),
      ],
    );
    final t = _load(TokenizerKind.qwen);
    final usage = computeTokenUsage(p, const {'hair': 'long hair'}, tokenizer: t);
    final main = t.count('long hair, small dog, very aesthetic, masterpiece, no text');
    expect(usage.promptMeter.counts, [main]);
    expect(usage.characterMeter(0, negative: false).counts, [t.count('girl')]);
    expect(usage.characterMeter(0, negative: false).others, main);
    // 关掉的角色不算。
    expect(usage.characterMeter(1, negative: false).counts, [0]);
    expect(usage.promptMeter.total, main + t.count('girl'));
    expect(usage.limit, 1471);
  });

  test('没读好词表时用粗估', () {
    final usage = computeTokenUsage(GenerationParams(prompt: 'hello'), const {});
    expect(usage.estimated, isTrue);
    expect(usage.promptMeter.own, greaterThan(0));
  });

  test('官网的分段：|| 随机段里的 | 不拆，超过 5 段的合成一段', () {
    expect(splitPromptParts('a|b'), ['a', 'b']);
    expect(splitPromptParts('a ||x|y|| b|c'), ['a ||x|y|| b', 'c']);
    expect(splitPromptParts('1|2|3|4|5|6|7'), ['1', '2', '3', '4', '5', '6|7']);
    expect(longestRandomOptions('a ||x|yy|| b'), 'a yy b');
  });
}

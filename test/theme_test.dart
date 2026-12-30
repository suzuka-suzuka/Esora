import 'dart:convert';
import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:esora/app/theme.dart';
import 'package:flutter_test/flutter_test.dart';

String hex(Color color) {
  final argb = color.toARGB32().toRadixString(16).padLeft(8, '0');
  return '#${argb.substring(2)}${argb.startsWith('ff') ? '' : argb.substring(0, 2)}';
}

// 客户端用到的颜色，与网页 themeStyle 的输出顺序一致，按 #rrggbb 或 #rrggbbaa 比对。
Map<String, String> style(ThemeStyle s) => {
  'color-scheme': s.light ? 'light' : 'dark',
  '--inset': hex(s.inset),
  '--bg': hex(s.background),
  '--panel': hex(s.panel),
  '--raised': hex(s.raised),
  '--line': hex(s.raised),
  '--hover': hex(s.hover),
  '--border': hex(s.border),
  '--select': hex(s.select),
  '--gold': hex(s.accent),
  '--on-gold': hex(s.onGold),
  '--price': hex(s.price),
  '--text': hex(s.text),
  '--muted': hex(s.muted),
  '--faint': hex(s.faint),
  '--danger': hex(s.danger),
  '--on-danger': hex(s.onDanger),
  '--danger-text': hex(s.dangerText),
  '--weight-low': hex(s.weightLow),
  '--weight-high': hex(s.weightHigh),
  '--weight-negative': hex(s.weightNegative),
  '--choice': hex(s.choice),
  '--macro': hex(s.macro),
  '--added': hex(s.added),
};
String digest(ThemeStyle s) =>
    sha256.convert(utf8.encode(style(s).values.join(','))).toString().substring(0, 16);

void main() {
  test('官网主题的顺序、名称和全部派生色', () {
    final expected = {
      'dark': ('NovelAI Dark', '059723be2111d5ac'),
      'light': ('NovelAI Light', '36eb9b0c380de5f8'),
      'slate': ('Slate', 'f4832b4048c7aca2'),
      'midnight': ('Midnight Doll', 'f198b2f61f2e834e'),
      'terminal': ('Subtle Terminal', '793490a943cfb963'),
      'bubblegum': ('Bubblegum', '8bab5cec5856644d'),
      'matrix': ('Matrix', '8506c31c9e1de4e3'),
      'noir': ('Purple Noir', '6a7250eac0fbfc86'),
      'sagiri': ('Sagiri', 'eb487e4552866aa7'),
      'monkey': ('Monkey', '8e3ab0e66b6080e8'),
      'ink': ('Ink', '7603b9a0a981bd1b'),
      'wine': ('Wine', '3d94e0b180a7d91d'),
      'vibrowave': ('Vibrowave', '4ee4ce100b4517f6'),
      'sand': ('Sand', '6552fafbb343b1ed'),
      'gruvbox': ('Gruvbox Dark', '0414eeabef3d4cd6'),
      'militant': ('Counter Militant', '2a8629995720b2e6'),
      'amber': ('Amber', '42ac90315c3bab22'),
      'frog': ('Frog', 'dadc3bc20df9f4b8'),
      'legacy': ('NovelAI Dark (Legacy)', '61013bba5619b658'),
    };
    expect(themes.keys, orderedEquals(expected.keys));
    for (final id in themes.keys) {
      expect((themes[id]!.name, digest(ThemeStyle(id))), expected[id], reason: id);
    }
    expect(themes.keys.where((id) => ThemeStyle(id).light), [
      'light',
      'bubblegum',
      'sagiri',
      'ink',
      'sand',
      'frog',
    ]);
  });
  test('自定义配色调整后可以重复读取，派生色与网页一致', () {
    const cases = [
      ('#ffffff #ffffff #f5f3c2', '#ffffff #6a6a6a #929174', '633b4cede2d8b06c'),
      ('#000000 #000000 #000000', '#000000 #878787 #5c5c5c', '9ecb899c0d3f00b3'),
      ('#808080 #808080 #808080', '#808080 #040404 #343434', '0918a75b7b9ba34a'),
      ('#777777 #ffffff #ff0000', '#7f7f7f #020202 #6f0000', 'f05da3a8ef215831'),
      ('#13152c #ffffff #f5f3c2', '#13152c #ffffff #f5f3c2', '094131050afc32df'),
      ('#e2e0e8 #464058 #855611', '#e2e0e8 #464058 #855611', '5f711855bac9194d'),
      ('#0093ee #ffffff #fffb32', '#0093ee #1b1b1b #fffb32', '98a4bf1c4a2c531b'),
      ('#ff0000 #00ff00 #0000ff', '#ff0000 #000100 #0000b4', '0d48dd547eae7808'),
      ('#1b3a2f #667788 #334455', '#1b3a2f #b7bfc7 #78848f', 'e6afdd5e4ca0e28a'),
      ('#f1dbe5 #cd5582 #6b916c', '#f1dbe5 #8f3b5b #628463', '4233848b824b4cd1'),
      ('#5a6b7c #c0c0c0 #101010', '#546474 #ffffff #101010', '5b14cb8f47bbb6d3'),
      ('#fff4cb #bbaa99 #ffee00', '#fff4cb #6c6258 #958b00', 'af87309c3648b49f'),
    ];
    for (final (input, readable, expected) in cases) {
      final [bg, text, accent] = input.split(' ');
      final colors = ThemeColors.fromJson({'background': bg, 'text': text, 'accent': accent})!;
      expect(colors.toJson().values.join(' '), readable);
      expect(colors.readable().toJson(), colors.toJson());
      expect(digest(ThemeStyle('custom', colors)), expected, reason: input);
    }
  });
}

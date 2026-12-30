import 'dart:math' as math;
import 'dart:ui';

class ThemeColors {
  const ThemeColors(this.background, this.text, this.accent);

  final Color background;
  final Color text;
  final Color accent;

  static ThemeColors? fromJson(Object? json) {
    if (json case {'background': String bg, 'text': String text, 'accent': String accent}) {
      if ([bg, text, accent].every(RegExp(r'^#[\da-f]{6}$').hasMatch)) {
        Color parse(String value) => Color(0xff000000 | int.parse(value.substring(1), radix: 16));
        return ThemeColors(parse(bg), parse(text), parse(accent)).readable();
      }
    }
    return null;
  }

  Map<String, String> toJson() {
    String hex(Color c) => '#${c.toARGB32().toRadixString(16).substring(2)}';
    return {'background': hex(background), 'text': hex(text), 'accent': hex(accent)};
  }

  ThemeColors readable() {
    Color adjust(bool light) => _shift(
      background,
      light ? _white : _black,
      (bg) => _surfaces(bg, light).every((c) => _contrast(c, light ? _black : _white) >= 4.5),
    );

    final light = _foreground(background) == _black;
    var bg = adjust(light);
    if (bg != background) {
      // 中灰色往两边调都能看清时，保留改动更小的一边。
      final other = adjust(!light);
      int distance(Color c) {
        final a = c.toARGB32(), b = background.toARGB32();
        int squared(int bits) {
          final d = ((a >> bits) & 255) - ((b >> bits) & 255);
          return d * d;
        }

        return squared(16) + squared(8) + squared(0);
      }

      if (distance(other) < distance(bg)) bg = other;
    }
    final goal = _foreground(bg);
    final surfaces = _surfaces(bg, goal == _black);
    return ThemeColors(
      bg,
      _shift(text, goal, (c) => surfaces.every((s) => _contrast(s, c) >= 4.5)),
      _shift(accent, goal, (c) => _contrast(surfaces[2], c) >= 3),
    );
  }
}

class ThemePreset {
  ThemePreset(
    this.name,
    int inset,
    int bg,
    int panel,
    int raised,
    int accent,
    int text,
    int warning,
    int low,
    int high,
  ) : inset = _rgb(inset),
      panel = _rgb(panel),
      raised = _rgb(raised),
      colors = ThemeColors(_rgb(bg), _rgb(text), _rgb(accent)),
      warning = _rgb(warning),
      low = _rgb(low),
      high = _rgb(high);

  final String name;
  final ThemeColors colors;
  final Color inset, panel, raised, warning, low, high;
}

Color _rgb(int rgb) => Color(0xff000000 | rgb);

// inset、背景、面板、按钮、强调色、文字、警告、低权重、高权重，按官网顺序。
// dart format off
final themes = {
  'dark': ThemePreset('NovelAI Dark', 0x0e0f21, 0x13152c, 0x191b31, 0x22253f, 0xf5f3c2, 0xffffff, 0xff7878, 0x0466ce, 0xb83700),
  'light': ThemePreset('NovelAI Light', 0xd3d0db, 0xe2e0e8, 0xeeecf4, 0xfafbff, 0x855611, 0x464058, 0xff7878, 0x3e86d2, 0xfe752c),
  'slate': ThemePreset('Slate', 0x000000, 0x02030b, 0x02030b, 0x1e2231, 0x71ffc3, 0x9b9eb8, 0xff3838, 0x0466ce, 0xb83700),
  'midnight': ThemePreset('Midnight Doll', 0x000000, 0x010101, 0x020202, 0x131313, 0xff51c5, 0xfafafa, 0xff00a4, 0x966dff, 0x980074),
  'terminal': ThemePreset('Subtle Terminal', 0x1e2129, 0x252931, 0x282c34, 0x333842, 0x57b260, 0xf7f7f7, 0xffa5a5, 0x0466ce, 0xb83700),
  'bubblegum': ThemePreset('Bubblegum', 0xdca7d7, 0xf5c4f1, 0xf6d3f3, 0xffe0fc, 0x5d69de, 0x511466, 0xeb0f78, 0x3e86d2, 0xfe752c),
  'matrix': ThemePreset('Matrix', 0x000000, 0x090909, 0x090909, 0x141714, 0x5eff50, 0xffffff, 0xff134c, 0x0466ce, 0xb83700),
  'noir': ThemePreset('Purple Noir', 0x24172e, 0x271a31, 0x2c1f36, 0x30223b, 0xcfdc34, 0xffffff, 0xff9878, 0x0466ce, 0xb83700),
  'sagiri': ThemePreset('Sagiri', 0xe7c7d5, 0xf1dbe5, 0xf9f2f5, 0xf2ebf1, 0x6b916c, 0xcd5582, 0xff005c, 0x93bdeb, 0xf99751),
  'monkey': ThemePreset('Monkey', 0x007fda, 0x0093ee, 0x009df8, 0x20adff, 0xfffb32, 0xffffff, 0xa00000, 0x1e00ff, 0xda0c0c),
  'ink': ThemePreset('Ink', 0xe5e1d3, 0xf0ede3, 0xf5f2e8, 0xfbf8ee, 0x0a1465, 0x30304b, 0xff7354, 0x3e86d2, 0xfe752c),
  'wine': ThemePreset('Wine', 0x2e1622, 0x351d29, 0x38202c, 0x3e2230, 0xabe471, 0xc6d1ae, 0xd31e5f, 0x0466ce, 0xb83700),
  'vibrowave': ThemePreset('Vibrowave', 0x00001e, 0x09032c, 0x0d0637, 0x191145, 0xcc308d, 0xfffdd2, 0xff5c46, 0x0466ce, 0xb83700),
  'sand': ThemePreset('Sand', 0xdfcda4, 0xebdab4, 0xfbf0c9, 0xfff4cb, 0xab0613, 0x3c3836, 0xff0000, 0x3e86d2, 0xfe752c),
  'gruvbox': ThemePreset('Gruvbox Dark', 0x1c1c1c, 0x232323, 0x282828, 0x3c3836, 0xb8ba37, 0xebdab2, 0xd61f1f, 0x0466ce, 0xb83700),
  'militant': ThemePreset('Counter Militant', 0x21312a, 0x2b3b34, 0x2f3f38, 0x30463d, 0xb49e69, 0xc3e5c2, 0xbd3d3d, 0x0466ce, 0xb83700),
  'amber': ThemePreset('Amber', 0x1f0100, 0x33150b, 0x3d1f15, 0x4e2a1e, 0xffce70, 0xf7f7f7, 0xff5631, 0x0466ce, 0xb83700),
  'frog': ThemePreset('Frog', 0xa4c37e, 0xb4d986, 0xf6eeaf, 0xe8e0a5, 0x633376, 0x100f20, 0xe82929, 0x3e86d2, 0xfe752c),
  'legacy': ThemePreset('NovelAI Dark (Legacy)', 0x101224, 0x1a1c2e, 0x212335, 0x2b2d3f, 0xf5f3c2, 0xffffff, 0xff7878, 0x0466ce, 0xb83700),
};
// dart format on

const _black = Color(0xff000000), _white = Color(0xffffffff);

// 按 8 位通道逐次舍入，和网页的混色结果一致。
Color _mix(Color from, Color to, double amount) {
  final start = from.toARGB32(), end = to.toARGB32();
  int channel(int bits) {
    final a = (start >> bits) & 255, b = (end >> bits) & 255;
    return (a + (b - a) * amount).round();
  }

  return Color.fromARGB(255, channel(16), channel(8), channel(0));
}

double _contrast(Color a, Color b) {
  final x = a.computeLuminance() + 0.05, y = b.computeLuminance() + 0.05;
  return math.max(x / y, y / x);
}

Color _foreground(Color bg) => _contrast(bg, _black) > _contrast(bg, _white) ? _black : _white;

Color _shift(Color color, Color goal, bool Function(Color) fits) {
  if (fits(color)) return color;
  var low = 0.0, high = 1.0;
  for (var i = 0; i < 9; i++) {
    final middle = (low + high) / 2;
    if (fits(_mix(color, goal, middle))) {
      high = middle;
    } else {
      low = middle;
    }
  }
  return _mix(color, goal, high);
}

List<Color> _surfaces(Color background, bool light) {
  final ink = light ? _black : _white;
  final raised = _mix(background, ink, light ? .05 : .07);
  return [
    _mix(background, _black, light ? .08 : .26),
    background,
    _mix(background, ink, .026),
    raised,
    _mix(raised, ink, light ? .03 : .06),
  ];
}

class ThemeStyle {
  factory ThemeStyle(String id, [ThemeColors? colors]) {
    if (id == 'custom' && colors != null) return ThemeStyle._(id, themes['dark']!, colors);
    return _presets[id] ?? _presets['dark']!;
  }

  static final _presets = themes.map((id, p) => MapEntry(id, ThemeStyle._(id, p, p.colors)));

  final String id;
  final ThemeColors colors;
  bool get standard => id == 'dark';
  Color get background => colors.background;
  Color get accent => colors.accent;
  Color get text => colors.text;
  late final bool light;
  late final Color inset, panel, raised, hover, border, select, onGold, price, muted, faint;
  late final Color danger, onDanger, dangerText;
  late final Color weightLow, weightHigh, weightNegative, choice, macro, added, extraUsage;

  ThemeStyle._(this.id, ThemePreset preset, this.colors) {
    final custom = id == 'custom';
    light = custom ? _foreground(background) == _black : preset.inset.computeLuminance() > .35;
    if (custom) {
      final [i, _, p, r, h] = _surfaces(background, light);
      inset = i;
      panel = p;
      raised = r;
      hover = h;
    } else {
      inset = preset.inset;
      panel = preset.panel;
      raised = preset.raised;
      hover = standard ? _rgb(0x2c3050) : _mix(raised, text, .06);
    }

    Color on(Color fill) {
      if (_contrast(inset, fill) >= 3) return inset;
      if (light && _contrast(_white, fill) >= 3) return _white;
      return _foreground(fill);
    }

    Color ink(Color color, double ratio, List<Color> surfaces) {
      bool fits(Color c) => surfaces.every((s) => _contrast(c, s) >= ratio);
      return _shift(color, fits(text) ? text : _foreground(surfaces.first), fits);
    }

    Color prompt(Color color) =>
        ink(color, light ? 4.5 : math.min(4.5, _contrast(text, inset) * .75), [inset]);
    Color tint(double amount) {
      final color = _mix(raised, text, amount);
      return custom ? _shift(color, raised, (c) => _contrast(c, text) >= 4.5) : color;
    }

    Color soft(int alpha, double ratio) {
      bool clear(Color s) => _contrast(_mix(s, text, alpha / 255), s) >= ratio;
      final most = alpha + 56;
      while (alpha < most && ![inset, background, panel, raised].every(clear)) {
        alpha++;
      }
      return text.withAlpha(alpha);
    }

    border = standard ? _rgb(0x343851) : tint(.1);
    select = standard ? _rgb(0x585e8c) : tint(.27);
    onGold = on(accent);
    price = ink(accent, 3, [inset, background]);
    muted = soft(0xb3, 4.5);
    faint = soft(0x85, 3);
    danger = standard ? _rgb(0xff7a8a) : preset.warning;
    onDanger = on(danger);
    dangerText = ink(danger, 3, [panel, raised, hover, background]);
    weightLow = standard ? _rgb(0x7fb2ff) : prompt(preset.low);
    weightHigh = standard ? _rgb(0xffb067) : prompt(preset.high);
    weightNegative = standard ? _rgb(0xff6b8b) : prompt(danger);
    choice = prompt(_rgb(0x9be58f));
    macro = prompt(_rgb(0xd69bff));
    added = ink(_rgb(0x9ce593), 3, [panel]);
    extraUsage = ink(_rgb(0x9773ff), 3, [inset, background]);
  }
}

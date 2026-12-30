import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../app/theme.dart';
import '../../core/settings.dart';
import '../../l10n/language.dart';
import '../generate/canvas_editor.dart' show ColorPickerPanel;

class ThemeSettings extends StatelessWidget {
  const ThemeSettings({super.key, required this.settings, required this.onChanged});

  final AppSettings settings;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final start = settings.customColors ?? ThemeStyle(settings.theme).colors.readable();
    final ids = [...themes.keys, 'custom'];
    final phone = MediaQuery.sizeOf(context).width < 600;
    void update(ThemeColors colors) {
      settings.customColors = colors.readable();
      onChanged();
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = phone
            ? 3
            : constraints.maxWidth < 550
            ? 4
            : 5;
        final fontSize = (constraints.maxWidth * (phone ? .04 : .033)).clamp(10.0, 12.0);
        Widget card(String id) {
          final selected = settings.theme == id;
          final style = ThemeStyle(id, start);
          return Expanded(
            flex: phone && id == 'custom' ? 2 : 1,
            child: Semantics(
              selected: selected,
              button: true,
              child: Material(
                color: Palette.raised,
                shape: RoundedRectangleBorder(
                  side: selected ? BorderSide(color: Palette.accent) : BorderSide.none,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: InkWell(
                  key: ValueKey('theme-$id'),
                  borderRadius: BorderRadius.circular(5),
                  onTap: () {
                    if (selected) return;
                    settings.theme = id;
                    if (id == 'custom') settings.customColors = start;
                    onChanged();
                  },
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _Preview(style),
                        const SizedBox(height: 4),
                        Text(
                          themes[id]?.name ?? context.l10n.custom,
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: fontSize, height: 1.2),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.l10n.theme,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 10),
            for (var row = 0; row < ids.length; row += columns) ...[
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 6,
                  children: [for (final id in ids.skip(row).take(columns)) card(id)],
                ),
              ),
              const SizedBox(height: 6),
            ],
            if (settings.theme == 'custom')
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Wrap(
                  spacing: 28,
                  runSpacing: 10,
                  children: [
                    _Swatch(
                      context.l10n.background,
                      start.background,
                      (c) => update(ThemeColors(c, start.text, start.accent)),
                    ),
                    _Swatch(
                      context.l10n.themeText,
                      start.text,
                      (c) => update(ThemeColors(start.background, c, start.accent)),
                    ),
                    _Swatch(
                      context.l10n.themeAccent,
                      start.accent,
                      (c) => update(ThemeColors(start.background, start.text, c)),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _Preview extends StatelessWidget {
  const _Preview(this.style);
  final ThemeStyle style;

  @override
  Widget build(BuildContext context) {
    Widget line(double fraction, Color color) => FractionallySizedBox(
      alignment: Alignment.centerLeft,
      widthFactor: fraction,
      child: SizedBox(height: 2, child: ColoredBox(color: color)),
    );
    return Container(
      height: 32,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: style.background,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: style.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(flex: 14, child: ColoredBox(color: style.inset)),
          Expanded(
            flex: 86,
            child: Container(
              margin: const EdgeInsets.all(3),
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(color: style.panel, borderRadius: BorderRadius.circular(3)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  line(.8, style.text),
                  const SizedBox(height: 3),
                  line(.55, style.muted),
                  const Spacer(),
                  SizedBox(height: 5, child: ColoredBox(color: style.accent)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch(this.label, this.color, this.onChanged);

  final String label;
  final Color color;
  final ValueChanged<Color> onChanged;

  @override
  Widget build(BuildContext context) {
    return MenuAnchor(
      consumeOutsideTap: true,
      menuChildren: [
        Padding(
          padding: const EdgeInsets.all(10),
          child: ColorPickerPanel(color: color, onChanged: onChanged, opaque: true),
        ),
      ],
      builder: (context, menu, _) => InkWell(
        onTap: () => menu.isOpen ? menu.close() : menu.open(),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 10,
          children: [
            Text(label),
            Container(
              width: 48,
              height: 36,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: Palette.faint),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

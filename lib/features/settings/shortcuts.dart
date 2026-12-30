import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../l10n/language.dart';
import '../generate/canvas_editor.dart' show CanvasTool;

class ShortcutList extends StatelessWidget {
  const ShortcutList({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 24,
      children: [
        _group(l.general, [
          _row(l.switchImages, ['←', '→', '↑', '↓']),
          _row(l.saveImage, ['Ctrl', 'S']),
          _row(l.copyImage, ['Ctrl', 'C']),
          _row(l.pasteImage, ['Ctrl', 'V']),
          _row(l.back, ['Esc']),
        ]),
        _group(l.generate, [
          _row(l.generate, ['Ctrl', 'Enter']),
          _row(l.runDirectorTool, ['Ctrl', 'Enter']),
          _row(l.chooseTagSuggestion, ['↑', '↓']),
          _row(l.insertTagSuggestion, ['Tab']),
          _row(l.showCompareReference, [l.spaceKey]),
        ]),
        _group(l.history, [
          _row(l.reuseParameters, ['Ctrl', l.click]),
          _row(l.reuseSeed, ['Shift', l.click]),
          _row(l.reuseWithSeed, ['Ctrl', 'Shift', l.click]),
          _row(l.multiSelect, ['Ctrl', 'Alt', l.click]),
          _row(l.selectRange, ['Shift', 'Alt', l.click]),
        ]),
        _group(l.gallery, [
          _row(l.viewLarge, ['Enter']),
          _row(l.toggleViewerParameters, ['I']),
          _row(l.multiSelect, ['Ctrl', l.click]),
          _row(l.selectRange, ['Shift', l.click]),
          _row(l.selectAll, ['Ctrl', 'A']),
          _row(l.delete, ['Delete']),
        ]),
        _group(l.canvas, [
          for (final tool in CanvasTool.values)
            _row(tool.shortcutLabel, [
              tool.key,
            ], tool == CanvasTool.colorPicker ? ['Ctrl', l.click] : null),
          _row(l.setCloneSource, ['Alt', l.click]),
          _row(l.brushSize, ['[', ']']),
          _row(l.copyToLayer, ['Alt', 'L']),
          _row(l.cutToLayer, ['Alt', 'Shift', 'L']),
          _row(l.undo, ['Ctrl', 'Z']),
          _row(l.redo, ['Ctrl', 'Y']),
          _row(l.fitWindow, ['Ctrl', '0']),
        ]),
        _group(l.pinboard, [
          _row(l.removeSelectedItem, ['Delete']),
          _row(l.undo, ['Ctrl', 'Z']),
          _row(l.redo, ['Ctrl', 'Y']),
        ]),
      ],
    );
  }

  Widget _group(String title, List<Widget> rows) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      const SizedBox(height: 14),
      LayoutBuilder(
        builder: (_, box) {
          final width = box.maxWidth >= 576 ? (box.maxWidth - 36) / 2 : box.maxWidth;
          return Wrap(
            spacing: 36,
            runSpacing: 4,
            children: [for (final row in rows) SizedBox(width: width, child: row)],
          );
        },
      ),
    ],
  );

  Widget _row(String label, List<String> keys, [List<String>? alternative]) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 34),
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      runAlignment: WrapAlignment.center,
      spacing: 12,
      runSpacing: 4,
      children: [
        Text(label, style: const TextStyle(fontSize: 14)),
        Wrap(
          spacing: 12,
          runSpacing: 4,
          children: [_combo(keys), if (alternative != null) _combo(alternative)],
        ),
      ],
    ),
  );

  Widget _combo(List<String> keys) => Wrap(
    spacing: 4,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      for (final key in keys)
        if (key == tr.click)
          Text(key, style: TextStyle(fontSize: 13, color: Palette.muted))
        else
          Container(
            constraints: const BoxConstraints(minWidth: 26),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: Palette.raised,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              key,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Palette.text),
            ),
          ),
    ],
  );
}

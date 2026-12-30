import 'package:material_ui/material_ui.dart';

import '../../api/generation.dart';
import '../../app/palette.dart';
import '../../core/mask_grid.dart';
import '../../l10n/language.dart';
import 'character_section.dart' show genderIcon;
import 'generate_controller.dart';
import 'widgets.dart';

/// 官网摆角色位置时的参考线：无、三分、黄金分割（Phi）、自定义行列的网格。
enum _Guide {
  none,
  thirds,
  golden,
  grid;

  String get label => switch (this) {
    _Guide.none => tr.none,
    _Guide.thirds => tr.thirds,
    _Guide.golden => 'Phi',
    _Guide.grid => tr.grid,
  };
}

const _phi = 1.6180339887498949;

/// 竖线和横线的位置（0 到 1）。
(List<double>, List<double>) _guideLines(_Guide guide, int columns, int rows) => switch (guide) {
  _Guide.none => (const [], const []),
  _Guide.thirds => (const [1 / 3, 2 / 3], const [1 / 3, 2 / 3]),
  _Guide.golden => (const [1 - 1 / _phi, 1 / _phi], const [1 - 1 / _phi, 1 / _phi]),
  _Guide.grid => (
    [for (var i = 1; i < columns; i++) i / columns],
    [for (var i = 1; i < rows; i++) i / rows],
  ),
};

/// 官网位置编辑器上角色的名字：提示词第一个标签是性别（girl、boy…）时取第二个，否则取第一个，
/// 超过 12 个字截断。
String characterLabel(String prompt) {
  final tags = [
    for (final t in prompt.split(','))
      if (t.trim().isNotEmpty) t.trim(),
  ];
  const genders = {'girl', 'female', 'boy', 'male', '1boy', '1girl'};
  final gendered = tags.isNotEmpty && genders.contains(tags.first.toLowerCase());
  final label = (gendered ? (tags.length > 1 ? tags[1] : '') : (tags.isEmpty ? '' : tags.first));
  return label.length > 12 ? '${label.substring(0, 12)}…' : label;
}

/// 官网那样直接在画布上摆角色：上面选角色，点或拖动放到想要的位置。
/// V4.5 只能放在 5 × 5 的格子里，V5 可以放在任意位置。
class PositionEditor extends StatefulWidget {
  const PositionEditor({super.key, required this.controller});

  final GenerateController controller;

  @override
  State<PositionEditor> createState() => _PositionEditorState();
}

class _PositionEditorState extends State<PositionEditor> {
  static const _markerSize = 32.0;

  int _selected = 0;

  _Guide get _guide => _Guide.values.firstWhere(
    (g) => g.name == _c.settings.positionGrid,
    orElse: () => _Guide.none,
  );

  void _setGuide(void Function() change) {
    setState(change);
    _c.settingsChanged();
  }

  GenerateController get _c => widget.controller;
  List<CharacterPrompt> get _chars => _c.params.characters;

  (double, double) _snap(double x, double y) {
    x = x.clamp(0.0, 1.0);
    y = y.clamp(0.0, 1.0);
    if (_c.params.model.snapsPositionsToGrid) {
      return (snapToCharacterGrid(x), snapToCharacterGrid(y));
    }
    double round(double v) => (v * 1000).round() / 1000;
    return (round(x), round(y));
  }

  /// 按下的位置落在哪个角色的圆点上（优先当前选中的）。
  int? _hit(Offset local, Size size) {
    bool near(CharacterPrompt c) =>
        (Offset(c.x * size.width, c.y * size.height) - local).distance <= _markerSize / 2 + 2;
    if (near(_chars[_selected])) return _selected;
    for (var i = _chars.length - 1; i >= 0; i--) {
      if (near(_chars[i])) return i;
    }
    return null;
  }

  void _moveTo(Offset local, Size size) {
    final ch = _chars[_selected];
    final (x, y) = _snap(local.dx / size.width, local.dy / size.height);
    if (ch.x == x && ch.y == y) return;
    _c.update((_) {
      ch.x = x;
      ch.y = y;
    });
  }

  void _onDown(Offset local, Size size) {
    final hit = _hit(local, size);
    if (hit != null && hit != _selected) setState(() => _selected = hit);
  }

  void _onTap(Offset local, Size size) {
    if (_hit(local, size) == null) _moveTo(local, size);
  }

  @override
  Widget build(BuildContext context) {
    final p = _c.params;
    final chars = _chars;
    if (chars.isEmpty) return const SizedBox.shrink();
    _selected = _selected.clamp(0, chars.length - 1);
    final grid = p.model.snapsPositionsToGrid;
    final aspect = p.width / p.height;
    // 官网：图生图时底下垫着基础图（70% 不透明），聚焦重绘的区域外调暗。
    final base = _c.baseImage;
    final overlap = p.customPositions
        ? overlappingCharacters(chars, freeform: !grid)
        : const <int>{};

    return LayoutBuilder(
      builder: (context, box) {
        final short = box.maxHeight < 340;
        final compact = short || box.maxWidth < 620;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!short)
              SizedBox(
                height: compact ? 52 : 64,
                child: Center(child: _tabs(chars)),
              ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    var w = constraints.maxWidth;
                    var h = w / aspect;
                    if (h > constraints.maxHeight) {
                      h = constraints.maxHeight;
                      w = h * aspect;
                    }
                    final size = Size(w, h);
                    final order = [
                      for (var i = 0; i < chars.length; i++)
                        if (i != _selected) i,
                      _selected,
                    ];
                    return Center(
                      child: SizedBox.fromSize(
                        key: const ValueKey('position-canvas'),
                        size: size,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.precise,
                          child: GestureDetector(
                            onPanDown: (d) => _onDown(d.localPosition, size),
                            onPanUpdate: (d) => _moveTo(d.localPosition, size),
                            onTapUp: (d) => _onTap(d.localPosition, size),
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                Positioned.fill(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: Palette.panel,
                                      border: Border.all(color: Palette.border, width: 0.8),
                                    ),
                                  ),
                                ),
                                if (base != null)
                                  Positioned.fill(
                                    child: Opacity(
                                      opacity: 0.7,
                                      child: Image(
                                        image: base.image,
                                        fit: BoxFit.fill,
                                        gaplessPlayback: true,
                                      ),
                                    ),
                                  ),
                                if (base != null && base.focused)
                                  Positioned.fill(
                                    child: CustomPaint(
                                      painter: _FocusPainter(base.focusArea!, base.mask!),
                                    ),
                                  ),
                                Positioned.fill(
                                  child: CustomPaint(
                                    painter: grid
                                        ? _GuidePainter(
                                            const [0.2, 0.4, 0.6, 0.8],
                                            const [0.2, 0.4, 0.6, 0.8],
                                          )
                                        : _GuidePainter.of(
                                            _guideLines(
                                              _guide,
                                              _c.settings.gridColumns,
                                              _c.settings.gridRows,
                                            ),
                                          ),
                                  ),
                                ),
                                for (final i in order)
                                  Positioned(
                                    left: chars[i].x * w - _markerSize / 2,
                                    top: chars[i].y * h - _markerSize / 2,
                                    child: _Marker(
                                      index: i,
                                      character: chars[i],
                                      selected: i == _selected,
                                      overlapping: overlap.contains(i),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            SizedBox(
              height: compact ? 52 : 64,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 24),
                child: Row(
                  children: [
                    if (!grid && compact)
                      SquareButton(
                        icon: Icons.grid_4x4,
                        tooltip: context.l10n.guides,
                        selected: _guide != _Guide.none,
                        onPressed: _showGuides,
                      )
                    else if (!grid) ...[
                      Text(
                        context.l10n.guides,
                        style: TextStyle(fontSize: 14, color: Palette.muted),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(width: 240, child: _guideOptions()),
                      if (_guide == _Guide.grid) ...[const SizedBox(width: 10), _gridSize()],
                    ],
                    if (short) Expanded(child: Center(child: _tabs(chars))) else const Spacer(),
                    FilledButton(
                      onPressed: () => _c.setEditingPositions(false),
                      child: Text(context.l10n.done),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _guideOptions() => Segmented<_Guide>(
    values: _Guide.values,
    selected: _guide,
    label: (g) => g.label,
    height: 40,
    onChanged: (g) => _setGuide(() => _c.settings.positionGrid = g.name),
  );

  Widget _gridSize() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      _Stepper(
        tooltip: tr.columnCount,
        value: _c.settings.gridColumns,
        onChanged: (v) => _setGuide(() => _c.settings.gridColumns = v),
      ),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: 4),
        child: Text('×', style: TextStyle(color: Palette.muted)),
      ),
      _Stepper(
        tooltip: tr.rowCount,
        value: _c.settings.gridRows,
        onChanged: (v) => _setGuide(() => _c.settings.gridRows = v),
      ),
    ],
  );

  void _showGuides() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Palette.panel,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 440),
      builder: (context) => ListenableBuilder(
        listenable: _c,
        builder: (context, _) => SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Text(tr.guides, style: TextStyle(fontWeight: FontWeight.w600)),
                    const Spacer(),
                    IconButton(
                      tooltip: tr.closeGuides,
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                _guideOptions(),
                if (_guide == _Guide.grid) ...[const SizedBox(height: 14), _gridSize()],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tabs(List<CharacterPrompt> chars) {
    return Container(
      height: 40,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Palette.panel,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Palette.border, width: 0.8),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, ch) in chars.indexed)
              Opacity(
                opacity: ch.enabled ? 1 : 0.45,
                child: Material(
                  color: i == _selected ? Palette.raised : Colors.transparent,
                  borderRadius: BorderRadius.circular(4),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(4),
                    onTap: () => setState(() => _selected = i),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        children: [
                          Text(
                            '${i + 1}',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: i == _selected ? Palette.text : Palette.muted,
                            ),
                          ),
                          const SizedBox(width: 3),
                          Icon(genderIcon(ch.gender), size: 14, color: Palette.muted),
                          if (characterLabel(ch.prompt).isNotEmpty) ...[
                            const SizedBox(width: 4),
                            Text(
                              characterLabel(ch.prompt),
                              style: TextStyle(
                                fontSize: 13,
                                color: i == _selected ? Palette.text : Palette.muted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Marker extends StatelessWidget {
  const _Marker({
    required this.index,
    required this.character,
    required this.selected,
    this.overlapping = false,
  });

  final int index;
  final CharacterPrompt character;
  final bool selected;

  /// 和别的角色叠在一起时描红边。
  final bool overlapping;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Opacity(
        opacity: character.enabled ? 1 : 0.45,
        child: Container(
          width: _PositionEditorState._markerSize,
          height: _PositionEditorState._markerSize,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: selected ? Palette.accent : Palette.raised,
            border: Border.all(
              color: overlapping ? Palette.warning : Palette.text.withValues(alpha: 0.85),
              width: overlapping ? 2 : 1.5,
            ),
            boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 6)],
          ),
          child: Text(
            '${index + 1}',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: selected ? Palette.onGold : Palette.text,
            ),
          ),
        ),
      ),
    );
  }
}

class _GuidePainter extends CustomPainter {
  final theme = Palette.current;
  _GuidePainter(this.verticals, this.horizontals);

  _GuidePainter.of((List<double>, List<double>) lines) : this(lines.$1, lines.$2);

  /// 竖线和横线的位置（0 到 1）。
  final List<double> verticals;
  final List<double> horizontals;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Palette.text.withAlpha(0x2e)
      ..strokeWidth = 1;
    for (final f in verticals) {
      canvas.drawLine(Offset(size.width * f, 0), Offset(size.width * f, size.height), paint);
    }
    for (final f in horizontals) {
      canvas.drawLine(Offset(0, size.height * f), Offset(size.width, size.height * f), paint);
    }
  }

  @override
  bool shouldRepaint(_GuidePainter old) =>
      old.theme != theme ||
      old.verticals.join() != verticals.join() ||
      old.horizontals.join() != horizontals.join();
}

/// 聚焦重绘的区域外调暗（区域按蒙版格子算）。
class _FocusPainter extends CustomPainter {
  _FocusPainter(this.area, this.mask);

  final CellRect area;
  final MaskGrid mask;

  @override
  void paint(Canvas canvas, Size size) {
    final cw = size.width / mask.width, ch = size.height / mask.height;
    final rect = Rect.fromLTWH(area.x * cw, area.y * ch, area.width * cw, area.height * ch);
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(rect),
      Paint()..color = const Color(0x80000000),
    );
  }

  @override
  bool shouldRepaint(_FocusPainter old) => old.area != area;
}

/// 官网网格行列数的「− n +」（2 到 12）。
class _Stepper extends StatelessWidget {
  const _Stepper({required this.tooltip, required this.value, required this.onChanged});

  final String tooltip;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Container(
        height: 42,
        decoration: BoxDecoration(
          color: Palette.panel,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: Palette.border, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            FlatIconButton(
              icon: Icons.remove,
              tooltip: '',
              size: 38,
              iconSize: 17,
              onPressed: value <= 2 ? null : () => onChanged(value - 1),
            ),
            SizedBox(width: 22, child: Text('$value', textAlign: TextAlign.center)),
            FlatIconButton(
              icon: Icons.add,
              tooltip: '',
              size: 38,
              iconSize: 17,
              onPressed: value >= 12 ? null : () => onChanged(value + 1),
            ),
          ],
        ),
      ),
    );
  }
}

import 'package:material_ui/material_ui.dart';

import '../../api/generation.dart';
import '../../app/palette.dart';
import '../../core/token_counter.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
import 'prompt_field.dart';
import 'widgets.dart';

IconData genderIcon(CharacterGender g) => switch (g) {
  CharacterGender.female => Icons.female,
  CharacterGender.male => Icons.male,
  CharacterGender.other => Icons.circle_outlined,
};

/// 角色提示词：标题卡片（添加角色、位置模式），下面每个角色一张卡。
class CharacterSection extends StatelessWidget {
  const CharacterSection({super.key, required this.controller, this.onStartPositioning});

  final VoidCallback? onStartPositioning;

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    final p = controller.params;
    final max = p.model.maxCharacters;
    final full = p.characters.length >= max;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NaiCard(
          padding: const EdgeInsets.fromLTRB(13, 12, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.l10n.characterPrompts,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                        SizedBox(height: 2),
                        Text(
                          context.l10n.characterPromptsHint,
                          style: TextStyle(fontSize: 13, color: Palette.muted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  PopupMenuButton<CharacterGender>(
                    tooltip: full
                        ? context.l10n.characterLimit(p.model.label, max)
                        : context.l10n.addCharacter,
                    enabled: !full,
                    position: PopupMenuPosition.under,
                    onSelected: controller.addCharacter,
                    itemBuilder: (_) => [
                      for (final g in CharacterGender.values)
                        PopupMenuItem(
                          value: g,
                          height: 36,
                          child: Row(
                            children: [
                              Icon(genderIcon(g), size: 16),
                              const SizedBox(width: 8),
                              Text(g.label),
                            ],
                          ),
                        ),
                    ],
                    child: IgnorePointer(
                      child: SquareButton(
                        icon: Icons.add,
                        tooltip: '',
                        onPressed: full ? null : () {},
                      ),
                    ),
                  ),
                ],
              ),
              if (p.characters.isNotEmpty) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text(
                      context.l10n.position,
                      style: TextStyle(fontSize: 14, color: Palette.muted),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Segmented<bool>(
                        values: const [false, true],
                        selected: p.customPositions,
                        label: (v) => v ? context.l10n.custom : context.l10n.aiChoice,
                        onChanged: (v) {
                          controller.update((p) => p.customPositions = v);
                          if (!v) controller.setEditingPositions(false);
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    SquareButton(
                      icon: Icons.ads_click,
                      tooltip: controller.editingPositions
                          ? context.l10n.finishPositioning
                          : context.l10n.placeCharacters,
                      width: 40,
                      selected: controller.editingPositions,
                      onPressed: () {
                        if (!controller.editingPositions) onStartPositioning?.call();
                        controller.setEditingPositions(!controller.editingPositions);
                      },
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        if (controller.charactersOverlap)
          Padding(
            padding: EdgeInsets.only(top: 6),
            child: HintText(context.l10n.overlappingCharacters, color: Palette.warning),
          ),
        if (p.characters.length > max)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: HintText(
              context.l10n.extraCharacters(p.model.label, max),
              color: Palette.danger,
            ),
          ),
        for (final (i, c) in p.characters.indexed)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: CharacterCard(
              key: ObjectKey(c),
              controller: controller,
              character: c,
              index: i,
              count: p.characters.length,
            ),
          ),
      ],
    );
  }
}

class CharacterCard extends StatefulWidget {
  const CharacterCard({
    super.key,
    required this.controller,
    required this.character,
    required this.index,
    required this.count,
  });

  final GenerateController controller;
  final CharacterPrompt character;
  final int index;
  final int count;

  @override
  State<CharacterCard> createState() => _CharacterCardState();
}

class _CharacterCardState extends State<CharacterCard> {
  CharacterPrompt get _c => widget.character;

  late final _prompt = PromptTextController(text: _c.prompt);
  late final _uc = PromptTextController(text: _c.uc);
  int _tab = 0;
  bool _collapsed = false;

  @override
  void dispose() {
    _prompt.dispose();
    _uc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final c = _c;
    final medium = controller.params.isMedium;
    final ucLocked = _tab == 1 && medium;
    final text = _tab == 0 ? _prompt : _uc;

    return Opacity(
      opacity: c.enabled ? 1 : 0.55,
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Palette.inset,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Palette.border, width: 0.8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: 38,
              color: Palette.panel,
              padding: const EdgeInsets.only(left: 12, right: 4),
              child: Row(
                children: [
                  Icon(genderIcon(c.gender), size: 15, color: Palette.muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        context.l10n.characterNumber(widget.index + 1),
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: Palette.muted,
                        ),
                      ),
                    ),
                  ),
                  FlatIconButton(
                    icon: Icons.arrow_drop_up,
                    iconSize: 24,
                    tooltip: context.l10n.moveUp,
                    onPressed: widget.index > 0 ? () => controller.moveCharacter(c, -1) : null,
                  ),
                  FlatIconButton(
                    icon: Icons.arrow_drop_down,
                    iconSize: 24,
                    tooltip: context.l10n.moveDown,
                    onPressed: widget.index < widget.count - 1
                        ? () => controller.moveCharacter(c, 1)
                        : null,
                  ),
                  FlatIconButton(
                    icon: Icons.check,
                    tooltip: c.enabled ? context.l10n.enabledHint : context.l10n.disabledHint,
                    color: c.enabled ? Palette.text : Palette.faint,
                    onPressed: () => controller.update((_) => c.enabled = !c.enabled),
                  ),
                  FlatIconButton(
                    icon: Icons.delete_outline,
                    tooltip: context.l10n.deleteCharacter,
                    onPressed: () => controller.removeCharacter(c),
                  ),
                  FlatIconButton(
                    icon: _collapsed ? Icons.unfold_more : Icons.unfold_less,
                    tooltip: _collapsed ? context.l10n.expand : context.l10n.collapse,
                    onPressed: () => setState(() => _collapsed = !_collapsed),
                  ),
                ],
              ),
            ),
            if (!_collapsed)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TabToggle(
                        labels: [context.l10n.prompt, context.l10n.negativePrompt],
                        index: _tab,
                        onChanged: (i) => setState(() => _tab = i),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Padding(
                      padding: const EdgeInsets.only(left: 3),
                      child: PromptField(
                        key: ValueKey(_tab),
                        controller: text,
                        generator: controller,
                        enabled: !ucLocked,
                        minLines: 2,
                        maxLines: 8,
                        hintText: ucLocked ? context.l10n.economyNoNegative : null,
                        onChanged: (value) {
                          if (_tab == 0) {
                            c.prompt = value;
                          } else {
                            c.uc = value;
                          }
                          controller.edited();
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                    ListenableBuilder(
                      listenable: Listenable.merge([
                        text,
                        controller.tokenTick,
                        TokenCounter.instance,
                      ]),
                      builder: (_, _) => TokenMeterBar(
                        meter: controller.tokenUsage.characterMeter(
                          widget.index,
                          negative: _tab == 1,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

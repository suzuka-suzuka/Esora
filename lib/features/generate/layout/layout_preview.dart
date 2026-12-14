import 'package:material_ui/material_ui.dart';

import '../../../app/esora_logo.dart';
import '../../../app/palette.dart';
import '../../../core/settings.dart';
import '../../../l10n/language.dart';
import '../widgets.dart';
import 'layout_view.dart';
import 'page_layout.dart';

/// 布局编辑器的实时预览：用真实的 [LayoutView] 渲染当前正在编辑的布局，
/// 元素用轻量样例呈现，支持交互（折起面板、拖宽窄、切标签页），点元素可以选中它。
class LayoutPreview extends StatefulWidget {
  const LayoutPreview({
    super.key,
    required this.layout,
    required this.previewSettings,
    this.selected,
    this.onSelect,
  });

  final PageLayout layout;
  final AppSettings previewSettings;
  final Object? selected;
  final ValueChanged<LayoutNode>? onSelect;

  @override
  State<LayoutPreview> createState() => _LayoutPreviewState();
}

class _LayoutPreviewState extends State<LayoutPreview> {
  static bool _visible(String id) => id != 'legacy-notice' && id != 'dev-tools';

  static SummaryItem? _summary(String id) => switch (id) {
    'steps' => SummaryItem(tr.steps, '23'),
    'guidance' => SummaryItem(tr.guidance, '7.0'),
    'seed' => SummaryItem(tr.seed, tr.random),
    'sampler' => SummaryItem(tr.sampler, 'Euler Ancestral'),
    'cfg-rescale' => SummaryItem(tr.rescale, '0.00'),
    'noise-schedule' => SummaryItem(tr.noiseSchedule, 'Karras'),
    'legacy-uc' => SummaryItem(tr.legacy, tr.off),
    _ => null,
  };

  Widget _wrap(LayoutElement e, Widget child) {
    final selected = identical(widget.selected, e);
    if (widget.onSelect == null && !selected) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: widget.onSelect == null ? null : () => widget.onSelect!(e),
      child: selected
          ? DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: Palette.accent, width: 1.5),
              ),
              child: child,
            )
          : child,
    );
  }

  Widget? _element(BuildContext context, LayoutElement e, ElementSlot slot) {
    final w = _buildSample(e, slot);
    return w == null ? null : _wrap(e, w);
  }

  Widget? _buildSample(LayoutElement e, ElementSlot slot) {
    switch (e.id) {
      case 'nav-back':
        return const Padding(padding: EdgeInsets.all(4), child: EsoraLogo(size: 26));
      case 'reset-inputs':
        return Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(color: Palette.raised, borderRadius: BorderRadius.circular(4)),
          child: const Icon(Icons.delete_sweep_outlined, size: 18),
        );
      case 'anlas-balance':
        return Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Palette.border, width: 0.8),
          ),
          child: const Center(
            widthFactor: 1,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Opus',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Palette.muted),
                ),
                SizedBox(width: 8),
                AnlasAmount('500', color: Palette.text, size: 14),
              ],
            ),
          ),
        );
      case 'nav-menu':
        Widget square(IconData icon) => Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(color: Palette.raised, borderRadius: BorderRadius.circular(4)),
          child: Icon(icon, size: 18),
        );
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            square(Icons.auto_fix_high),
            const SizedBox(width: 6),
            square(Icons.crop_free),
          ],
        );
      case 'panel-collapse':
        final collapse = slot.onCollapsePanel;
        if (collapse == null) return null;
        return SquareButton(
          icon: Icons.keyboard_double_arrow_left,
          tooltip: tr.collapsePanel,
          onPressed: collapse,
        );
      case 'model':
        return _pillRow(tr.model, 'V5 Curated ⌄');
      case 'model-mode-row':
        return Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [_pillRow(tr.model, 'V5 Curated ⌄'), _pillRow(tr.mode, tr.anime)],
        );
      case 'prompt':
        return _promptSample(e, slot);
      case 'import-image':
        return _cardSample(Icons.file_upload_outlined, tr.importImage, tr.importImageHint);
      case 'input-image':
        return _cardSample(Icons.image_outlined, tr.imageToImage, tr.uploadOrDraw);
      case 'characters':
        return _cardSample(Icons.person_outline, tr.characterPrompts, tr.setCharacterPosition);
      case 'vibe-transfer':
        return _cardSample(Icons.auto_awesome_outlined, tr.vibeTransfer, tr.vibePreviewHint);
      case 'character-references':
        return _cardSample(Icons.portrait_outlined, tr.preciseReference, tr.precisePreviewHint);
      case 'resolution':
        return _resolutionSample();
      case 'image-count':
        return _segmentedSample(tr.imagesToGenerate, const ['1', '2', '3', '4']);
      case 'steps':
        return _sliderSample(tr.steps, '23', 0.46);
      case 'guidance':
        return _sliderSample(tr.promptGuidance, '7.0', 0.67);
      case 'seed':
        return _fieldSample(tr.seed, tr.random, compact: slot.inRow);
      case 'sampler':
        return _fieldSample(tr.sampler, 'Euler Ancestral ⌄', compact: slot.inRow);
      case 'cfg-rescale':
        return _sliderSample(tr.guidanceRescale, '0.00', 0.0);
      case 'noise-schedule':
        return _fieldSample(tr.noiseSchedule, 'Karras ⌄');
      case 'legacy-uc':
        return Row(
          children: [
            Icon(Icons.check_box_outline_blank, size: 16, color: Palette.muted),
            SizedBox(width: 6),
            Expanded(
              child: Text(
                tr.legacyPrompt,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13),
              ),
            ),
          ],
        );
      case 'ai-settings-reset':
        return const Icon(Icons.restart_alt, size: 18, color: Palette.muted);
      case 'banner-stack':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr.opusRemaining(73),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: Palette.muted),
            ),
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: const LinearProgressIndicator(
                value: 0.73,
                minHeight: 4,
                backgroundColor: Palette.inset,
                color: Palette.accent,
              ),
            ),
          ],
        );
      case 'generate':
        return Container(
          height: 40,
          decoration: BoxDecoration(color: Palette.accent, borderRadius: BorderRadius.circular(4)),
          alignment: Alignment.center,
          child: Text(
            tr.generateImages(1),
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Palette.background),
          ),
        );
      case 'results-viewer':
        return _viewerSample();
      case 'history':
        final orientation = e.options['orientation'] as String? ?? 'auto';
        final horizontal = orientation == 'horizontal' || (orientation == 'auto' && slot.inRow);
        return _historySample(horizontal: horizontal, onCollapse: slot.onCollapsePanel);
      default:
        return null;
    }
  }

  Widget _pillRow(String label, String value) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: Palette.border, width: 0.8),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: const TextStyle(fontSize: 12, color: Palette.muted)),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(color: Palette.raised, borderRadius: BorderRadius.circular(4)),
          child: Text(value, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        ),
      ],
    ),
  );

  Widget _promptSample(LayoutElement e, ElementSlot slot) {
    final o = e.options;
    final fill = o['fill'] == true && slot.fill;
    final minLines = (o['minLines'] as num?)?.toInt() ?? 4;
    final disableDetach = o['disableUcDetach'] == true;
    final boxHeight = (minLines.clamp(2, 12) * 18.0) + 28;

    Widget box(String title, String hint, {bool expand = false}) {
      final inner = Container(
        height: expand ? null : boxHeight,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Palette.inset,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: Palette.border, width: 0.8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                const Spacer(),
                const Icon(Icons.bookmarks_outlined, size: 14, color: Palette.muted),
              ],
            ),
            const SizedBox(height: 6),
            Text(hint, style: const TextStyle(fontSize: 12, color: Palette.faint)),
          ],
        ),
      );
      return expand ? Expanded(child: inner) : inner;
    }

    if (fill) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          box(disableDetach ? tr.promptTabs : tr.prompt, tr.promptPlaceholder, expand: true),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        box(disableDetach ? tr.promptTabs : tr.prompt, '1girl, blue sky, masterpiece…'),
        if (!disableDetach) ...[
          const SizedBox(height: 8),
          Container(
            height: 62,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Palette.inset,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Palette.border, width: 0.8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr.negativePrompt,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                SizedBox(height: 4),
                Text('lowres, bad anatomy…', style: TextStyle(fontSize: 12, color: Palette.faint)),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _cardSample(IconData icon, String title, String subtitle) => NaiCard(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    child: Row(
      children: [
        Icon(icon, size: 18, color: Palette.muted),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11.5, color: Palette.muted),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _resolutionSample() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Text(tr.resolution, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: Palette.raised,
              borderRadius: BorderRadius.circular(4),
            ),
            child: const Text('832 × 1216', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
      const SizedBox(height: 6),
      Row(
        children: [
          Container(
            width: 86,
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
              color: Palette.raised,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text('${tr.normalSize} ⌄', style: TextStyle(fontSize: 12)),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Container(
              height: 30,
              decoration: BoxDecoration(
                color: Palette.inset,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: Palette.border, width: 0.8),
              ),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  Icon(Icons.crop_portrait, size: 15, color: Palette.accent),
                  Icon(Icons.crop_landscape, size: 15, color: Palette.muted),
                  Icon(Icons.crop_square, size: 15, color: Palette.muted),
                ],
              ),
            ),
          ),
        ],
      ),
    ],
  );

  Widget _segmentedSample(String title, List<String> items) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      Container(
        height: 30,
        decoration: BoxDecoration(
          color: Palette.inset,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: Palette.border, width: 0.8),
        ),
        child: Row(
          children: [
            for (final (i, label) in items.indexed)
              Expanded(
                child: Container(
                  alignment: Alignment.center,
                  decoration: i == 0
                      ? BoxDecoration(color: Palette.raised, borderRadius: BorderRadius.circular(5))
                      : null,
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      color: i == 0 ? Palette.accent : Palette.muted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ],
  );

  Widget _sliderSample(String label, String value, double ratio) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Text(label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Palette.raised,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(value, style: const TextStyle(fontSize: 12)),
          ),
        ],
      ),
      const SizedBox(height: 6),
      ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: LinearProgressIndicator(
          value: ratio,
          minHeight: 4,
          backgroundColor: Palette.inset,
          color: Palette.accent,
        ),
      ),
    ],
  );

  Widget _fieldSample(String label, String value, {bool compact = false}) {
    final box = Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        color: Palette.raised,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Palette.border, width: 0.8),
      ),
      child: Text(value, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
    );
    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          box,
        ],
      );
    }
    return Row(
      children: [
        Text(label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
        const SizedBox(width: 8),
        Expanded(child: box),
      ],
    );
  }

  Widget _viewerSample() {
    final bars = barsOf(widget.layout);

    Widget barWidget(String edge, {required bool vertical}) {
      final cfg = bars[edge];
      if (cfg == null) return const SizedBox.shrink();
      final chips = <Widget>[];
      for (final zone in const ['start', 'center', 'end']) {
        for (final group in cfg.zones[zone] ?? const <List<String>>[]) {
          final visible = [
            for (final id in group)
              if (id != 'divider' &&
                  id != 'save.contest' &&
                  id != 'save.info' &&
                  id != 'save.explore-upload')
                id,
          ];
          if (visible.isEmpty) continue;
          chips.add(
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              decoration: BoxDecoration(
                color: Palette.panel,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: Palette.border, width: 0.8),
              ),
              child: Text(
                visible.length == 1
                    ? (viewerWidgetInfo(visible.first)?.name ?? visible.first)
                    : '${viewerWidgetInfo(visible.first)?.name ?? visible.first} +${visible.length - 1}',
                style: const TextStyle(fontSize: 11, color: Palette.muted),
              ),
            ),
          );
        }
      }
      if (chips.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.all(6),
        child: vertical
            ? Column(mainAxisAlignment: MainAxisAlignment.center, spacing: 6, children: chips)
            : Wrap(alignment: WrapAlignment.center, spacing: 6, runSpacing: 4, children: chips),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        barWidget('top', vertical: false),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              barWidget('left', vertical: true),
              Expanded(
                child: Center(
                  child: AspectRatio(
                    aspectRatio: 832 / 1216,
                    child: Container(
                      margin: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Palette.panel,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Palette.border),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.image_outlined, size: 36, color: Palette.faint),
                          SizedBox(height: 8),
                          Text(
                            tr.viewerPreview,
                            style: TextStyle(fontSize: 13, color: Palette.muted),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              barWidget('right', vertical: true),
            ],
          ),
        ),
        barWidget('bottom', vertical: false),
      ],
    );
  }

  Widget _historySample({required bool horizontal, VoidCallback? onCollapse}) {
    final thumbs = [
      for (var i = 0; i < 4; i++)
        Container(
          width: horizontal ? 64 : null,
          height: horizontal ? 86 : 86,
          decoration: BoxDecoration(
            color: i == 0 ? Palette.raised : Palette.inset,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: i == 0 ? Palette.accent : Palette.border),
          ),
          alignment: Alignment.center,
          child: Text('#${i + 1}', style: const TextStyle(fontSize: 11, color: Palette.muted)),
        ),
    ];
    if (horizontal) {
      return Container(
        color: Palette.panel,
        padding: const EdgeInsets.all(8),
        child: Row(spacing: 8, children: thumbs),
      );
    }
    return Container(
      color: Palette.panel,
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    tr.history,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              if (onCollapse != null)
                FlatIconButton(
                  icon: Icons.chevron_right,
                  iconSize: 18,
                  size: 26,
                  tooltip: tr.collapse,
                  onPressed: onCollapse,
                ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView.separated(
              itemCount: thumbs.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (_, i) => thumbs[i],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutView(
      key: ValueKey('preview-${widget.layout.id}-${widget.layout.columns.length}'),
      layout: widget.layout,
      settings: widget.previewSettings,
      onSettingsChanged: () {},
      buildElement: _element,
      summary: _summary,
      isVisible: _visible,
    );
  }
}

import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';

import '../../app/app_menu.dart';
import '../../app/palette.dart';
import '../../l10n/language.dart';
import 'ai_settings.dart';
import 'base_image_section.dart';
import 'canvas_editor.dart';
import 'character_section.dart';
import 'director_page.dart';
import 'generate_controller.dart';
import 'generate_page.dart';
import 'history_panel.dart';
import 'image_area.dart';
import 'inpaint_editor.dart';
import 'touch_preview.dart';
import 'prompt_box.dart';
import 'prompt_chunks_dialog.dart';
import 'reference_section.dart';
import 'widgets.dart';

enum _MobileOverlay { none, settings, history }

/// 手机布局。顶栏左侧为全局导航，右侧是重置输入和导演工具。
/// - 中间：图像区，底下是可拉起的「提示词 / 参考图 / 片段」面板
/// - 底部：「参数 | 生成 | 历史」固定栏；点参数和历史打开整页覆盖层
class MobileGenerateLayout extends StatefulWidget {
  const MobileGenerateLayout({
    super.key,
    required this.controller,
    required this.onGenerate,
    required this.onOpenSettings,
  });

  final GenerateController controller;
  final VoidCallback onGenerate;
  final VoidCallback onOpenSettings;

  @override
  State<MobileGenerateLayout> createState() => _MobileGenerateLayoutState();
}

class _MobileGenerateLayoutState extends State<MobileGenerateLayout> with TickerProviderStateMixin {
  static const _slideDuration = Duration(milliseconds: 220);
  static const _slideCurve = Cubic(0.22, 1, 0.36, 1);
  late final _slides = {
    _MobileOverlay.settings: AnimationController(vsync: this, duration: _slideDuration),
    _MobileOverlay.history: AnimationController(vsync: this, duration: _slideDuration),
  };

  bool _sheetOpen = false;
  int _sheetTab = 0; // 0: 提示词, 1: 参考图, 2: 片段
  double _sheetFraction = 0.6;
  _MobileOverlay _overlay = _MobileOverlay.none;
  bool _advancedOpen = false;
  bool _openingDirector = false;

  GenerateController get _c => widget.controller;

  @override
  void dispose() {
    for (final slide in _slides.values) {
      slide.dispose();
    }
    super.dispose();
  }

  void _setOverlay(_MobileOverlay next) {
    if (_overlay == next) return;
    if (_overlay == _MobileOverlay.history) _c.clearHistorySelection();
    final outgoing = _slides[_overlay];
    final incoming = _slides[next];
    _overlay = next;
    if (MediaQuery.disableAnimationsOf(context)) {
      outgoing?.value = 0;
      incoming?.value = 1;
    } else {
      // 两个面板各自从当前位置滑动，快速切换时也能直接折返。
      outgoing?.animateBack(0, curve: _slideCurve);
      incoming?.animateTo(1, curve: _slideCurve);
    }
  }

  void _toggleOverlay(_MobileOverlay target) {
    FocusScope.of(context).unfocus();
    setState(() => _setOverlay(_overlay == target ? _MobileOverlay.none : target));
  }

  void _openSheet([int tab = 0]) {
    setState(() {
      _setOverlay(_MobileOverlay.none);
      _sheetOpen = true;
      _sheetTab = tab;
    });
  }

  void _switchTab(int tab) {
    FocusScope.of(context).unfocus();
    setState(() => _sheetTab = tab);
  }

  void _closeSheet() {
    FocusScope.of(context).unfocus();
    if (_sheetOpen) setState(() => _sheetOpen = false);
  }

  void _showResult() {
    FocusScope.of(context).unfocus();
    if (_c.editingPositions) _c.setEditingPositions(false);
    setState(() {
      _setOverlay(_MobileOverlay.none);
      _sheetOpen = false;
    });
  }

  void _handleGenerate() {
    _showResult();
    widget.onGenerate();
  }

  bool get _hasPopup => _overlay != _MobileOverlay.none || _sheetOpen || _c.editingPositions;

  void _closePopup() {
    if (_overlay == _MobileOverlay.history && _c.historySelection.isNotEmpty) {
      _c.clearHistorySelection();
    } else if (_overlay != _MobileOverlay.none) {
      _toggleOverlay(_overlay);
    } else if (_sheetOpen) {
      _closeSheet();
    } else if (_c.editingPositions) {
      _c.setEditingPositions(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // 切到图库、设置时这一页还留着（只是不显示），这时返回键不归它管。
    final visible = TickerMode.valuesOf(context).enabled;
    final menuOpen = AppMenu.of(context)?.isOpen ?? false;
    return PopScope(
      canPop: !_hasPopup || !visible || menuOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && visible && !menuOpen) _closePopup();
      },
      child: _body(),
    );
  }

  Widget _body() {
    return LayoutBuilder(
      builder: (context, bounds) {
        // Scaffold 已经扣除了输入法高度。这里依据实际可用高度排版。
        final keyboard = MediaQuery.sizeOf(context).height - bounds.maxHeight > 100;
        final veryShort = bounds.maxHeight < 210;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _withOverlays(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!veryShort && !(_sheetOpen && (keyboard || bounds.maxHeight < 420)))
                      _topBar(),
                    Expanded(child: _workspace(keyboard)),
                  ],
                ),
              ),
            ),
            if (!veryShort || (!_sheetOpen && _overlay == _MobileOverlay.none)) _bottomBar(),
          ],
        );
      },
    );
  }

  Widget _withOverlays(Widget workspace) {
    // 每帧只移动面板，保留面板内容和底下的预览，滑出后再卸载面板。
    late final settings = _settingsPage();
    late final history = HistoryPanel(
      controller: _c,
      onCollapse: () => _toggleOverlay(_MobileOverlay.history),
      onSelected: _showResult,
    );
    return ClipRect(
      child: AnimatedBuilder(
        animation: Listenable.merge(_slides.values),
        builder: (context, _) {
          final covered = _slides.values.any((slide) => slide.isCompleted);
          return IgnorePointer(
            ignoring: _slides.values.any((slide) => slide.isAnimating),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Visibility(visible: !covered, maintainState: true, child: workspace),
                for (final MapEntry(key: panel, value: slide) in _slides.entries)
                  if (!slide.isDismissed)
                    FractionalTranslation(
                      key: ValueKey(panel),
                      translation: Offset(0, 1 - slide.value),
                      child: panel == _MobileOverlay.settings ? settings : history,
                    ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _workspace(bool keyboard) {
    return LayoutBuilder(
      builder: (context, box) {
        final height = box.maxHeight;
        final fill = keyboard || height < 320;
        final sideControls =
            !_sheetOpen &&
            !_c.editingPositions &&
            _c.selected != null &&
            box.maxWidth >= 600 &&
            height < 380;
        final bottomPrompt = !_sheetOpen && !_c.editingPositions && !sideControls;
        final sheetHeight = fill ? height : (height * _sheetFraction).clamp(220.0, height);
        return Stack(
          fit: StackFit.expand,
          children: [
            if ((!_sheetOpen || !fill) && height >= 110)
              Padding(
                padding: EdgeInsets.only(bottom: bottomPrompt ? 48 : 0),
                child: ImageArea(
                  controller: _c,
                  mobileToolbar: true,
                  landscapePrompt: sideControls ? _collapsedSheetBar() : null,
                  onBaseReady: _showBase,
                  onOpenSettings: widget.onOpenSettings,
                  empty: _sheetOpen && _c.baseImage == null ? const SizedBox.shrink() : _empty(),
                ),
              ),
            if (_sheetOpen) ...[
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _closeSheet,
                child: ColoredBox(color: Colors.black.withValues(alpha: 0.45)),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: sheetHeight,
                child: _expandedSheet(height),
              ),
            ] else if (bottomPrompt && height >= 48)
              Positioned(left: 0, right: 0, bottom: 0, child: _collapsedSheetBar()),
          ],
        );
      },
    );
  }

  // 只有明确设置或编辑了基础图才切换预览。返回、重置和切换页面都保留已选结果。
  void _showBase() {
    if (!mounted || _c.baseImage == null) return;
    _c.previewBaseImage();
    if (_sheetOpen) _closeSheet();
  }

  Widget _imageActions({bool includeGallery = false}) {
    final c = _c;
    final gallery = includeGallery ? AppMenu.of(context)?.pickFromGallery : null;
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 8,
      children: [
        TextButton.icon(
          onPressed: c.busy ? null : () => ImportImageCard.pick(context, c, onBaseReady: _showBase),
          icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
          label: Text(Platform.isAndroid ? tr.phonePhotos : tr.importImage),
        ),
        TextButton.icon(
          onPressed: c.busy
              ? null
              : () async {
                  if (await editInCanvas(context, c)) _showBase();
                },
          icon: const Icon(Icons.brush_outlined, size: 18),
          label: Text(tr.newCanvas),
        ),
        if (gallery != null)
          TextButton.icon(
            onPressed: c.busy
                ? null
                : () => gallery((path) {
                    if (mounted) {
                      ImportImageCard.pick(context, c, path: path, onBaseReady: _showBase);
                    }
                  }),
            icon: const Icon(Icons.photo_library_outlined, size: 18),
            label: Text(Platform.isAndroid ? tr.appGallery : tr.fromGallery),
          ),
      ],
    );
  }

  Widget _empty() {
    final c = _c;
    final base = c.baseImage;
    if (base != null) {
      return Column(
        children: [
          Expanded(
            child: TouchPreview(
              key: ObjectKey(base),
              child: Center(
                child: AspectRatio(
                  aspectRatio: base.width / base.height,
                  child: MaskedThumbnail(image: base, prefs: c.settings.maskPrefs),
                ),
              ),
            ),
          ),
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              TextButton.icon(
                icon: const Icon(Icons.photo_outlined, size: 18),
                label: Text(tr.baseSettings),
                onPressed: () => _openSheet(1),
              ),
              TextButton.icon(
                icon: const Icon(Icons.brush_outlined, size: 18),
                label: Text(base.hasMask ? tr.editMask : tr.inpaint),
                onPressed: c.busy ? null : () => openInpaintEditor(context, c),
              ),
            ],
          ),
        ],
      );
    }
    final connected = c.settings.isConnectionSet;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.auto_awesome_outlined, size: 36, color: Palette.faint),
            const SizedBox(height: 16),
            if (!connected)
              OutlinedButton.icon(
                onPressed: widget.onOpenSettings,
                icon: const Icon(Icons.link, size: 18),
                label: Text(tr.connectService),
              )
            else if (c.history.isNotEmpty)
              OutlinedButton.icon(
                onPressed: () => c.select(c.history.first),
                icon: const Icon(Icons.history, size: 18),
                label: Text(tr.recentImages),
              )
            else
              OutlinedButton.icon(
                onPressed: _openSheet,
                icon: const Icon(Icons.edit_note, size: 20),
                label: Text(tr.enterPrompt),
              ),
            const SizedBox(height: 8),
            _imageActions(),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmReset() async {
    FocusScope.of(context).unfocus();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr.resetInputsTitle),
        scrollable: true,
        content: Text(tr.resetInputsWarning),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr.cancel)),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr.reset, style: TextStyle(color: Palette.danger)),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) resetInputs(context, _c);
  }

  Future<void> _openDirector() async {
    if (_openingDirector) return;
    _openingDirector = true;
    FocusScope.of(context).unfocus();
    try {
      final c = _c;
      final showingImage = !c.viewingPins && !c.showingGeneration && !c.editingPositions;
      final entry = showingImage ? c.selected : null;
      final base = showingImage && entry == null ? c.baseImage : null;
      if (entry != null || base != null) {
        // 反复打开同一张图，复用上次的输入，避免列表里不断追加同一张大图。
        final index = c.directorInputs.indexWhere(
          (input) => entry != null ? input.source == entry : identical(input.bytes, base!.bytes),
        );
        if (index >= 0) {
          c.selectDirectorInput(index);
        } else if (entry != null) {
          if (!await c.sendToDirector(entry)) return;
        } else if (!await c.addDirectorInput(
          base!.bytes,
          name: tr.baseFilename,
          source: base.source,
        )) {
          return;
        }
      }
      if (!mounted ||
          !(ModalRoute.of(context)?.isCurrent ?? true) ||
          !TickerMode.valuesOf(context).enabled) {
        return;
      }
      await openDirectorPage(context, c, onOpenSettings: widget.onOpenSettings);
    } finally {
      _openingDirector = false;
    }
  }

  Widget _topBar() {
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: const BoxDecoration(
        color: Palette.panel,
        border: Border(bottom: BorderSide(color: Palette.border, width: 0.8)),
      ),
      child: NavigationToolbar(
        middleSpacing: 4,
        leading: AppMenuButton.maybe(context, size: 44),
        middle: AnlasPill(controller: _c, onOpenSettings: widget.onOpenSettings),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            FlatIconButton(
              icon: Icons.restart_alt,
              tooltip: tr.resetInputs,
              size: 44,
              iconSize: 22,
              onPressed: _confirmReset,
            ),
            const SizedBox(width: 2),
            FlatIconButton(
              icon: Icons.auto_fix_high,
              tooltip: tr.directorTools,
              size: 44,
              iconSize: 21,
              onPressed: _openDirector,
            ),
          ],
        ),
      ),
    );
  }

  Widget _collapsedSheetBar() {
    final prompt = _c.params.prompt.trim();
    return GestureDetector(
      key: const ValueKey('mobile-prompt-bar'),
      onTap: _openSheet,
      onVerticalDragEnd: (details) {
        if ((details.primaryVelocity ?? 0) < -120) _openSheet();
      },
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: const BoxDecoration(
          color: Palette.panel,
          borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
          border: Border(top: BorderSide(color: Palette.border, width: 0.8)),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 34,
              height: 3.5,
              margin: const EdgeInsets.only(bottom: 6),
              decoration: BoxDecoration(
                color: Palette.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    prompt.isEmpty ? tr.tapToPrompt : prompt,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: prompt.isEmpty ? Palette.muted : Palette.text,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                const Icon(Icons.keyboard_arrow_up, size: 18, color: Palette.muted),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _expandedSheet(double maxHeight) {
    Widget tabButton(int i, String label) {
      final active = _sheetTab == i;
      return Expanded(
        child: InkWell(
          onTap: () => _switchTab(i),
          child: Container(
            height: 44,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: active ? Palette.accent : Colors.transparent, width: 2),
              ),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: active ? Palette.text : Palette.muted,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      color: Palette.panel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
        side: BorderSide(color: Palette.border, width: 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (maxHeight >= 180)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _closeSheet,
              onVerticalDragUpdate: (d) {
                if (maxHeight <= 0) return;
                setState(() {
                  _sheetFraction = (_sheetFraction - d.delta.dy / maxHeight).clamp(0.35, 0.92);
                });
              },
              onVerticalDragEnd: (d) {
                if ((d.primaryVelocity ?? 0) > 260 || _sheetFraction < 0.38) {
                  _closeSheet();
                }
              },
              child: Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 2),
                child: Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Palette.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
            ),
          if (maxHeight >= 80)
            Container(
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: Palette.border, width: 0.8)),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                children: [
                  const SizedBox(width: 40),
                  tabButton(0, tr.prompt),
                  tabButton(1, tr.references),
                  tabButton(2, tr.snippets),
                  FlatIconButton(
                    size: 40,
                    icon: Icons.keyboard_arrow_down,
                    tooltip: tr.collapsePanel,
                    onPressed: _closeSheet,
                  ),
                ],
              ),
            ),
          Expanded(child: _sheetBody()),
        ],
      ),
    );
  }

  Widget _sheetBody() {
    final c = _c;
    final p = c.params;
    // 切到片段时保留输入框和光标，插入片段后仍回到原来的输入位置。
    return IndexedStack(
      index: _sheetTab,
      sizing: StackFit.expand,
      children: [
        ListView(
          key: const PageStorageKey('mobile-prompts'),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
          children: [
            PromptBox(key: ValueKey('mobile-prompt-${c.paramsVersion}'), controller: c),
            if (p.model.hasCharacters) ...[
              const SizedBox(height: 12),
              CharacterSection(controller: c, onStartPositioning: _closeSheet),
            ],
          ],
        ),
        ListView(
          key: const PageStorageKey('mobile-references'),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
          children: [
            BaseImageCard(
              controller: c,
              onBaseReady: _showBase,
              mobileActions: _imageActions(includeGallery: true),
            ),
            if (p.model.hasVibes || c.vibes.isNotEmpty) ...[
              const SizedBox(height: 8),
              VibeCard(controller: c),
            ],
            if (p.model.hasPreciseReference || c.preciseRefs.isNotEmpty) ...[
              const SizedBox(height: 8),
              PreciseCard(controller: c),
            ],
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          child: PromptChunksView(controller: c, showTabs: false, onInserted: () => _switchTab(0)),
        ),
      ],
    );
  }

  /// 手机端生成参数：模型、图片设置、AI 设置、高级设置。
  Widget _settingsPage() {
    final c = _c;
    final percent = c.freeUsagePercent;
    return Material(
      color: Palette.background,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 52,
            padding: const EdgeInsets.only(left: 16, right: 6),
            decoration: const BoxDecoration(
              color: Palette.panel,
              border: Border(bottom: BorderSide(color: Palette.border, width: 0.8)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    tr.generationParameters,
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                ),
                AiSettingsResetButton(controller: c),
                FlatIconButton(
                  icon: Icons.close,
                  tooltip: tr.closeParameters,
                  size: 44,
                  onPressed: _closePopup,
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 20),
              children: [
                ModelModeRow(controller: c),
                const SizedBox(height: 16),
                SectionLabel(tr.imageSettings),
                ImageSettingsSection(controller: c),
                const SizedBox(height: 16),
                SectionLabel(tr.aiSettings),
                StepsSetting(controller: c),
                const SizedBox(height: 14),
                GuidanceSetting(controller: c),
                const SizedBox(height: 14),
                if (MediaQuery.sizeOf(context).width >= 360 &&
                    MediaQuery.textScalerOf(context).scale(14) <= 16)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SeedSetting(controller: c, compact: true),
                      const SizedBox(width: 12),
                      Expanded(child: SamplerSetting(controller: c, compact: true)),
                    ],
                  )
                else ...[
                  SeedSetting(controller: c),
                  const SizedBox(height: 10),
                  SamplerSetting(controller: c),
                ],
                const SizedBox(height: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: () => setState(() => _advancedOpen = !_advancedOpen),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            tr.advancedSettings,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          _advancedOpen ? Icons.keyboard_arrow_down : Icons.chevron_right,
                          size: 20,
                        ),
                      ],
                    ),
                  ),
                ),
                if (_advancedOpen) ...[
                  const SizedBox(height: 4),
                  CfgRescaleSetting(controller: c),
                  if (NoiseScheduleSetting.visible(c)) ...[
                    const SizedBox(height: 12),
                    NoiseScheduleSetting(controller: c),
                  ],
                  if (LegacyUcSetting.visible(c)) ...[
                    const SizedBox(height: 10),
                    LegacyUcSetting(controller: c),
                  ],
                ],
                if (percent != null) ...[
                  const SizedBox(height: 16),
                  StaminaBar(
                    percent: percent,
                    purchasedPercent: c.account!.purchasedPercent,
                    mediumOnly: c.account!.v5MediumOnly,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    final c = _c;
    return Container(
      height: 62,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: const BoxDecoration(
        color: Palette.panel,
        border: Border(top: BorderSide(color: Palette.border, width: 0.8)),
      ),
      child: Row(
        children: [
          _BottomNavButton(
            icon: Icons.tune,
            label: tr.parameters,
            active: _overlay == _MobileOverlay.settings,
            onTap: () => _toggleOverlay(_MobileOverlay.settings),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: GenerateButton(controller: c, onGenerate: _handleGenerate),
          ),
          const SizedBox(width: 6),
          _BottomNavButton(
            icon: Icons.history,
            label: tr.history,
            badge: c.history.isNotEmpty ? c.history.length : null,
            active: _overlay == _MobileOverlay.history,
            onTap: () => _toggleOverlay(_MobileOverlay.history),
          ),
        ],
      ),
    );
  }
}

class _BottomNavButton extends StatelessWidget {
  const _BottomNavButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.badge,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final int? badge;

  @override
  Widget build(BuildContext context) {
    final color = active ? Palette.accent : Palette.text;
    return Tooltip(
      message: label,
      child: Material(
        color: active ? Palette.raised : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icon, size: 19, color: color),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                          color: color,
                        ),
                      ),
                    ),
                  ],
                ),
                if (badge != null)
                  Positioned(
                    right: 4,
                    top: 2,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0.5),
                      decoration: BoxDecoration(
                        color: Palette.accent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        badge! > 99 ? '99+' : '$badge',
                        style: const TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          color: Palette.background,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

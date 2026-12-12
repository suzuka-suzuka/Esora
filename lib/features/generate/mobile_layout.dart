import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import 'ai_settings.dart';
import 'base_image_section.dart';
import 'character_section.dart';
import 'generate_controller.dart';
import 'generate_page.dart';
import 'history_panel.dart';
import 'image_area.dart';
import 'prompt_box.dart';
import 'prompt_chunks_dialog.dart';
import 'reference_section.dart';
import 'widgets.dart';

enum _MobileOverlay { none, settings, history }

/// 窄屏（<760）手机布局，照官网结构：
/// - 顶栏：图标（取消选中）、点数 / 重置、导演工具、提示词片段
/// - 中间：图像区，底下是可拉起的「提示词 / 参考图 / 片段」面板
/// - 底部：「设置 | 生成 | 历史」固定栏；点设置和历史打开整页覆盖层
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

class _MobileGenerateLayoutState extends State<MobileGenerateLayout> {
  bool _sheetOpen = false;
  int _sheetTab = 0; // 0: 提示词, 1: 参考图, 2: 片段
  double _sheetFraction = 0.6;
  _MobileOverlay _overlay = _MobileOverlay.none;
  bool _advancedOpen = false;

  GenerateController get _c => widget.controller;

  void _toggleOverlay(_MobileOverlay target) {
    setState(() {
      if (_overlay == target) {
        _overlay = _MobileOverlay.none;
      } else {
        _overlay = target;
        _sheetOpen = false;
      }
    });
  }

  void _openSheet([int? tab]) {
    setState(() {
      _overlay = _MobileOverlay.none;
      _sheetOpen = true;
      if (tab != null) _sheetTab = tab;
    });
  }

  void _closeSheet() {
    if (_sheetOpen) setState(() => _sheetOpen = false);
  }

  void _handleGenerate() {
    if (_overlay != _MobileOverlay.none || _sheetOpen) {
      setState(() {
        _overlay = _MobileOverlay.none;
        _sheetOpen = false;
      });
    }
    widget.onGenerate();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _topBar(),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) => Stack(
                        children: [
                          Positioned.fill(
                            child: Padding(
                              padding: EdgeInsets.only(bottom: _sheetOpen ? 0 : 48),
                              child: ImageArea(controller: c),
                            ),
                          ),
                          if (_sheetOpen) ...[
                            Positioned.fill(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: _closeSheet,
                                child: ColoredBox(color: Colors.black.withValues(alpha: 0.45)),
                              ),
                            ),
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              height: (constraints.maxHeight * _sheetFraction).clamp(
                                220.0,
                                constraints.maxHeight,
                              ),
                              child: _expandedSheet(constraints.maxHeight),
                            ),
                          ] else
                            Positioned(left: 0, right: 0, bottom: 0, child: _collapsedSheetBar()),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              if (_overlay == _MobileOverlay.settings) Positioned.fill(child: _settingsPage()),
              if (_overlay == _MobileOverlay.history)
                Positioned.fill(
                  child: ColoredBox(
                    color: Palette.panel,
                    child: HistoryPanel(
                      controller: c,
                      onCollapse: () => setState(() => _overlay = _MobileOverlay.none),
                    ),
                  ),
                ),
            ],
          ),
        ),
        _bottomBar(),
      ],
    );
  }

  Widget _topBar() {
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: const BoxDecoration(
        color: Palette.panel,
        border: Border(bottom: BorderSide(color: Palette.border, width: 0.8)),
      ),
      child: Row(
        children: [
          NavBackButton(controller: _c),
          const SizedBox(width: 6),
          AnlasPill(controller: _c, onOpenSettings: widget.onOpenSettings),
          const Spacer(),
          ResetInputsButton(controller: _c),
          const SizedBox(width: 6),
          NavToolButtons(controller: _c, onOpenSettings: widget.onOpenSettings),
        ],
      ),
    );
  }

  Widget _collapsedSheetBar() {
    final prompt = _c.params.prompt.trim();
    return GestureDetector(
      key: const ValueKey('mobile-prompt-bar'),
      onTap: () => _openSheet(0),
      onVerticalDragEnd: (details) {
        if ((details.primaryVelocity ?? 0) < -120) _openSheet(0);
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
                    prompt.isEmpty ? '点击输入提示词…' : prompt,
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
      return InkWell(
        onTap: () => setState(() => _sheetTab = i),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: active ? Palette.accent : Colors.transparent, width: 2),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: active ? Palette.text : Palette.muted,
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
          Container(
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: Palette.border, width: 0.8)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              children: [
                tabButton(0, '提示词'),
                tabButton(1, '参考图'),
                tabButton(2, '片段'),
                const Spacer(),
                FlatIconButton(
                  icon: Icons.keyboard_arrow_down,
                  tooltip: '收起面板',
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
    return switch (_sheetTab) {
      0 => ListView(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
        children: [
          PromptBox(key: ValueKey('mobile-prompt-${c.paramsVersion}'), controller: c),
          if (p.model.hasCharacters) ...[
            const SizedBox(height: 12),
            CharacterSection(controller: c),
          ],
        ],
      ),
      1 => ListView(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
        children: [
          BaseImageCard(controller: c),
          if (p.model.hasVibes || c.vibes.isNotEmpty) ...[
            const SizedBox(height: 8),
            VibeCard(controller: c),
          ],
          if (p.model.hasPreciseReference || c.preciseRefs.isNotEmpty) ...[
            const SizedBox(height: 8),
            PreciseCard(controller: c),
          ],
          const SizedBox(height: 8),
          ImportImageCard(controller: c),
        ],
      ),
      _ => Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        child: PromptChunksView(
          controller: c,
          showTabs: false,
          onInserted: () => setState(() => _sheetTab = 0),
        ),
      ),
    };
  }

  /// 官网手机端「设置」整页：模型、图片设置、AI 设置、高级设置。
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
                const Text('设置', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                const Spacer(),
                AiSettingsResetButton(controller: c),
                FlatIconButton(
                  icon: Icons.close,
                  tooltip: '关闭设置',
                  onPressed: () => setState(() => _overlay = _MobileOverlay.none),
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
                const SectionLabel('图片设置'),
                ImageSettingsSection(controller: c),
                const SizedBox(height: 16),
                const SectionLabel('AI 设置'),
                StepsSetting(controller: c),
                const SizedBox(height: 14),
                GuidanceSetting(controller: c),
                const SizedBox(height: 14),
                SeedSetting(controller: c),
                const SizedBox(height: 10),
                SamplerSetting(controller: c),
                const SizedBox(height: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: () => setState(() => _advancedOpen = !_advancedOpen),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        const Text(
                          '高级设置',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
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
                if (percent != null) ...[const SizedBox(height: 16), StaminaBar(percent: percent)],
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
      height: 58,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: const BoxDecoration(
        color: Palette.panel,
        border: Border(top: BorderSide(color: Palette.border, width: 0.8)),
      ),
      child: Row(
        children: [
          _BottomNavButton(
            icon: Icons.tune,
            label: '设置',
            active: _overlay == _MobileOverlay.settings,
            onTap: () => _toggleOverlay(_MobileOverlay.settings),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: GenerateButton(controller: c, onGenerate: _handleGenerate),
          ),
          const SizedBox(width: 10),
          _BottomNavButton(
            icon: Icons.history,
            label: '历史',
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
            width: 50,
            height: 42,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icon, size: 19, color: color),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                        color: color,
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

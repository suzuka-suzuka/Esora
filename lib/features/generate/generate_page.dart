import 'dart:async';
import 'dart:io' show FileSystemException;
import 'dart:ui' show AppExitResponse;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/cost.dart' show tooLongMessage;
import '../../api/generation.dart';
import '../../app/esora_logo.dart';
import '../../app/palette.dart';
import '../../app/phone_layout.dart';
import '../../core/image_store.dart';
import '../../core/settings.dart';
import '../../core/touch.dart';
import '../../core/vibe_cache.dart';
import '../../core/vibe_store.dart';

import 'package:file_selector/file_selector.dart';

import '../../l10n/language.dart';
import '../settings/settings_page.dart';
import 'ai_settings.dart';
import 'base_image_section.dart';
import 'character_section.dart';
import 'director_page.dart';
import 'generate_controller.dart';
import 'history_panel.dart';
import 'image_area.dart';
import 'import_flow.dart';
import 'layout/layout_view.dart';
import 'layout/page_layout.dart';
import 'mobile_layout.dart';
import 'prompt_box.dart';
import 'prompt_chunks_dialog.dart';
import 'reference_section.dart';
import 'widgets.dart';

/// 生图页，布局照官网：左栏参数（底部固定生成按钮），中间大图，右边历史。
class GeneratePage extends StatefulWidget {
  const GeneratePage({
    super.key,
    required this.settings,
    required this.settingsStore,
    required this.imageStore,
    this.clientFactory = defaultClientFactory,
    this.vibeCache,
    this.vibeStore,
    this.historyStore,
    this.controller,
    this.active = true,
    this.onOpenSettings,
  });

  final AppSettings settings;
  final SettingsStore settingsStore;
  final ImageStore imageStore;
  final ClientFactory clientFactory;
  final VibeCache? vibeCache;
  final VibeStore? vibeStore;
  final HistoryStore? historyStore;

  /// 应用外壳和测试从外面传入；不传就自己建一个。
  final GenerateController? controller;

  /// 导航栏切到别的页面时为 false：这时不接拖进来的文件、不管 Ctrl+V / Ctrl+S。
  final bool active;

  /// 去设置页（应用外壳切到设置）。不传时自己打开一个设置页。
  final VoidCallback? onOpenSettings;

  @override
  State<GeneratePage> createState() => _GeneratePageState();
}

class _GeneratePageState extends State<GeneratePage> {
  late final _controller =
      widget.controller ??
      GenerateController(
        settings: widget.settings,
        settingsStore: widget.settingsStore,
        imageStore: widget.imageStore,
        clientFactory: widget.clientFactory,
        vibeCache: widget.vibeCache,
        vibeStore: widget.vibeStore,
        historyStore: widget.historyStore,
      );

  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    // 从欢迎页进入时已经查过一次余额。
    if (_controller.account == null) _controller.refreshAccount();
    _controller.warmUpTags();
    _messages = _controller.messages.listen((text) {
      if (mounted) showMessage(context, text);
    });
    HardwareKeyboard.instance.addHandler(_onKey);
    _lifecycle = AppLifecycleListener(onExitRequested: _beforeExit);
  }

  late final StreamSubscription<String> _messages;

  late final AppLifecycleListener _lifecycle;

  /// 关窗口时先把还没存的设置和历史存完再退出（最多等两秒）。
  Future<AppExitResponse> _beforeExit() async {
    try {
      await _controller.flush().timeout(const Duration(seconds: 2));
    } catch (_) {
      // 超时或者存不上也照样关。
    }
    return AppExitResponse.exit;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    HardwareKeyboard.instance.removeHandler(_onKey);
    _messages.cancel();
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  bool get _isCurrent => mounted && widget.active && (ModalRoute.of(context)?.isCurrent ?? true);

  /// 焦点不在输入框里时，Ctrl+V 粘贴图片。
  bool _onKey(KeyEvent event) {
    // 官网 Ctrl+S 下载当前的图；我们是另存为。
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.keyS &&
        HardwareKeyboard.instance.isControlPressed &&
        _isCurrent &&
        _controller.selected != null) {
      saveEntryAs(context, _controller.selected!, _controller);
      return true;
    }
    if (!isPasteKey(event) || !_isCurrent || focusInTextField() || _controller.busy) {
      return false;
    }
    pasteFromClipboard(context, _controller);
    return true;
  }

  Future<void> _onDrop(DropDoneDetails details) async {
    setState(() => _dragging = false);
    // 画布、重绘编辑器开着时拖进来的图归它们管。
    if (!_isCurrent) return;
    if (_controller.busy || details.files.isEmpty) return;
    await handleDroppedFiles(context, _controller, details.files);
  }

  Future<void> _openSettings() async {
    final open = widget.onOpenSettings;
    if (open != null) return open();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(tr.settings)),
          body: SettingsPage(
            settings: widget.settings,
            imageStore: widget.imageStore,
            onChanged: _controller.settingsChanged,
            clientFactory: widget.clientFactory,
          ),
        ),
      ),
    );
    _controller.settingsChanged();
    await _controller.refreshAccount();
  }

  Future<void> _generate() async {
    if (_controller.busy) return;
    if (!widget.settings.isConnectionSet) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr.enterConnection)));
      await _openSettings();
      return;
    }
    await _controller.generateBatches();
  }

  PageLayout? _cachedLayout;
  Object? _cachedLayoutKey;

  /// 设置里选的布局；自定义布局有问题时退回布局 A。
  PageLayout _layout() {
    final s = widget.settings;
    final key = (s.imageLayoutPresetId, s.imageCustomLayout);
    final cached = _cachedLayout;
    if (cached != null && _cachedLayoutKey == key) return cached;
    PageLayout? layout;
    if (s.imageLayoutPresetId == 'custom' && s.imageCustomLayout != null) {
      final custom = PageLayout.fromJson(s.imageCustomLayout!);
      if (validateLayout(custom).isEmpty) layout = custom;
    }
    layout ??= builtInLayout(s.imageLayoutPresetId);
    _cachedLayout = layout;
    _cachedLayoutKey = key;
    return layout;
  }

  /// 元素现在显示不显示（和 [_element] 返回空的条件一致）。
  bool _elementVisible(String id) {
    final c = _controller;
    final p = c.params;
    return switch (id) {
      'legacy-notice' || 'dev-tools' => false,
      'characters' => p.model.hasCharacters,
      'vibe-transfer' => p.model.hasVibes || c.vibes.isNotEmpty,
      'character-references' => p.model.hasPreciseReference || c.preciseRefs.isNotEmpty,
      'noise-schedule' => NoiseScheduleSetting.visible(c),
      'legacy-uc' => LegacyUcSetting.visible(c),
      'banner-stack' => c.freeUsagePercent != null,
      _ => true,
    };
  }

  /// 布局里一个元素对应的界面。
  Widget? _element(BuildContext context, PageLayout layout, LayoutElement e, ElementSlot slot) {
    final c = _controller;
    final p = c.params;
    switch (e.id) {
      case 'nav-back':
        return NavBackButton(controller: c);
      case 'reset-inputs':
        return ResetInputsButton(controller: c);
      case 'anlas-balance':
        return AnlasPill(controller: c, onOpenSettings: _openSettings);
      case 'nav-menu':
        return NavToolButtons(controller: c, onOpenSettings: _openSettings);
      case 'model':
        return Align(
          alignment: Alignment.centerLeft,
          child: LabeledBox(
            label: context.l10n.model,
            child: ModelPicker(value: p.model, onSelected: c.switchModel),
          ),
        );
      case 'model-mode-row':
        return ModelModeRow(controller: c);
      case 'panel-collapse':
        final collapse = slot.onCollapsePanel;
        if (collapse == null) return null;
        return SquareButton(
          icon: Icons.keyboard_double_arrow_left,
          tooltip: context.l10n.collapsePanel,
          onPressed: collapse,
        );
      case 'prompt':
        // 布局里的选项：行数、填满、负面提示词不能拆开（官网的 prompt 元素选项）。
        final o = e.options;
        final fill = o['fill'] == true && slot.fill;
        final box = PromptBox(
          key: ValueKey('prompt-${c.paramsVersion}'),
          controller: c,
          minLines: (o['minLines'] as num?)?.toInt(),
          maxLines: (o['maxLines'] as num?)?.toInt(),
          fill: fill,
          disableUcDetach: o['disableUcDetach'] == true,
        );
        return slot.fill && !fill ? SingleChildScrollView(child: box) : box;
      case 'import-image':
        return ImportImageCard(controller: c);
      case 'input-image':
        return BaseImageCard(controller: c);
      case 'characters':
        return p.model.hasCharacters ? CharacterSection(controller: c) : null;
      case 'vibe-transfer':
        // 和官网一样只显示当前模型能用的；已经加了图的照样显示，好提示这次不会发送。
        return p.model.hasVibes || c.vibes.isNotEmpty ? VibeCard(controller: c) : null;
      case 'character-references':
        return p.model.hasPreciseReference || c.preciseRefs.isNotEmpty
            ? PreciseCard(controller: c)
            : null;
      case 'resolution':
        return ResolutionSetting(controller: c);
      case 'image-count':
        return ImageCountSetting(controller: c);
      case 'steps':
        return StepsSetting(controller: c);
      case 'guidance':
        return GuidanceSetting(controller: c);
      case 'seed':
        return SeedSetting(controller: c, compact: slot.inRow);
      case 'sampler':
        return SamplerSetting(controller: c, compact: slot.inRow);
      case 'cfg-rescale':
        return CfgRescaleSetting(controller: c);
      case 'noise-schedule':
        return NoiseScheduleSetting.visible(c) ? NoiseScheduleSetting(controller: c) : null;
      case 'legacy-uc':
        return LegacyUcSetting.visible(c) ? LegacyUcSetting(controller: c) : null;
      case 'ai-settings-reset':
        return AiSettingsResetButton(controller: c);
      case 'banner-stack':
        final percent = c.freeUsagePercent;
        return percent == null
            ? null
            : StaminaBar(
                percent: percent,
                purchasedPercent: c.account!.purchasedPercent,
                mediumOnly: c.account!.v5MediumOnly,
              );
      case 'generate':
        return GenerateButton(controller: c, onGenerate: _generate);
      case 'results-viewer':
        return ImageArea(controller: c, bars: barsOf(layout), onOpenSettings: _openSettings);
      case 'history':
        final orientation = e.options['orientation'] as String? ?? 'auto';
        return HistoryPanel(
          controller: c,
          horizontal: orientation == 'horizontal' || (orientation == 'auto' && slot.inRow),
          onCollapse: slot.onCollapsePanel,
        );
      default:
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.enter, control: true): _generate},
      child: ListenableBuilder(
        listenable: _controller,
        builder: (context, _) {
          return Scaffold(
            backgroundColor: Palette.background,
            body: DropTarget(
              enable: _isCurrent,
              onDragEntered: (_) => setState(() => _dragging = true),
              onDragExited: (_) => setState(() => _dragging = false),
              onDragDone: _onDrop,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: LayoutBuilder(
                      builder: (context, constraints) => _body(constraints.maxWidth),
                    ),
                  ),
                  if (_dragging) const Positioned.fill(child: _DropHint()),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _body(double width) {
    if (!usePhoneWorkspace(MediaQuery.sizeOf(context), width)) {
      final layout = _layout();
      return LayoutView(
        key: ValueKey(layout.id),
        layout: layout,
        settings: widget.settings,
        onSettingsChanged: _controller.settingsChanged,
        buildElement: (context, e, slot) => _element(context, layout, e, slot),
        summary: (id) => aiSettingSummary(id, _controller),
        isVisible: _elementVisible,
      );
    }
    return MobileGenerateLayout(
      controller: _controller,
      onGenerate: _generate,
      onOpenSettings: _openSettings,
    );
  }
}

/// 布局元素「返回按钮」：官网左上角的标志，点了取消选中当前的图。我们放白色的程序图标。
class NavBackButton extends StatelessWidget {
  const NavBackButton({super.key, required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: context.l10n.deselectImage,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: controller.deselect,
        child: const Padding(padding: EdgeInsets.all(6), child: EsoraLogo()),
      ),
    );
  }
}

/// 布局元素「重置按钮」：一键清空正面和负面提示词、全部角色、图生图的基础图、Vibe 和精准参考。
/// 清完底部提示条上能撤销，免得误点。
class ResetInputsButton extends StatelessWidget {
  const ResetInputsButton({super.key, required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    return SquareButton(
      icon: Icons.delete_sweep_outlined,
      tooltip: context.l10n.resetInputsHint,
      onPressed: () => resetInputs(context, controller),
    );
  }
}

/// 点了「重置」：清空，再弹一条能撤销的提示。本来就是空的什么也不做。
void resetInputs(BuildContext context, GenerateController c) {
  final cleared = c.clearInputs();
  if (cleared == null) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(context.l10n.inputsCleared),
        duration: const Duration(seconds: 5),
        persist: false,
        action: SnackBarAction(label: context.l10n.undo, onPressed: () => c.restoreInputs(cleared)),
      ),
    );
}

/// 布局元素「菜单」（官网的 nav-menu）：我们只有导演工具和提示词片段两个入口，直接放两个按钮。
/// 设置在左边导航栏，图片文件夹在图片下面的「在文件夹中显示」。
class NavToolButtons extends StatelessWidget {
  const NavToolButtons({super.key, required this.controller, required this.onOpenSettings});

  final GenerateController controller;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SquareButton(
          icon: Icons.auto_fix_high,
          tooltip: context.l10n.directorTools,
          onPressed: () => openDirectorPage(context, controller, onOpenSettings: onOpenSettings),
        ),
        const SizedBox(width: 6),
        SquareButton(
          icon: Icons.crop_free,
          tooltip: context.l10n.promptChunks,
          onPressed: () => showPromptChunksDialog(context, controller),
        ),
      ],
    );
  }
}

/// 右上角的点数框。余额在启动、生成和用完工具后自动刷新；没连接时点了去设置。
class AnlasPill extends StatelessWidget {
  const AnlasPill({super.key, required this.controller, required this.onOpenSettings});

  final GenerateController controller;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final connected = controller.settings.isConnectionSet;
    final account = controller.account;

    final Widget amount;
    if (!connected) {
      amount = Text(
        context.l10n.disconnected,
        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Palette.muted),
      );
    } else if (controller.keyRejected) {
      amount = Text(
        context.l10n.invalidKey,
        style: const TextStyle(fontSize: 13, color: Palette.danger),
      );
    } else if (account == null) {
      amount = const Text('—', style: TextStyle(fontSize: 15, color: Palette.muted));
    } else {
      amount = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            account.tierName,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Palette.muted),
          ),
          const SizedBox(width: 8),
          AnlasAmount('${account.anlas}', color: Palette.text, size: 16),
        ],
      );
    }

    return Material(
      color: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: Palette.border, width: 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: connected && account != null ? null : onOpenSettings,
        child: SizedBox(
          height: 40,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: FittedBox(fit: BoxFit.scaleDown, child: amount),
          ),
        ),
      ),
    );
  }
}

/// 「模型 [V5 Curated ⌄]」「模式 [✲ 动漫]」，V5 Full 再多一行「档位 [节省 | 标准]」。
class ModelModeRow extends StatelessWidget {
  const ModelModeRow({super.key, required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    final p = controller.params;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        LabeledBox(
          label: context.l10n.model,
          child: ModelPicker(value: p.model, onSelected: controller.switchModel),
        ),
        // V3 没有模式：Anime 和 Furry 是两个模型。
        if (p.model.hasModeToggle)
          LabeledBox(
            label: context.l10n.mode,
            child: _ModeButton(
              mode: p.mode,
              onPressed: () => controller.update(
                (p) => p.mode = p.mode == PromptMode.anime ? PromptMode.furry : PromptMode.anime,
              ),
            ),
          ),
        if (p.model.hasEffort)
          Tooltip(
            message: p.highEffortOnly
                ? context.l10n.preciseBlocksEconomy
                : context.l10n.economyHint,
            child: LabeledBox(
              label: context.l10n.effort,
              child: MiniSegmented<Effort>(
                values: const [Effort.medium, Effort.high],
                selected: p.isMedium ? Effort.medium : Effort.high,
                label: (e) => e.label,
                enabled: (e) => e == Effort.high || !p.highEffortOnly,
                onChanged: (e) => controller.update((p) => p.effort = e),
              ),
            ),
          ),
      ],
    );
  }
}

/// 模式只有两种，和官网一样点一下就换。
class _ModeButton extends StatelessWidget {
  const _ModeButton({required this.mode, required this.onPressed});

  final PromptMode mode;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final other = mode == PromptMode.anime ? PromptMode.furry : PromptMode.anime;
    return Tooltip(
      message: context.l10n.switchMode(mode.label, other.label),
      child: Material(
        color: Palette.raised,
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: onPressed,
          child: SizedBox(
            height: 28,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(mode == PromptMode.anime ? Icons.auto_awesome : Icons.pets, size: 14),
                  const SizedBox(width: 6),
                  Text(
                    mode.label,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 官网的模型下拉菜单：分「新」「旧版」两组。
class ModelPicker extends StatelessWidget {
  const ModelPicker({super.key, required this.value, required this.onSelected});

  final ImageModel value;
  final ValueChanged<ImageModel> onSelected;

  @override
  Widget build(BuildContext context) {
    PopupMenuItem<ImageModel> item(ImageModel m) {
      final selected = m == value;
      final color = selected ? Palette.accent : Palette.text;
      return PopupMenuItem(
        value: m,
        height: 0,
        padding: EdgeInsets.zero,
        child: Container(
          width: double.infinity,
          color: selected ? Palette.background : null,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(
            m.fullName,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: color),
          ),
        ),
      );
    }

    final models = ImageModel.values;
    return PopupMenuButton<ImageModel>(
      tooltip: '',
      initialValue: value,
      onSelected: onSelected,
      position: PopupMenuPosition.under,
      color: Palette.panel,
      constraints: const BoxConstraints.tightFor(width: 300),
      menuPadding: const EdgeInsets.symmetric(vertical: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(4),
        side: const BorderSide(color: Color(0x993B406D)),
      ),
      itemBuilder: (_) => [
        _MenuGroup(context.l10n.newBadge),
        for (final m in models.where((m) => m.isV5)) item(m),
        _MenuGroup(context.l10n.legacy),
        for (final m in models.where((m) => !m.isV5)) item(m),
      ],
      child: Container(
        height: 28,
        padding: const EdgeInsets.only(left: 10, right: 4),
        decoration: BoxDecoration(color: Palette.raised, borderRadius: BorderRadius.circular(4)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(value.label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            const SizedBox(width: 2),
            const Icon(Icons.keyboard_arrow_down, size: 20),
          ],
        ),
      ),
    );
  }
}

/// 下拉菜单里的分组标题，不能点。
class _MenuGroup extends PopupMenuEntry<ImageModel> {
  const _MenuGroup(this.title);

  final String title;

  @override
  double get height => 26;

  @override
  bool represents(ImageModel? value) => false;

  @override
  State<_MenuGroup> createState() => _MenuGroupState();
}

class _MenuGroupState extends State<_MenuGroup> {
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Text(
        widget.title,
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: Palette.faint),
      ),
    );
  }
}

class StaminaBar extends StatelessWidget {
  const StaminaBar({
    super.key,
    required this.percent,
    this.purchasedPercent = 0,
    this.mediumOnly = false,
  });

  final double percent;
  final double purchasedPercent;
  final bool mediumOnly;

  @override
  Widget build(BuildContext context) {
    final value = percent.clamp(0, 100).toDouble();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 2,
          children: [
            Text(
              context.l10n.opusRemaining(value.round()),
              style: const TextStyle(fontSize: 13, color: Palette.muted),
            ),
            if (mediumOnly || purchasedPercent > 0)
              Text(
                mediumOnly ? 'Medium × 1' : context.l10n.extraUsage(purchasedPercent.ceil()),
                style: const TextStyle(fontSize: 13, color: Palette.accent),
              ),
          ],
        ),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: value / 100,
            minHeight: 4,
            backgroundColor: Palette.inset,
            color: Palette.accent,
          ),
        ),
      ],
    );
  }
}

/// 生成按钮。设了好几批时写「生成 N 张 × M 批」；跑批次时显示第几批或冷却倒数，点一下停掉后面的批次。
class GenerateButton extends StatelessWidget {
  const GenerateButton({super.key, required this.controller, required this.onGenerate});

  final GenerateController controller;
  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final cost = c.cost;
    final busy = c.busy;
    final running = c.runningBatches;
    final batches = c.settings.batchCount;
    // 官网：单张超过上限时按钮上写「生成时间太长」，不能点。
    final tooLong = !busy && !running && (cost?.tooLong ?? false);
    final String label;
    if (running) {
      final i = c.batchIndex!;
      final n = c.batchTotal;
      final left = c.cooldownLeft;
      label = c.batchStopping
          ? context.l10n.stopAfterBatch
          : left != null
          ? context.l10n.cooldownStatus(left, i + 1, n)
          : context.l10n.batchProgress(c.busyLabel ?? context.l10n.generating, i, n);
    } else if (busy) {
      label = '${c.busyLabel ?? context.l10n.generating}…';
    } else if (tooLong) {
      label = tooLongMessage;
    } else {
      final n = c.params.nSamples;
      label = batches > 1
          ? context.l10n.generateBatches(n, batches)
          : context.l10n.generateImages(n);
    }
    final VoidCallback? onTap = running
        ? (c.batchStopping ? null : c.stopBatches)
        : busy || tooLong
        ? null
        : onGenerate;

    Widget chip(Widget child, String tooltip) => Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Tooltip(
        message: tooltip,
        child: Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 7),
          decoration: BoxDecoration(
            color: Palette.background,
            borderRadius: BorderRadius.circular(4),
          ),
          child: FittedBox(fit: BoxFit.scaleDown, child: child),
        ),
      ),
    );

    return Tooltip(
      message: running ? context.l10n.stopBatches : (touchOnly ? '' : 'Ctrl+Enter'),
      child: Opacity(
        opacity: onTap == null ? 0.6 : 1,
        child: Material(
          color: Palette.accent,
          borderRadius: BorderRadius.circular(4),
          child: InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: onTap,
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              // 按整个按钮居中，只有长文案放不下时才为右侧点数或停止按钮让位。
              child: NavigationToolbar(
                centerMiddle: true,
                middleSpacing: 0,
                middle: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: Palette.background,
                    ),
                  ),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (running && !c.batchStopping)
                      chip(
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.stop_rounded, size: 14, color: Palette.text),
                            SizedBox(width: 2),
                            Text(
                              context.l10n.stop,
                              style: TextStyle(fontSize: 12, color: Palette.text),
                            ),
                          ],
                        ),
                        context.l10n.stopBatchesHint,
                      ),
                    if (!busy && !running && !tooLong && cost != null)
                      chip(
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AnlasAmount('${cost.anlas}', size: 13),
                            if (batches > 1)
                              Text(
                                ' ×$batches',
                                style: const TextStyle(fontSize: 12, color: Palette.muted),
                              ),
                          ],
                        ),
                        batches > 1
                            ? context.l10n.batchEstimate(batches)
                            : cost.anlas == 0 && cost.usesStamina
                            ? context.l10n.usesOpusAllowance
                            : context.l10n.estimatedAnlas,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 拖文件进窗口时盖在上面的提示。
class _DropHint extends StatelessWidget {
  const _DropHint();

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ColoredBox(
        color: Palette.background.withValues(alpha: 0.85),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 28),
            decoration: BoxDecoration(
              color: Palette.panel,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Palette.accent, width: 1.5),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.file_download_outlined, size: 36, color: Palette.accent),
                SizedBox(height: 10),
                Text(
                  context.l10n.dropToImport,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 布局元素「导入图片」：导入一张图或它的参数（官网布局 B、D、E 里有）。
class ImportImageCard extends StatelessWidget {
  const ImportImageCard({super.key, required this.controller});

  final GenerateController controller;

  static Future<void> pick(
    BuildContext context,
    GenerateController controller, {
    String? path,
    VoidCallback? onBaseReady,
  }) async {
    final file = path == null ? await pickImage(context) : XFile(path);
    if (file == null) return;
    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on FileSystemException catch (e) {
      if (context.mounted) showMessage(context, tr.cannotLoadImage(e.message));
      return;
    }
    if (!context.mounted) return;
    await showImageImportDialog(
      context,
      controller,
      bytes,
      filename: file.name,
      onBaseReady: onBaseReady,
    );
  }

  @override
  Widget build(BuildContext context) {
    return NaiCard(
      child: Row(
        children: [
          const Icon(Icons.file_upload_outlined, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.importImage,
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                SizedBox(height: 2),
                Text(
                  context.l10n.importImageHint,
                  style: TextStyle(fontSize: 13, color: Palette.muted),
                ),
              ],
            ),
          ),
          SquareButton(
            icon: Icons.add,
            tooltip: context.l10n.chooseImage,
            onPressed: () => pick(context, controller),
          ),
        ],
      ),
    );
  }
}

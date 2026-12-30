import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pasteboard/pasteboard.dart';

import '../../api/generation.dart';
import '../../app/palette.dart';
import '../../app/phone_layout.dart';
import '../../core/pixel_snap.dart';
import '../../core/token_counter.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
import 'generate_page.dart' show AnlasPill;
import 'generation_shortcuts.dart';
import 'history_panel.dart';
import 'image_area.dart' show TransparencyPainter;
import 'import_flow.dart';
import 'prompt_field.dart';
import 'token_usage.dart' show estimateTokens;
import 'touch_preview.dart';
import 'widgets.dart';

/// 打开导演工具页（官网是整页切换，右边仍是历史栏）。给了 [entry] 就先把它放进输入图。
Future<void> openDirectorPage(
  BuildContext context,
  GenerateController controller, {
  HistoryEntry? entry,
  VoidCallback? onOpenSettings,
}) async {
  if (entry != null && !await controller.sendToDirector(entry)) return;
  if (!context.mounted) return;
  await Navigator.of(context).push(
    PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 150),
      reverseTransitionDuration: const Duration(milliseconds: 120),
      pageBuilder: (_, _, _) =>
          DirectorPage(controller: controller, onOpenSettings: onOpenSettings ?? () {}),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

/// 官网的导演工具页：左边输入图列表，中间输入和结果两张大图，下面是工具设置和工具栏。
class DirectorPage extends StatefulWidget {
  const DirectorPage({super.key, required this.controller, required this.onOpenSettings});

  final GenerateController controller;
  final VoidCallback onOpenSettings;

  @override
  State<DirectorPage> createState() => _DirectorPageState();
}

class _DirectorPageState extends State<DirectorPage> {
  bool _dragging = false;
  late final _colorize = PromptTextController(
    text: widget.controller.directorParams.colorizePrompt,
  );
  late final _emotion = PromptTextController(text: widget.controller.directorParams.emotionPrompt);

  GenerateController get _c => widget.controller;

  /// 手机布局只有一张大图，切换原图和结果。
  bool _showResult = false;

  /// 手机布局：整页的历史栏开着。
  bool _historyOpen = false;

  /// 上次看到的选中的历史图；变了（出了结果、在历史里点了别的）就切去看结果。
  HistoryEntry? _lastSelected;

  DirectorInput? _lastInput;
  bool _settingsOpen = true;
  // 键盘开合时，设置可能换到另一列，保留输入焦点和滚动位置。
  final _settingsKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _lastSelected = _c.selected;
    _lastInput = _c.directorInput;
    _c.addListener(_watchSelection);
  }

  void _watchSelection() {
    if (!identical(_lastInput, _c.directorInput)) {
      _lastInput = _c.directorInput;
      _showResult = false;
    }
    if (!identical(_lastSelected, _c.selected)) {
      _lastSelected = _c.selected;
      _showResult = _lastSelected != null;
    }
  }

  @override
  void dispose() {
    _c.removeListener(_watchSelection);
    HardwareKeyboard.instance.removeHandler(_onKey);
    _colorize.dispose();
    _emotion.dispose();
    super.dispose();
  }

  bool get _isCurrent => mounted && (ModalRoute.of(context)?.isCurrent ?? true);

  /// 官网在这一页粘贴图片会加成输入图。
  bool _onKey(KeyEvent event) {
    if (!isPasteKey(event) || !_isCurrent || focusInTextField()) return false;
    unawaited(_paste());
    return true;
  }

  Future<void> _paste() async {
    final files = (await Pasteboard.files()).where(isImageFile).toList();
    if (files.isNotEmpty) {
      for (final f in files.reversed) {
        await _c.addDirectorInput(await XFile(f).readAsBytes(), name: XFile(f).name);
      }
      return;
    }
    final image = await Pasteboard.image;
    if (!mounted) return;
    if (image == null || image.isEmpty) {
      showMessage(context, tr.noClipboardImage);
      return;
    }
    await _c.addDirectorInput(image, name: 'pasted.png');
  }

  Future<void> _upload() async {
    final file = await pickImage(context);
    if (file == null || !mounted) return;
    await _c.addDirectorInput(await file.readAsBytes(), name: file.name);
  }

  Future<void> _onDrop(DropDoneDetails details) async {
    setState(() => _dragging = false);
    if (!_isCurrent) return;
    final images = details.files.where((f) => isImageFile(f.name)).toList();
    if (images.isEmpty) {
      if (details.files.isNotEmpty && mounted) showMessage(context, tr.imagesOnly);
      return;
    }
    for (final f in images.reversed) {
      await _c.addDirectorInput(await f.readAsBytes(), name: f.name);
    }
  }

  void _syncPrompts() {
    final p = _c.directorParams;
    if (_colorize.text != p.colorizePrompt) _colorize.text = p.colorizePrompt;
    if (_emotion.text != p.emotionPrompt) _emotion.text = p.emotionPrompt;
  }

  @override
  Widget build(BuildContext context) {
    final window = MediaQuery.sizeOf(context);
    final wide = window.width >= 1000;
    final phone = usePhoneWorkspace(window, window.width) || (touchOnly && !wide);
    return GenerationShortcuts(
      controller: _c,
      director: true,
      onSubmit: _runTool,
      child: ListenableBuilder(
        listenable: _c,
        builder: (context, _) {
          _syncPrompts();
          if (phone) return _phone();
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
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: _main(wide)),
                        if (wide)
                          SizedBox(
                            width: 140,
                            child: HistoryPanel(controller: _c, directorMode: true),
                          ),
                      ],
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

  Widget _main(bool wide) {
    final settings = _toolSettings();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(controller: _c, onOpenSettings: widget.onOpenSettings),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 20, 16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 112,
                  child: _InputList(controller: _c, onUpload: _upload),
                ),
                const SizedBox(width: 14),
                Expanded(child: _InputPanel(controller: _c)),
                const SizedBox(width: 20),
                Expanded(child: _OutputPanel(controller: _c)),
              ],
            ),
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: Palette.panel,
            border: Border(top: BorderSide(color: Palette.border, width: 0.8)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (settings != null)
                Padding(padding: const EdgeInsets.fromLTRB(20, 16, 20, 6), child: settings),
              if (_promptFor(_c.directorTool) case final text?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: ListenableBuilder(
                    listenable: TokenCounter.instance,
                    builder: (_, _) {
                      final model = _c.params.model;
                      final tokenizer = TokenCounter.instance.tokenizer(model.tokenizer);
                      return TokenMeterBar(
                        meter: TokenMeter(
                          counts: [tokenizer?.count(text) ?? estimateTokens(text)],
                          others: 0,
                          limit: model.tokenLimit,
                          linked: false,
                          estimated: tokenizer == null,
                        ),
                      );
                    },
                  ),
                ),
              _ToolBar(controller: _c, topBorder: settings != null, onRun: _runTool),
            ],
          ),
        ),
      ],
    );
  }

  void _toggleHistory() {
    FocusScope.of(context).unfocus();
    if (_historyOpen) _c.clearHistorySelection();
    setState(() => _historyOpen = !_historyOpen);
  }

  void _runTool() {
    if (_c.directorInput == null || _c.directorRunning) return;
    FocusScope.of(context).unfocus();
    if (_historyOpen) _toggleHistory();
    if (!_c.settings.isConnectionSet && _c.directorTool != DirectorTool.pixelSnap) {
      widget.onOpenSettings();
      return;
    }
    setState(() {
      _showResult = true;
      _settingsOpen = false;
    });
    _c.runDirectorTool();
  }

  /// 和生成页一样，历史页只覆盖工作区，底栏仍然可以切工具和返回。
  Widget _phone() {
    return PopScope(
      canPop: !_historyOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !_historyOpen) return;
        if (_c.historySelection.isNotEmpty) {
          _c.clearHistorySelection();
        } else {
          _toggleHistory();
        }
      },
      child: Scaffold(
        backgroundColor: Palette.background,
        body: LayoutBuilder(
          builder: (context, box) {
            final keyboard = MediaQuery.sizeOf(context).height - box.maxHeight > 100;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: _historyOpen
                      ? HistoryPanel(
                          controller: _c,
                          directorMode: true,
                          onCollapse: _toggleHistory,
                          onReused: () {
                            _toggleHistory();
                            setState(() => _settingsOpen = true);
                          },
                          onSelected: () {
                            _toggleHistory();
                            setState(() => _showResult = true);
                          },
                        )
                      : _phoneWorkspace(keyboard),
                ),
                if (box.maxHeight >= 200)
                  ColoredBox(
                    color: Palette.panel,
                    child: _PhoneToolBar(
                      controller: _c,
                      onRun: _runTool,
                      historyOpen: _historyOpen,
                      onHistory: _toggleHistory,
                      onTool: (tool) {
                        FocusScope.of(context).unfocus();
                        if (_historyOpen) _toggleHistory();
                        setState(() => _settingsOpen = true);
                        _c.setDirectorTool(tool);
                      },
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _phoneWorkspace(bool keyboard) {
    final c = _c;
    final settings = _toolSettings(narrow: true);
    final hasInput = c.directorInput != null;
    final showResult = _showResult || !hasInput && c.selected != null;
    return LayoutBuilder(
      builder: (context, box) {
        final editing = keyboard && settings != null && _settingsOpen;
        final sideBySide = !editing && box.maxWidth >= 600 && box.maxHeight < 520;
        final controls = settings == null
            ? null
            : Material(
                key: _settingsKey,
                color: Palette.panel,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (box.maxHeight >= 150)
                      InkWell(
                        onTap: () {
                          FocusScope.of(context).unfocus();
                          setState(() => _settingsOpen = !_settingsOpen);
                        },
                        child: SizedBox(
                          height: 40,
                          child: Row(
                            children: [
                              const SizedBox(width: 14),
                              Text(
                                tr.toolSettings(c.directorTool.label),
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              const Spacer(),
                              Icon(
                                _settingsOpen ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_up,
                              ),
                              const SizedBox(width: 12),
                            ],
                          ),
                        ),
                      ),
                    if (_settingsOpen)
                      Flexible(
                        child: SingleChildScrollView(
                          key: ValueKey(c.directorTool),
                          padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
                          child: settings,
                        ),
                      ),
                  ],
                ),
              );
        if (editing && controls != null) return controls;
        final header = _Header(controller: c, onOpenSettings: widget.onOpenSettings, compact: true);
        final preview = !hasInput && !showResult
            ? _UploadTarget(onUpload: _upload)
            : showResult
            ? _OutputPanel(controller: c, mobile: true)
            : _InputPanel(controller: c);
        final inputs = !hasInput && !showResult
            ? null
            : SizedBox(
                height: 64,
                child: Row(
                  children: [
                    Expanded(
                      child: _InputStrip(
                        controller: c,
                        onUpload: _upload,
                        onSelect: (i) {
                          c.selectDirectorInput(i);
                          setState(() => _showResult = false);
                        },
                      ),
                    ),
                    if (hasInput)
                      SizedBox(
                        width: 126,
                        child: Segmented<bool>(
                          values: const [false, true],
                          selected: showResult,
                          label: (r) => r ? tr.result : tr.sourceImage,
                          height: 44,
                          onChanged: (r) => setState(() => _showResult = r),
                        ),
                      ),
                  ],
                ),
              );
        if (sideBySide) {
          // 输入列表、标题和参数都靠右，预览从顶到底独占左侧。
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Padding(padding: const EdgeInsets.fromLTRB(8, 6, 6, 0), child: preview),
              ),
              SizedBox(
                width: (box.maxWidth * 0.43).clamp(288.0, 410.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (box.maxHeight >= 190) header,
                    if (inputs != null && box.maxHeight >= 128)
                      Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: inputs),
                    if (controls != null) Flexible(child: controls),
                  ],
                ),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (box.maxHeight >= 310) header,
            Expanded(
              child: Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: preview),
            ),
            if (inputs != null && box.maxHeight >= 220)
              Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: inputs),
            if (controls != null && box.maxHeight >= 140)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight * 0.4),
                child: controls,
              ),
          ],
        );
      },
    );
  }

  String? _promptFor(DirectorTool tool) => switch (tool) {
    DirectorTool.colorize => _c.directorParams.colorizePrompt,
    DirectorTool.emotion => _c.directorParams.emotionPrompt,
    _ => null,
  };

  /// 当前工具的设置区；没有设置的工具（移除背景、线稿、草图、去杂物）为空。
  /// [narrow]（手机）时各项竖着排。
  Widget? _toolSettings({bool narrow = false}) {
    final c = _c;
    final p = c.directorParams;
    const title = TextStyle(fontSize: 14, fontWeight: FontWeight.w600);
    if (narrow) {
      final narrowSettings = _narrowToolSettings(title);
      if (narrowSettings != null || c.directorTool != DirectorTool.pixelSnap) return narrowSettings;
    }
    switch (c.directorTool) {
      case DirectorTool.colorize:
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 260,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Tooltip(
                    message: tr.defryHint,
                    child: Text(tr.defry, style: title),
                  ),
                  const SizedBox(height: 10),
                  Segmented<int>(
                    values: const [0, 1, 2, 3, 4, 5],
                    selected: p.colorizeDefry,
                    label: (v) => '$v',
                    height: 36,
                    onChanged: (v) {
                      p.colorizeDefry = v;
                      c.directorParamsChanged();
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr.optionalPrompt, style: title),
                  const SizedBox(height: 10),
                  _promptBox(_colorize, (v) => p.colorizePrompt = v),
                ],
              ),
            ),
          ],
        );
      case DirectorTool.emotion:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr.emotionSourceHint, style: TextStyle(fontSize: 13, color: Palette.muted)),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr.emotion, style: title),
                    const SizedBox(height: 10),
                    NaiDropdown<Emotion>(
                      value: p.emotion,
                      items: Emotion.values,
                      itemLabel: (x) => tr.withShortcut(x.label, x.name),
                      height: 40,
                      onSelected: (x) {
                        p.emotion = x;
                        c.directorParamsChanged();
                      },
                    ),
                  ],
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tr.optionalPrompt, style: title),
                      const SizedBox(height: 10),
                      _promptBox(_emotion, (v) => p.emotionPrompt = v),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                SizedBox(
                  width: 260,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(text: tr.emotionStrength, style: title),
                            TextSpan(
                              text: emotionStrengths[p.emotionDefry],
                              style: TextStyle(fontSize: 14, color: Palette.muted),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      Segmented<int>(
                        values: const [0, 1, 2, 3, 4, 5],
                        selected: p.emotionDefry,
                        label: (v) => '$v',
                        tooltip: (v) => emotionStrengths[v],
                        height: 36,
                        onChanged: (v) {
                          p.emotionDefry = v;
                          c.directorParamsChanged();
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        );
      case DirectorTool.pixelSnap:
        return Wrap(
          spacing: 20,
          runSpacing: 14,
          crossAxisAlignment: WrapCrossAlignment.start,
          children: [
            SizedBox(
              width: 240,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr.reduceColors, style: title),
                  const SizedBox(height: 10),
                  Segmented<PixelSnapPalette>(
                    values: PixelSnapPalette.values,
                    selected: p.palette,
                    label: (v) => switch (v) {
                      PixelSnapPalette.off => tr.off,
                      PixelSnapPalette.auto => tr.automatic,
                      PixelSnapPalette.custom => tr.custom,
                    },
                    height: 36,
                    onChanged: (v) {
                      p.palette = v;
                      c.directorParamsChanged();
                    },
                  ),
                ],
              ),
            ),
            if (p.palette == PixelSnapPalette.custom)
              SizedBox(
                width: 280,
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: NumberSlider(
                    label: tr.colorCount,
                    value: p.colors.toDouble(),
                    min: 16,
                    max: 256,
                    step: 16,
                    onChanged: (v) {
                      p.colors = v.round();
                      c.directorParamsChanged();
                    },
                  ),
                ),
              ),
            _ToggleBlock(
              label: tr.avoidRefinement,
              on: p.avoidOverRefining,
              onText: tr.keepPixelSize,
              offText: tr.refinePixelSize,
              onChanged: (v) {
                p.avoidOverRefining = v;
                c.directorParamsChanged();
              },
            ),
            _ToggleBlock(
              label: tr.upscale,
              on: p.upscale,
              onText: tr.upscaleResult,
              offText: tr.keepResultSize,
              onChanged: (v) {
                p.upscale = v;
                c.directorParamsChanged();
              },
            ),
          ],
        );
      default:
        return null;
    }
  }

  /// 手机上上色和表情的设置竖着排（像素修整本来就是自动换行的，用宽屏那份）。
  Widget? _narrowToolSettings(TextStyle title) {
    final c = _c;
    final p = c.directorParams;
    Widget gap() => const SizedBox(height: 10);
    switch (c.directorTool) {
      case DirectorTool.colorize:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(tr.defry, style: title),
            const SizedBox(height: 8),
            Segmented<int>(
              values: const [0, 1, 2, 3, 4, 5],
              selected: p.colorizeDefry,
              label: (v) => '$v',
              height: 34,
              onChanged: (v) {
                p.colorizeDefry = v;
                c.directorParamsChanged();
              },
            ),
            gap(),
            Text(tr.optionalPrompt, style: title),
            const SizedBox(height: 8),
            _promptBox(_colorize, (v) => p.colorizePrompt = v),
          ],
        );
      case DirectorTool.emotion:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(tr.emotionSourceHint, style: TextStyle(fontSize: 13, color: Palette.muted)),
            gap(),
            Row(
              children: [
                Text(tr.emotion, style: title),
                const SizedBox(width: 12),
                Expanded(
                  child: NaiDropdown<Emotion>(
                    value: p.emotion,
                    items: Emotion.values,
                    itemLabel: (x) => tr.withShortcut(x.label, x.name),
                    height: 38,
                    onSelected: (x) {
                      p.emotion = x;
                      c.directorParamsChanged();
                    },
                  ),
                ),
              ],
            ),
            gap(),
            Text(tr.optionalPrompt, style: title),
            const SizedBox(height: 8),
            _promptBox(_emotion, (v) => p.emotionPrompt = v),
            gap(),
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: tr.emotionStrength, style: title),
                  TextSpan(
                    text: emotionStrengths[p.emotionDefry],
                    style: TextStyle(fontSize: 14, color: Palette.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Segmented<int>(
              values: const [0, 1, 2, 3, 4, 5],
              selected: p.emotionDefry,
              label: (v) => '$v',
              height: 34,
              onChanged: (v) {
                p.emotionDefry = v;
                c.directorParamsChanged();
              },
            ),
          ],
        );
      default:
        return null;
    }
  }

  Widget _promptBox(PromptTextController text, void Function(String) set) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Palette.inset,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: Palette.border, width: 0.8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: PromptField(
          controller: text,
          generator: _c,
          minLines: 1,
          maxLines: 3,
          onChanged: (v) {
            set(v);
            _c.directorParamsChanged();
          },
        ),
      ),
    );
  }
}

/// 顶上一条：返回生成页、点数。
class _Header extends StatelessWidget {
  const _Header({required this.controller, required this.onOpenSettings, this.compact = false});

  final GenerateController controller;
  final VoidCallback onOpenSettings;

  /// 手机上矮一点、两边窄一点。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: compact ? 52 : 61,
      color: touchOnly ? Palette.panel : null,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 16),
        child: Row(
          children: [
            Tooltip(
              message: context.l10n.backToGeneration,
              child: Material(
                color: Palette.raised,
                borderRadius: BorderRadius.circular(4),
                child: InkWell(
                  borderRadius: BorderRadius.circular(4),
                  onTap: () => Navigator.of(context).maybePop(),
                  child: SizedBox(
                    height: compact ? 44 : 32,
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.arrow_left, size: 20),
                          Icon(Icons.palette_outlined, size: 18),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              flex: 5,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  context.l10n.directorTools,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 4,
              child: Align(
                alignment: Alignment.centerRight,
                child: AnlasPill(controller: controller, onOpenSettings: onOpenSettings),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 左边一列：上传按钮和输入图（选中的有边框，悬停时左上角能删）。
class _InputList extends StatelessWidget {
  const _InputList({required this.controller, required this.onUpload});

  final GenerateController controller;
  final VoidCallback onUpload;

  @override
  Widget build(BuildContext context) {
    final inputs = controller.directorInputs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Tooltip(
          message: touchOnly ? context.l10n.uploadImage : context.l10n.uploadImageHint,
          child: Material(
            color: Palette.raised,
            borderRadius: BorderRadius.circular(4),
            child: InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: onUpload,
              child: const SizedBox(height: 38, child: Icon(Icons.upload_outlined, size: 18)),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: ListView.separated(
            itemCount: inputs.length,
            separatorBuilder: (_, _) => const SizedBox(height: 6),
            itemBuilder: (_, i) => _InputThumb(
              input: inputs[i],
              selected: i == controller.directorIndex,
              onTap: () => controller.selectDirectorInput(i),
              onDelete: () => controller.removeDirectorInput(i),
            ),
          ),
        ),
      ],
    );
  }
}

class _InputThumb extends StatefulWidget {
  const _InputThumb({
    required this.input,
    required this.selected,
    required this.onTap,
    required this.onDelete,
  });

  final DirectorInput input;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  State<_InputThumb> createState() => _InputThumbState();
}

class _InputThumbState extends State<_InputThumb> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          height: 104,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            color: widget.selected ? Palette.raised : Palette.inset,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: widget.selected ? Palette.text : Palette.border,
              width: widget.selected ? 1 : 0.8,
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: Image(image: widget.input.image, fit: BoxFit.cover, gaplessPlayback: true),
              ),
              if (_hover)
                Positioned(
                  left: 2,
                  top: 2,
                  child: Material(
                    color: Palette.raised,
                    borderRadius: BorderRadius.circular(3),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(3),
                      onTap: widget.onDelete,
                      child: Tooltip(
                        message: context.l10n.remove,
                        child: Padding(
                          padding: EdgeInsets.all(5),
                          child: Icon(Icons.close, size: 14),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 大图框：图按比例放在中间，透明的地方垫棋盘格；没有图时是一个图片占位图标。
class _ImageFrame extends StatelessWidget {
  const _ImageFrame({
    required this.image,
    required this.width,
    required this.height,
    this.frameBuilder,
    this.pixelated = false,
    this.variants,
    this.actions = const [],
    this.actionsFirst = false,
    this.overlays = const [],
  });

  final ImageProvider? image;
  final ImageFrameBuilder? frameBuilder;
  final int width;
  final int height;
  final bool pixelated;
  final Widget? variants;
  final List<Widget> actions;
  final bool actionsFirst;
  final List<Widget> overlays;

  @override
  Widget build(BuildContext context) {
    final padding = touchOnly ? 6.0 : 10.0;
    return Container(
      decoration: BoxDecoration(
        color: Palette.inset,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: Palette.border, width: 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          LayoutBuilder(
            builder: (context, frame) {
              final tag = Expanded(
                child: Align(
                  alignment: actionsFirst ? Alignment.centerRight : Alignment.centerLeft,
                  child: FittedBox(fit: BoxFit.scaleDown, child: _SizeTag(width, height)),
                ),
              );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (variants != null && frame.maxHeight > 112)
                    Padding(
                      padding: EdgeInsets.only(top: padding),
                      child: Center(child: variants),
                    ),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.all(padding),
                      child: image == null
                          ? Center(
                              child: FittedBox(
                                child: Icon(Icons.image, size: 72, color: Palette.raised),
                              ),
                            )
                          : TouchPreview(
                              key: ValueKey(image),
                              child: Center(
                                child: AspectRatio(
                                  aspectRatio: width / height,
                                  child: CustomPaint(
                                    painter: TransparencyPainter('checker'),
                                    child: Image(
                                      image: image!,
                                      frameBuilder: frameBuilder,
                                      fit: BoxFit.fill,
                                      gaplessPlayback: true,
                                      filterQuality: pixelated
                                          ? FilterQuality.none
                                          : FilterQuality.medium,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ),
                  if (actions.isNotEmpty && frame.maxHeight >= 80)
                    Padding(
                      padding: EdgeInsets.fromLTRB(padding, 0, padding, padding),
                      child: Row(
                        spacing: 6,
                        children: [if (!actionsFirst) tag, ...actions, if (actionsFirst) tag],
                      ),
                    ),
                ],
              );
            },
          ),
          ...overlays,
        ],
      ),
    );
  }
}

/// 左边的大图：选中的输入图，左下角复制、放大，右下角尺寸。
class _InputPanel extends StatelessWidget {
  const _InputPanel({required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final input = c.directorInput;
    final upscale = c.directorUpscaleCost;
    return _ImageFrame(
      image: input?.image,
      width: input?.width ?? 1,
      height: input?.height ?? 1,
      actionsFirst: true,
      actions: [
        if (input != null) ...[
          _PanelButton(
            icon: Icons.copy_outlined,
            tooltip: context.l10n.copyToClipboard,
            onPressed: () => copyImage(context, c, () async => input.bytes),
          ),
          _PanelButton(
            icon: Icons.zoom_out_map,
            tooltip: upscale == null ? context.l10n.upscaleLimit : context.l10n.upscaleFour,
            cost: upscale,
            onPressed: upscale == null || c.directorRunning ? null : c.upscaleDirectorInput,
          ),
        ],
      ],
    );
  }
}

/// 右边的大图：选中的历史图（工具结果会自动选中），上面是「蒙版 / 生成 / 混合」，
/// 右下角「当成输入」、复制、下载，左下角尺寸。
class _OutputPanel extends StatelessWidget {
  const _OutputPanel({required this.controller, this.mobile = false});

  final GenerateController controller;
  final bool mobile;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final e = c.selected;
    final running = c.directorRunning;
    final error = c.error;
    return _ImageFrame(
      image: e?.image,
      frameBuilder: mobile && e != null
          ? (_, child, frame, _) => frame == null ? cachedHistoryThumb(e) ?? child : child
          : null,
      width: e?.width ?? 1,
      height: e?.height ?? 1,
      pixelated: e?.toolId == DirectorTool.pixelSnap.id,
      variants: e == null || e.variants.length <= 1
          ? null
          : SizedBox(
              width: 86.0 * e.variants.length,
              child: Segmented<HistoryEntry>(
                values: e.variants,
                selected: e,
                label: (v) => v.variant ?? '',
                height: touchOnly ? 42 : 34,
                onChanged: c.select,
              ),
            ),
      actions: [
        if (e != null) ...[
          _PanelButton(
            icon: Icons.arrow_back,
            tooltip: context.l10n.useAsInput,
            onPressed: () => c.useResultAsInput(e),
          ),
          _PanelButton(
            icon: Icons.copy_outlined,
            tooltip: context.l10n.copyToClipboard,
            onPressed: () => copyImage(context, c, e.readBytes),
          ),
          _PanelButton(
            icon: Icons.download_outlined,
            tooltip: context.l10n.saveAs,
            onPressed: () => saveEntryAs(context, e, c),
          ),
        ],
      ],
      overlays: [
        if (running)
          Positioned.fill(
            child: ColoredBox(
              color: Palette.background.withValues(alpha: 0.6),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 32,
                      height: 32,
                      child: CircularProgressIndicator(strokeWidth: 3),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      c.pixelSnapping
                          ? context.l10n.snappingPixels
                          : '${c.busyLabel ?? context.l10n.processingNow}…',
                      style: TextStyle(color: Palette.muted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (error != null)
          Positioned(
            top: 10,
            left: 10,
            right: 10,
            child: Center(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 520),
                padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                decoration: BoxDecoration(
                  color: Palette.panel,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Palette.danger.withValues(alpha: 0.7), width: 0.8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.error_outline, size: 18, color: Palette.dangerText),
                    const SizedBox(width: 8),
                    Flexible(child: SelectableText(error, style: const TextStyle(fontSize: 14))),
                    FlatIconButton(
                      icon: Icons.close,
                      tooltip: context.l10n.close,
                      iconSize: 16,
                      onPressed: c.clearError,
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _SizeTag extends StatelessWidget {
  const _SizeTag(this.width, this.height);

  final int width;
  final int height;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(color: Palette.raised, borderRadius: BorderRadius.circular(4)),
      alignment: Alignment.center,
      child: Text('$width × $height', style: const TextStyle(fontSize: 14)),
    );
  }
}

class _PanelButton extends StatelessWidget {
  const _PanelButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.cost,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final int? cost;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Opacity(
        opacity: onPressed == null ? 0.4 : 1,
        child: Material(
          color: Palette.raised,
          borderRadius: BorderRadius.circular(4),
          child: InkWell(
            borderRadius: BorderRadius.circular(4),
            onTap: onPressed,
            child: SizedBox(
              height: touchOnly ? 44 : 40,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: touchOnly ? 14 : 11),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 16),
                    if (cost != null) ...[const SizedBox(width: 6), AnlasAmount('$cost', size: 13)],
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

/// 开关加一句说明（官网像素修整的两个选项）。
class _ToggleBlock extends StatelessWidget {
  const _ToggleBlock({
    required this.label,
    required this.on,
    required this.onText,
    required this.offText,
    required this.onChanged,
  });

  final String label;
  final bool on;
  final String onText;
  final String offText;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 230,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CheckRow(label: label, value: on, onChanged: onChanged),
          const SizedBox(height: 4),
          Text(on ? onText : offText, style: TextStyle(fontSize: 13, color: Palette.muted)),
        ],
      ),
    );
  }
}

/// 底部工具栏：七个工具，右边「转换」按钮带点数。
class _ToolBar extends StatelessWidget {
  const _ToolBar({required this.controller, required this.topBorder, required this.onRun});

  final GenerateController controller;
  final bool topBorder;
  final VoidCallback onRun;

  static IconData _icon(DirectorTool t) => switch (t) {
    DirectorTool.removeBackground => Icons.person_remove_outlined,
    DirectorTool.lineArt => Icons.gesture,
    DirectorTool.sketch => Icons.draw_outlined,
    DirectorTool.colorize => Icons.palette_outlined,
    DirectorTool.emotion => Icons.sentiment_satisfied_alt_outlined,
    DirectorTool.declutter => Icons.cleaning_services_outlined,
    DirectorTool.pixelSnap => Icons.grid_on,
  };

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final tool = c.directorTool;
    return Container(
      height: 66,
      padding: const EdgeInsets.fromLTRB(16, 12, 20, 12),
      decoration: BoxDecoration(
        border: topBorder ? Border(top: BorderSide(color: Palette.border, width: 0.8)) : null,
      ),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final t in DirectorTool.values)
                    Tooltip(
                      message: t.description,
                      waitDuration: const Duration(seconds: 1),
                      child: Opacity(
                        opacity: t == tool ? 1 : 0.7,
                        child: Material(
                          color: t == tool ? Palette.raised : Colors.transparent,
                          borderRadius: BorderRadius.circular(4),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(4),
                            onTap: () => c.setDirectorTool(t),
                            child: SizedBox(
                              height: 40,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 14),
                                child: Row(
                                  children: [
                                    Icon(
                                      _icon(t),
                                      size: 15,
                                      color: t == tool ? Palette.accent : Palette.text,
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      t.label,
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 16),
          SizedBox(
            width: 192,
            child: _TransformButton(controller: c, onRun: onRun),
          ),
        ],
      ),
    );
  }
}

/// 「转换」按钮，右边是点数。
class _TransformButton extends StatelessWidget {
  const _TransformButton({required this.controller, required this.onRun, this.height = 40});

  final GenerateController controller;
  final VoidCallback onRun;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final cost = c.directorCost(c.directorTool);
    final disabled = c.directorRunning || c.directorInput == null;
    return Opacity(
      opacity: disabled ? 0.5 : 1,
      child: Material(
        color: Palette.accent,
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: disabled ? null : onRun,
          child: SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.only(left: 14, right: 8),
              child: Row(
                children: [
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        context.l10n.convert,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Palette.onGold,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (cost != null)
                    Container(
                      height: 24,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: Palette.background,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: AnlasAmount('$cost', size: 13),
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

class _UploadTarget extends StatelessWidget {
  const _UploadTarget({required this.onUpload});

  final VoidCallback onUpload;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Palette.inset,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onUpload,
        borderRadius: BorderRadius.circular(8),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add_photo_alternate_outlined, color: Palette.muted, size: 36),
                SizedBox(height: 8),
                Text(context.l10n.uploadImage, style: TextStyle(color: Palette.muted)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 手机预览下方的上传按钮和输入图（选中的有边框，右上角能删）。
class _InputStrip extends StatelessWidget {
  const _InputStrip({required this.controller, required this.onUpload, required this.onSelect});

  final GenerateController controller;
  final VoidCallback onUpload;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final inputs = controller.directorInputs;
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(0, 4, 6, 4),
      itemCount: inputs.length + 1,
      separatorBuilder: (_, _) => const SizedBox(width: 6),
      itemBuilder: (context, i) {
        if (i == 0) {
          return Tooltip(
            message: context.l10n.uploadImage,
            child: Material(
              color: Palette.raised,
              borderRadius: BorderRadius.circular(4),
              child: InkWell(
                borderRadius: BorderRadius.circular(4),
                onTap: onUpload,
                child: const SizedBox(width: 56, child: Icon(Icons.upload_outlined, size: 20)),
              ),
            ),
          );
        }
        final index = i - 1;
        final selected = index == controller.directorIndex;
        return GestureDetector(
          onTap: () => onSelect(index),
          child: Container(
            width: 56,
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: selected ? Palette.raised : Palette.inset,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: selected ? Palette.text : Palette.border,
                width: selected ? 1 : 0.8,
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: Image(
                    image: inputs[index].image,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  ),
                ),
                if (selected)
                  Positioned(
                    right: 0,
                    top: 0,
                    child: Material(
                      color: Palette.raised,
                      borderRadius: BorderRadius.circular(3),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(3),
                        onTap: () => controller.removeDirectorInput(index),
                        child: Tooltip(
                          message: context.l10n.remove,
                          child: Padding(
                            padding: EdgeInsets.all(7),
                            child: Icon(Icons.close, size: 14),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 手机布局最下面一条，照官网手机版：左边选工具（下拉），中间「转换」带点数，右边历史。
class _PhoneToolBar extends StatelessWidget {
  const _PhoneToolBar({
    required this.controller,
    required this.onRun,
    required this.onHistory,
    required this.historyOpen,
    required this.onTool,
  });

  final bool historyOpen;
  final ValueChanged<DirectorTool> onTool;

  final GenerateController controller;
  final VoidCallback onRun;
  final VoidCallback onHistory;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final tool = c.directorTool;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
      child: Row(
        children: [
          SizedBox(
            width: (MediaQuery.sizeOf(context).width * 0.32).clamp(96.0, 146.0),
            child: NaiDropdown<DirectorTool>(
              expand: true,
              value: tool,
              items: DirectorTool.values,
              itemLabel: (t) => t.label,
              height: 44,
              onSelected: onTool,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _TransformButton(controller: c, onRun: onRun, height: 44),
          ),
          const SizedBox(width: 8),
          SquareButton(
            icon: Icons.history,
            tooltip: context.l10n.history,
            selected: historyOpen,
            width: 44,
            height: 44,
            onPressed: onHistory,
          ),
        ],
      ),
    );
  }
}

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
            child: Text(
              context.l10n.dropAsInput,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ),
    );
  }
}

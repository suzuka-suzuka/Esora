import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/generation.dart' show DirectorTool;
import '../../app/palette.dart';
import '../../core/favorites.dart';
import '../../core/image_store.dart';
import '../../core/settings.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import 'canvas_editor.dart';
import 'compare_view.dart';
import 'director_page.dart';
import 'generate_controller.dart';
import 'generation_shortcuts.dart';
import 'history_panel.dart';
import 'image_tools.dart';
import 'import_flow.dart';
import 'inpaint_editor.dart';
import 'layout/page_layout.dart';
import 'output_picture.dart';
import 'pin_board_view.dart';
import 'position_editor.dart';
import 'progress_bar.dart';
import 'touch_preview.dart';
import 'widgets.dart';

/// 中间的图片区：上面一条浮动工具栏，中间大图，下面是尺寸、种子和固定、复制这些按钮。
class ImageArea extends StatelessWidget {
  const ImageArea({
    super.key,
    required this.controller,
    this.bars,
    this.empty,
    this.onOpenSettings,
    this.landscapePrompt,
    this.onBaseReady,
    this.mobileToolbar = false,
  });

  /// 手机的导演工具在页面顶栏，图片工具条只保留图片操作。
  final bool mobileToolbar;

  /// 矮横屏把操作条和提示词集中放在预览右边。
  final Widget? landscapePrompt;

  /// 手机端用同一块区域显示历史输出和基础图，保存编辑后切到新的基础图。
  final VoidCallback? onBaseReady;

  final VoidCallback? onOpenSettings;

  final Widget? empty;

  final GenerateController controller;

  /// 四条工具条上放什么（布局里设置的）；不给就是官网默认。
  final ViewerBars? bars;

  /// 用不用官网默认的输出画布：开了「简洁输出视图」、窗口窄、还什么都没有时不用。
  static bool useOutputCanvas(BuildContext context, GenerateController c) =>
      !c.settings.simpleOutputViewer &&
      MediaQuery.sizeOf(context).width >= 1200 &&
      (c.history.isNotEmpty || c.busy || c.hasPins);

  @override
  Widget build(BuildContext context) {
    if (controller.editingPositions) return PositionEditor(controller: controller);

    final entry = controller.selected;
    final error = controller.error;
    final live = controller.showingGeneration ? controller.live : null;
    final pins = controller.viewingPins;
    // 官网默认的输出区是一块画布（钉图板和最近几批图都在上面）；开了「简洁输出视图」
    // 或者窗口窄的时候只显示当前这张。
    final canvas = !mobileToolbar && useOutputCanvas(context, controller);

    // 对比模式（官网没有）：参照图和当前图两格，换图只换当前那格。
    final comparing = controller.comparing;
    Widget main;
    if (comparing) {
      main = CompareView(controller: controller);
    } else if (canvas) {
      main = PinBoardView(controller: controller, feed: true);
    } else if (pins) {
      main = PinBoardView(controller: controller);
    } else if (entry == null && live == null) {
      main = empty ?? Center(child: Icon(Icons.auto_awesome, size: 56, color: Palette.raised));
    } else if (touchOnly) {
      main = OutputPreview(controller: controller, live: live);
    } else {
      final shown = live != null
          ? null
          : controller.showingOriginal
          ? entry?.original ?? entry
          : entry;
      main = OutputImage(
        shown,
        key: ObjectKey(live?.id ?? entry!.batch),
        settings: controller.settings,
        live: live,
        mobile: mobileToolbar,
      );
    }
    // 官网生成的图和钉图板在同一块可平移的区域里，左右两边各有一条去另一边的窄条。
    // 输出画布自己画这两条（看全部时两条都有）；这里是简洁视图的左右切换。
    if (!canvas && !comparing && (pins || controller.hasPins)) {
      final rail = PinsRail(toPins: !pins, onTap: () => controller.showPinBoard(!pins));
      main = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!pins) Center(child: rail),
          if (!pins) const SizedBox(width: 8),
          Expanded(child: main),
          if (pins) const SizedBox(width: 8),
          if (pins) Center(child: rail),
        ],
      );
    }

    final config = bars ?? ViewerBars.defaults();
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final controlsWidth = (width * 0.47).clamp(340.0, 436.0).toDouble();
        Widget? side(String name) {
          final bar = config[name];
          if (bar == null) return null;
          if (entry == null && (touchOnly || mobileToolbar || bar.hideWithoutImage)) {
            if (live == null || landscapePrompt != null) return null;
            return name == 'left' || name == 'right'
                ? const SizedBox(width: 56)
                : SizedBox(height: touchOnly ? 56 : 64);
          }
          return _ViewerBar(
            controller: controller,
            entry: entry,
            bar: bar,
            vertical: name == 'left' || name == 'right',
            viewerWidth: landscapePrompt == null ? width : controlsWidth,
            mobileToolbar: mobileToolbar,
            onBaseReady: onBaseReady,
            onOpenSettings: onOpenSettings,
          );
        }

        final top = side('top'),
            bottom = side('bottom'),
            left = side('left'),
            right = side('right');
        final viewport = Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ?left,
            Expanded(
              key: const ValueKey('output'),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: main,
                    ),
                  ),
                  // 官网的进度条：输出区顶部左右各留 12，看哪种视图都在。
                  Positioned(
                    top: 0,
                    left: 12,
                    right: 12,
                    child: GenerationProgressBar(
                      progress: controller.generationProgress,
                      generating: controller.awaitingImages,
                    ),
                  ),
                  if (error != null)
                    Positioned(
                      top: 0,
                      left: 16,
                      right: 16,
                      child: Center(
                        child: _ErrorToast(text: error, onClose: controller.clearError),
                      ),
                    ),
                ],
              ),
            ),
            ?right,
          ],
        );
        if (landscapePrompt != null) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: viewport),
              ),
              SizedBox(
                width: controlsWidth,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Center(
                        child: SingleChildScrollView(
                          primary: false,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [?top, ?bottom],
                          ),
                        ),
                      ),
                    ),
                    landscapePrompt!,
                  ],
                ),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            top ?? const SizedBox(height: 16),
            Expanded(key: const ValueKey('viewport'), child: viewport),
            bottom ?? const SizedBox(height: 16),
          ],
        );
      },
    );
  }
}

/// 大图：和官网一样，透明的地方按设置垫底（棋盘格或纯色）；关掉「放大显示」时小图按原尺寸显示。
class OutputImage extends StatelessWidget {
  const OutputImage(
    this.entry, {
    super.key,
    required this.settings,
    this.live,
    this.mobile = false,
    this.fill = false,
    this.load = true,
    this.director = false,
    this.original = false,
  });

  final HistoryEntry? entry;
  final LiveBatch? live;
  final AppSettings settings;
  final bool mobile;
  final bool director;
  final bool original;

  /// 翻页时给的框就是要画的大小，滑过的图先只画缩略图。
  final bool fill;
  final bool load;

  Widget _picture(BuildContext context, HistoryEntry? image, {bool load = true}) {
    final quality = director && image?.toolId == DirectorTool.pixelSnap.id
        ? FilterQuality.none
        : FilterQuality.medium;
    Image thumb() =>
        cachedHistoryThumb(image!, quality: quality) ??
        Image(
          image: historyThumbImage(image),
          fit: BoxFit.fill,
          filterQuality: quality,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => const SizedBox.expand(),
        );
    return OutputPicture(
      settings: settings,
      entry: image,
      live: live,
      quality: quality,
      thumbnail: load ? null : thumb().image,
      placeholder: image == null
          ? null
          : fill
          ? thumb
          : mobile
          ? () => cachedHistoryThumb(image) ?? const SizedBox.expand()
          : null,
      errorBuilder: (_, _, _) => Center(
        child: Text(context.l10n.imageMissing, style: TextStyle(color: Palette.muted)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final live = this.live;
    final result = _picture(context, entry, load: load);
    final source = original ? entry?.original : null;
    final image = CustomPaint(
      painter: live != null && live.backing == null && !live.current.hasImage
          ? null
          : TransparencyPainter(director ? 'checker' : settings.transparencyBackground),
      // 入库后才知道有没有原图，始终给结果图留在同一个位置。
      child: fill
          ? Stack(
              fit: StackFit.expand,
              children: [
                Offstage(offstage: source != null, child: result),
                if (source != null) _picture(context, source),
              ],
            )
          : result,
    );
    if (fill) return image;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = (live?.width ?? entry!.width).toDouble();
        final h = (live?.height ?? entry!.height).toDouble();
        var scale = min(constraints.maxWidth / w, constraints.maxHeight / h);
        if (!settings.imageScaleUp) scale = min(scale, 1.0);
        return Center(
          child: SizedBox(width: w * scale, height: h * scale, child: image),
        );
      },
    );
  }
}

/// 透明背景的几种显示方式（官网的「透明背景」）。
Map<String, String> get transparencyBackgrounds => {
  'checker': tr.checkerTheme,
  'checkerLight': tr.checkerLight,
  'checkerDark': tr.checkerDark,
  'none': tr.none,
  'black': tr.black,
  'white': tr.white,
  'gray': tr.gray,
  'red': tr.red,
  'green': tr.green,
  'blue': tr.blue,
};

/// 在图片底下画透明背景。
class TransparencyPainter extends CustomPainter {
  final theme = Palette.current;
  TransparencyPainter(this.mode);

  final String mode;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    (Color, Color)? checker = switch (mode) {
      'checker' => (Palette.panel, Palette.raised),
      'checkerLight' => (const Color(0xFFFFFFFF), const Color(0xFFD9D9D9)),
      'checkerDark' => (const Color(0xFF2A2A2A), const Color(0xFF1A1A1A)),
      _ => null,
    };
    if (checker != null) {
      canvas.drawRect(rect, Paint()..color = checker.$1);
      final odd = Paint()..color = checker.$2;
      const cell = 12.0;
      for (var y = 0; y * cell < size.height; y++) {
        for (var x = 0; x * cell < size.width; x++) {
          if ((x + y).isOdd) {
            canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell, cell).intersect(rect), odd);
          }
        }
      }
      return;
    }
    final color = switch (mode) {
      'black' => const Color(0xFF000000),
      'white' => const Color(0xFFFFFFFF),
      'gray' => const Color(0xFF808080),
      'red' => const Color(0xFFFF0000),
      'green' => const Color(0xFF00FF00),
      'blue' => const Color(0xFF0000FF),
      _ when RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(mode) => Color(
        0xFF000000 | int.parse(mode.substring(1), radix: 16),
      ),
      _ => null,
    };
    if (color != null) canvas.drawRect(rect, Paint()..color = color);
  }

  @override
  bool shouldRepaint(TransparencyPainter old) => old.theme != theme || old.mode != mode;
}

/// 去钉图板 / 回到生成的图的窄条（官网的 go to pin board / go to generation）。
class PinsRail extends StatelessWidget {
  const PinsRail({super.key, required this.toPins, required this.onTap});

  final bool toPins;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final arrow = toPins ? Icons.keyboard_double_arrow_left : Icons.keyboard_double_arrow_right;
    return Tooltip(
      message: toPins ? context.l10n.goToBoard : context.l10n.backToResults,
      child: Material(
        color: Palette.panel,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: Container(
            width: 32,
            height: 150,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Palette.border, width: 0.8),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                Icon(arrow, size: 15, color: Palette.muted),
                Icon(toPins ? Icons.push_pin_outlined : Icons.image_outlined, size: 17),
                Icon(arrow, size: 15, color: Palette.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ErrorToast extends StatelessWidget {
  const _ErrorToast({required this.text, required this.onClose});

  final String text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 560),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
        decoration: BoxDecoration(
          color: Palette.panel,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Palette.danger.withValues(alpha: 0.7), width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 18, color: Palette.dangerText),
            const SizedBox(width: 10),
            Flexible(child: SelectableText(text, style: const TextStyle(fontSize: 14))),
            const SizedBox(width: 4),
            FlatIconButton(
              icon: Icons.close,
              tooltip: context.l10n.close,
              iconSize: 16,
              onPressed: onClose,
            ),
          ],
        ),
      ),
    );
  }
}

/// 一个浮起来的小条：面板色底、细边框。
class _Bar extends StatelessWidget {
  const _Bar({required this.children, this.vertical = false});

  final List<Widget> children;
  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final decoration = BoxDecoration(
      color: Palette.panel,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: Palette.border, width: 0.8),
    );
    if (vertical) {
      return Container(
        width: 44,
        padding: const EdgeInsets.symmetric(vertical: 4),
        decoration: decoration,
        child: Column(mainAxisSize: MainAxisSize.min, children: children),
      );
    }
    return Container(
      height: touchOnly ? 48 : 40,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: decoration,
      child: Row(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

/// 收藏这张图（和图库里的收藏是同一个）。
class _FavoriteButton extends StatelessWidget {
  const _FavoriteButton({required this.favorites, required this.path});

  final ImageFavorites favorites;
  final String? path;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: favorites,
      builder: (context, _) {
        final path = this.path;
        final on = path != null && favorites.isFavoriteFile(path);
        return _BarButton(
          icon: on ? Icons.star : Icons.star_outline,
          tooltip: on ? context.l10n.unfavorite : context.l10n.favorite,
          active: on,
          onPressed: path == null
              ? null
              : () async {
                  if (!await favorites.toggleFavoriteFile(path) && context.mounted) {
                    showMessage(
                      context,
                      on ? context.l10n.unfavoriteFailed : context.l10n.addFavoriteFailed,
                    );
                  }
                },
        );
      },
    );
  }
}

class _BarButton extends StatelessWidget {
  const _BarButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.cost,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final int? cost;
  final bool active;

  /// 在竖着的工具条里：点数放到图标下面。
  static bool _vertical(BuildContext context) =>
      context.findAncestorWidgetOfExactType<_Bar>()?.vertical ?? false;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: onPressed,
        child: Opacity(
          opacity: enabled ? 1 : 0.35,
          child: _vertical(context) || touchOnly
              ? SizedBox(
                  width: touchOnly && MediaQuery.sizeOf(context).width >= 350 ? 44 : 40,
                  height: touchOnly
                      ? 46
                      : cost == null
                      ? 34
                      : 46,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, size: 18, color: active ? Palette.accent : Palette.text),
                      if (cost != null)
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: AnlasAmount('$cost', size: 11),
                          ),
                        ),
                    ],
                  ),
                )
              : Container(
                  height: 32,
                  constraints: const BoxConstraints(minWidth: 34),
                  padding: const EdgeInsets.symmetric(horizontal: 7),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, size: 18, color: active ? Palette.accent : Palette.text),
                      if (cost != null) ...[
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: Palette.inset,
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: AnlasAmount('$cost', size: 12),
                        ),
                      ],
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}

class _BarDivider extends StatelessWidget {
  const _BarDivider({this.vertical = false});

  /// 竖着的工具条里是一条横线。
  final bool vertical;

  @override
  Widget build(BuildContext context) => Container(
    width: vertical ? 20 : 0.8,
    height: vertical ? 0.8 : 20,
    margin: vertical
        ? const EdgeInsets.symmetric(vertical: 4)
        : const EdgeInsets.symmetric(horizontal: 4),
    color: Palette.border,
  );
}

/// 图片区的一条工具条：开头、中间、结尾三段，每组一个按钮框（官网的 viewer bars）。
class _ViewerBar extends StatelessWidget {
  const _ViewerBar({
    required this.controller,
    required this.entry,
    required this.bar,
    required this.vertical,
    required this.viewerWidth,
    required this.mobileToolbar,
    required this.onOpenSettings,
    required this.onBaseReady,
  });

  final GenerateController controller;
  final HistoryEntry? entry;
  final ViewerBar bar;
  final bool vertical;
  final double viewerWidth;
  final bool mobileToolbar;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onBaseReady;

  /// 一个格子里的东西；当前不该显示时为空。
  Widget? _widget(BuildContext context, String id) {
    final c = controller;
    final e = entry;
    final info = viewerWidgetInfo(id);
    if (info == null) return null;
    if (info.hideBelow != null && !vertical && viewerWidth < info.hideBelow!) return null;
    if (id == 'divider') return const _BarDivider();
    if (e == null) return null;
    VoidCallback? idle(VoidCallback f) => c.busy ? null : f;
    Future<void> showBaseIfSaved(Future<bool> changes) async {
      if (await changes && context.mounted && c.selected == e) onBaseReady?.call();
    }

    return switch (id) {
      'actions.enhance' => _BarButton(
        icon: Icons.auto_awesome_outlined,
        tooltip: context.l10n.enhance,
        onPressed: idle(() => showEnhanceDialog(context, c, e)),
      ),
      'actions.variations' => _BarButton(
        icon: Icons.burst_mode_outlined,
        tooltip: context.l10n.variations,
        cost: c.variationsCost(e)?.anlas,
        onPressed: idle(() => confirmVariations(context, c, e)),
      ),
      'actions.upscale' => _BarButton(
        icon: Icons.zoom_out_map,
        tooltip: context.l10n.upscaleFour,
        cost: c.upscaleCostFor(e),
        onPressed: idle(() => confirmUpscale(context, c, e)),
      ),
      'actions.set-init' => _BarButton(
        icon: Icons.add_photo_alternate_outlined,
        tooltip: context.l10n.useAsBase,
        onPressed: idle(() => showBaseIfSaved(c.useAsBaseImage(e))),
      ),
      'actions.edit' => _BarButton(
        icon: Icons.edit_outlined,
        tooltip: context.l10n.editImage,
        onPressed: idle(() async {
          final bytes = await e.readBytes();
          if (context.mounted) await showBaseIfSaved(editInCanvas(context, c, image: bytes));
        }),
      ),
      'actions.inpaint' => _BarButton(
        icon: Icons.brush_outlined,
        tooltip: context.l10n.inpaint,
        onPressed: idle(() async {
          if (await c.useAsBaseImage(e) && context.mounted) {
            await showBaseIfSaved(openInpaintEditor(context, c));
          }
        }),
      ),
      'actions.send-to-tools' when !mobileToolbar => _BarButton(
        icon: Icons.auto_fix_high,
        tooltip: context.l10n.directorTools,
        onPressed: idle(
          () => openDirectorPage(context, c, entry: e, onOpenSettings: onOpenSettings),
        ),
      ),
      'display.resolution' => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Text(
          ['${e.width} × ${e.height}', ?e.tool].join(' · '),
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
      ),
      'display.settings' => _DisplaySettings(controller: c, mobile: mobileToolbar),
      'display.old-compare' =>
        e.original == null
            ? null
            : OriginalButton(
                key: ObjectKey(e),
                held: c.showingOriginal,
                onChanged: c.setShowingOriginal,
                barButton: (icon, tooltip, release) => _BarButton(
                  icon: icon,
                  tooltip: tooltip,
                  active: c.showingOriginal,
                  onPressed: release,
                ),
              ),
      // 钉图旁边多一个「对比」（官网没有）：参照图和当前图分两格看。
      'save.pin' => Flex(
        direction: vertical ? Axis.vertical : Axis.horizontal,
        mainAxisSize: MainAxisSize.min,
        children: [
          _BarButton(
            icon: c.isPinned(e) ? Icons.push_pin : Icons.push_pin_outlined,
            tooltip: c.isPinned(e) ? context.l10n.unpin : context.l10n.pinToBoard,
            active: c.isPinned(e),
            onPressed: () => c.togglePin(e),
          ),
          _BarButton(
            icon: Icons.compare,
            tooltip: c.comparing ? context.l10n.exitCompare : context.l10n.comparePinned,
            active: c.comparing,
            onPressed: c.toggleCompare,
          ),
        ],
      ),
      'save.copy' => _BarButton(
        icon: Icons.copy_outlined,
        tooltip: context.l10n.copyImage,
        onPressed: () => copyImage(context, c, e.readBytes),
      ),
      // 我们生成时已经自动存了文件，所以「下载」旁边多一个「在文件夹中显示」，再加一个收藏（复制一份到收藏文件夹）。
      'save.download' => Flex(
        direction: vertical ? Axis.vertical : Axis.horizontal,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 手机上生成的图已经在相册里了，「另存为」和「在文件夹中显示」换成一个「分享」。
          if (canShareFiles)
            _BarButton(
              icon: Icons.share_outlined,
              tooltip: context.l10n.share,
              onPressed: e.file == null ? null : () => shareImage(context, e.file!, c),
            )
          else ...[
            _BarButton(
              icon: Icons.download_outlined,
              tooltip: withShortcut(context.l10n.saveAs, 'Ctrl+S'),
              onPressed: () => saveEntryAs(context, e, controller),
            ),
            _BarButton(
              icon: Icons.folder_open_outlined,
              tooltip: context.l10n.revealInFolder,
              onPressed: e.file == null ? null : () => revealInExplorer(e.file!.path),
            ),
          ],
          if (c.favorites case final favorites?)
            _FavoriteButton(favorites: favorites, path: e.file?.path),
        ],
      ),
      'save.seed' => e.hasParams ? _SeedWidget(controller: c, entry: e) : null,
      _ => null,
    };
  }

  /// 一组：去掉开头、结尾和连着的分隔线；全空时不画。
  Widget? _group(BuildContext context, List<String> ids) {
    final items = <Widget>[];
    for (final id in ids) {
      final w = _widget(context, id);
      if (w == null) continue;
      if (w is _BarDivider && (items.isEmpty || items.last is _BarDivider)) continue;
      items.add(vertical && w is _BarDivider ? const _BarDivider(vertical: true) : w);
    }
    while (items.isNotEmpty && items.last is _BarDivider) {
      items.removeLast();
    }
    if (items.isEmpty) return null;
    return _Bar(vertical: vertical, children: items);
  }

  List<Widget> _zone(BuildContext context, String zone) => [
    for (final g in bar.zones[zone] ?? const <List<String>>[]) ?_group(context, g),
  ];

  @override
  Widget build(BuildContext context) {
    final start = _zone(context, 'start'),
        center = _zone(context, 'center'),
        end = _zone(context, 'end');
    if (vertical) {
      Widget column(List<Widget> items) =>
          Column(mainAxisSize: MainAxisSize.min, spacing: 6, children: items);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
        child: Column(
          children: [column(start), const Spacer(), column(center), const Spacer(), column(end)],
        ),
      );
    }
    if (touchOnly) {
      // 触屏上保留完整的点击区域。费用排在图标下，超宽才横滑。
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: LayoutBuilder(
          builder: (context, box) {
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: box.maxWidth),
                child: Row(
                  mainAxisAlignment: start.isEmpty && end.isEmpty
                      ? MainAxisAlignment.center
                      : MainAxisAlignment.spaceBetween,
                  spacing: 6,
                  children: [...start, ...center, ...end],
                ),
              ),
            );
          },
        ),
      );
    }
    // 照官网：放不下时默认把放不下的收进「⋯」菜单；工具条设成 wrap 时换行。
    final wrap = bar.overflow == 'wrap';
    Widget zone(List<Widget> items, WrapAlignment align) => wrap
        ? Wrap(
            spacing: 6,
            runSpacing: 6,
            alignment: align,
            crossAxisAlignment: WrapCrossAlignment.center,
            // 一组按钮比整条还宽时缩小一点，不让它溢出。
            children: [for (final i in items) FittedBox(fit: BoxFit.scaleDown, child: i)],
          )
        : _OverflowZone(items: items, align: align);
    Widget row;
    if (start.isEmpty && end.isEmpty) {
      row = wrap
          ? Center(child: zone(center, WrapAlignment.center))
          : zone(center, WrapAlignment.center);
    } else {
      row = Row(
        children: [
          Expanded(
            child: Align(alignment: Alignment.centerLeft, child: zone(start, WrapAlignment.start)),
          ),
          if (center.isNotEmpty) ...[
            const SizedBox(width: 6),
            if (wrap)
              zone(center, WrapAlignment.center)
            else
              Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: center),
            const SizedBox(width: 6),
          ],
          Expanded(
            child: Align(alignment: Alignment.centerRight, child: zone(end, WrapAlignment.end)),
          ),
        ],
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 64),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Align(alignment: Alignment.center, child: row),
      ),
    );
  }
}

/// 「复用种子」：点击填入种子，右键复制。左边多一个「复用参数」。
class _SeedWidget extends StatelessWidget {
  const _SeedWidget({required this.controller, required this.entry});

  final GenerateController controller;
  final HistoryEntry entry;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final e = entry;
    void copySeed() {
      Clipboard.setData(ClipboardData(text: '${e.seed}'));
      showMessage(context, context.l10n.copiedSeed(e.seed));
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _BarButton(
          icon: Icons.tune,
          tooltip: context.l10n.reuseWithoutSeed,
          onPressed: () => c.reuse(e),
        ),
        GestureDetector(
          onSecondaryTap: copySeed,
          // 手机上没有右键：长按复制，不弹提示（长按本来是弹提示的手势）。
          child: Tooltip(
            message: touchOnly ? '' : context.l10n.seedHint,
            child: InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: () => c.reuse(e, reuseParams: false, reuseSeed: true),
              onLongPress: touchOnly ? copySeed : null,
              child: SizedBox(
                height: 32,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: EdgeInsets.only(left: 6, right: 6),
                      child: Icon(Icons.spa_outlined, size: 15, color: Palette.muted),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Text(
                        '${e.seed}',
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 官网图片区的「显示设置」：小图放不放大；V5 还能选透明的地方垫什么底。
class _DisplaySettings extends StatelessWidget {
  const _DisplaySettings({required this.controller, required this.mobile});

  final GenerateController controller;
  final bool mobile;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final s = c.settings;
    return MenuAnchor(
      alignmentOffset: const Offset(0, -4),
      menuChildren: [
        CheckboxMenuButton(
          value: s.imageScaleUp,
          onChanged: (v) {
            s.imageScaleUp = v ?? true;
            c.settingsChanged();
          },
          child: Text(context.l10n.enlargeSmallImages),
        ),
        if (c.params.model.hasTransparentBackground)
          SubmenuButton(
            menuChildren: [
              for (final e in transparencyBackgrounds.entries)
                RadioMenuButton<String>(
                  value: e.key,
                  groupValue: s.transparencyBackground,
                  onChanged: (v) {
                    s.transparencyBackground = v!;
                    c.settingsChanged();
                  },
                  child: Text(e.value),
                ),
              MenuItemButton(
                onPressed: () => _pickColor(context),
                child: Text(
                  s.transparencyBackground.startsWith('#')
                      ? context.l10n.customColorValue(s.transparencyBackground)
                      : context.l10n.customColor,
                ),
              ),
            ],
            child: Text(context.l10n.transparentBackground),
          ),
      ],
      builder: (context, menu, _) => _BarButton(
        icon: mobile ? Icons.visibility_outlined : Icons.settings_outlined,
        tooltip: mobile ? context.l10n.imageDisplaySettings : context.l10n.displaySettings,
        active: menu.isOpen,
        onPressed: () => GenerationShortcuts.toggleMenu(context, menu),
      ),
    );
  }

  Future<void> _pickColor(BuildContext context) async {
    final s = controller.settings;
    final text = TextEditingController(
      text: s.transparencyBackground.startsWith('#') ? s.transparencyBackground : '#808080',
    );
    final hex = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr.transparencyColor),
        content: TextField(
          controller: text,
          autofocus: true,
          decoration: const InputDecoration(hintText: '#RRGGBB'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr.cancel)),
          FilledButton(
            onPressed: () => Navigator.pop(context, text.text.trim()),
            child: Text(tr.confirm),
          ),
        ],
      ),
    );
    text.dispose();
    if (hex == null) return;
    final value = hex.startsWith('#') ? hex : '#$hex';
    if (!RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) {
      if (context.mounted) showMessage(context, tr.hexColorHint);
      return;
    }
    s.transparencyBackground = value.toUpperCase();
    controller.settingsChanged();
  }
}

/// 一段工具条：放得下就一排摆开，放不下的收进最后的「⋯」按钮里（官网的 overflow: menu）。
class _OverflowZone extends StatefulWidget {
  const _OverflowZone({required this.items, required this.align});

  final List<Widget> items;
  final WrapAlignment align;

  @override
  State<_OverflowZone> createState() => _OverflowZoneState();
}

class _OverflowZoneState extends State<_OverflowZone> {
  /// 上次画的时候放下了几段（画的时候算出来，点「⋯」时用）。
  final _visible = ValueNotifier<int>(0);

  @override
  void dispose() {
    _visible.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) return const SizedBox();
    final more = MenuAnchor(
      alignmentOffset: const Offset(0, 4),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(Palette.raised),
        padding: WidgetStatePropertyAll(EdgeInsets.all(8)),
      ),
      menuChildren: [
        StatefulBuilder(
          builder: (context, _) => ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: min(360, MediaQuery.sizeOf(context).width - 24).toDouble(),
            ),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                // 一组按钮比菜单还宽时缩小一点放进去。
                for (final item in items.sublist(_visible.value.clamp(0, items.length)))
                  FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: item),
              ],
            ),
          ),
        ),
      ],
      builder: (context, menu, _) => _Bar(
        children: [
          _BarButton(
            icon: Icons.more_horiz,
            tooltip: context.l10n.more,
            onPressed: () => GenerationShortcuts.toggleMenu(context, menu),
          ),
        ],
      ),
    );
    return SizedBox(
      height: 40,
      child: Flow(
        delegate: _OverflowDelegate(visible: _visible, align: widget.align, count: items.length),
        children: [...items, more],
      ),
    );
  }
}

class _OverflowDelegate extends FlowDelegate {
  _OverflowDelegate({required this.visible, required this.align, required this.count});

  final ValueNotifier<int> visible;
  final WrapAlignment align;
  final int count;
  static const _gap = 6.0;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints(maxHeight: constraints.maxHeight);

  @override
  void paintChildren(FlowPaintingContext context) {
    final width = context.size.width;
    final widths = [for (var i = 0; i < count; i++) context.getChildSize(i)!.width];
    final moreWidth = context.getChildSize(count)!.width;
    final total = widths.fold(0.0, (a, w) => a + w) + _gap * (count - 1);
    var shown = count;
    var used = total;
    if (total > width) {
      shown = 0;
      used = 0;
      for (final w in widths) {
        final next = used + (shown > 0 ? _gap : 0) + w;
        if (next + _gap + moreWidth > width) break;
        used = next;
        shown++;
      }
      used += (shown > 0 ? _gap : 0) + moreWidth;
    }
    visible.value = shown;
    var x = switch (align) {
      WrapAlignment.end => width - used,
      WrapAlignment.center => (width - used) / 2,
      _ => 0.0,
    };
    x = max(x, 0);
    void paint(int i) {
      final size = context.getChildSize(i)!;
      context.paintChild(
        i,
        transform: Matrix4.translationValues(x, (context.size.height - size.height) / 2, 0),
      );
      x += size.width + _gap;
    }

    for (var i = 0; i < shown; i++) {
      paint(i);
    }
    if (shown < count) paint(count);
  }

  @override
  bool shouldRepaint(_OverflowDelegate old) => true;

  @override
  bool shouldRelayout(_OverflowDelegate old) => old.count != count;
}

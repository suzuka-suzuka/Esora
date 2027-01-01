import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/generation.dart';
import '../../app/palette.dart';
import '../../core/image_store.dart';
import '../../core/local_image.dart';
import '../../core/save_location.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
import 'import_flow.dart';
import 'widgets.dart';

String _thumbTip(HistoryEntry e, bool director) {
  if (touchOnly) return '';
  if (director) return e.reusableTool == null ? '' : tr.historyDirectorShortcut;
  return e.hasParams ? tr.historyReuseShortcut : '';
}

Future<bool> _confirm(BuildContext context, String title, String text, String button) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr.neverMind)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(button)),
        ],
      ),
    ) ==
    true;

/// 官网的「下载 ZIP」：选中了几张时下载选中的，否则下载全部。每个包最多 250 张。
/// 变体那批里的原图和官网一样跳过（原来那张已经在里面了）。
Future<void> downloadHistoryZip(BuildContext context, GenerateController c) async {
  final selected = c.historySelection.isNotEmpty;
  final entries = [
    for (final e in c.history)
      if ((!selected || c.historySelection.contains(e)) && !e.variationOriginal) e,
  ];
  if (entries.isEmpty) return;
  final ok = await _confirm(
    context,
    selected ? tr.downloadSelectedTitle : tr.downloadAllTitle,
    selected ? tr.downloadZipHint(entries.length) : tr.largeZipWarning,
    tr.downloadZip,
  );
  if (!ok || !context.mounted) return;
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final base =
      'Esora-images_(${now.year}-${two(now.month)}-${two(now.day)}_'
      '${two(now.hour)}-${two(now.minute)}-${two(now.second)})';
  final count = (entries.length / 250).ceil();
  String? folder;
  String? single;
  if (count == 1) {
    single = await chooseSaveLocation(
      suggestedName: '${base}_1-of-1.zip',
      acceptedTypeGroups: [
        XTypeGroup(label: tr.archive, extensions: ['zip']),
      ],
    );
    if (single == null) return;
  } else {
    folder = await chooseSaveFolder(confirmButtonText: tr.saveHere);
    if (folder == null) return;
  }
  if (context.mounted) showMessage(context, tr.packingImages(entries.length, count));
  try {
    final zips = await c.zipEntries(entries);
    for (final (i, zip) in zips.indexed) {
      final path = single ?? '$folder${Platform.pathSeparator}${base}_${i + 1}-of-$count.zip';
      await File(path).writeAsBytes(zip, flush: true);
      await savedFile(path);
    }
    if (context.mounted) {
      showMessage(context, Platform.isAndroid ? tr.savedToDownloads : tr.imagesDownloaded);
    }
  } on FormatException {
    if (context.mounted) showMessage(context, tr.cleanCopyFailed);
  } on FileSystemException catch (e) {
    if (context.mounted) showMessage(context, tr.saveFailed(e.message));
  }
}

/// 历史栏：桌面竖排或横排，手机整页用方格，矮横屏横排。
class HistoryPanel extends StatefulWidget {
  const HistoryPanel({
    super.key,
    required this.controller,
    this.horizontal = false,
    this.onCollapse,
    this.onSelected,
    this.onReused,
    this.directorMode = false,
  });

  final GenerateController controller;
  final bool horizontal;
  final VoidCallback? onCollapse;

  /// 手机整页模式下，点图后回看大图。单纯关闭仍用 onCollapse，返回之前的面板。
  final VoidCallback? onSelected;

  /// 导演工具复用设置后展开参数区。
  final VoidCallback? onReused;

  /// 在导演工具页里：Ctrl+点击复用工具设置，不复用生成参数（官网也是）。
  final bool directorMode;

  @override
  State<HistoryPanel> createState() => _HistoryPanelState();
}

class _HistoryPanelState extends State<HistoryPanel> {
  final _scroll = ScrollController();
  int? _seen;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 出了新图：没锁定滚动时滚到最新（官网的自动滚动）。
  void _follow(bool horizontal) {
    final c = widget.controller;
    // 手机上收起历史时列表会销毁。重开时只在有新批次且未锁定时回到开头。
    final storage = widget.onSelected == null ? null : PageStorage.maybeOf(context);
    final id = ('history-added', widget.directorMode, horizontal);
    final seen = storage == null ? _seen : storage.readState(context, identifier: id);
    if (c.historyAdded == seen) return;
    _seen = c.historyAdded;
    storage?.writeState(context, _seen, identifier: id);
    if (seen == null || c.settings.historyScrollLock) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _deleteSelected() async {
    final c = widget.controller;
    final selected = c.historySelection.isNotEmpty;
    final ok = await _confirm(
      context,
      selected ? tr.removeSelectedTitle : tr.clearHistoryTitle,
      selected ? tr.removeSelectedHint(c.historySelection.length) : tr.clearHistoryHint,
      selected ? tr.removeSelected : tr.clearHistory,
    );
    if (!ok) return;
    if (selected) {
      c.removeEntries(c.historySelection.toList());
    } else {
      c.clearHistory();
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final window = MediaQuery.sizeOf(context);
    // 矮横屏按可用高度展示整张图，沿水平方向翻阅。
    final horizontal =
        widget.horizontal ||
        (widget.onSelected != null && window.width > window.height && window.height < 540);
    final onCollapse = widget.onCollapse;
    _follow(horizontal);
    final history = controller.history;
    final selecting = controller.historySelection.isNotEmpty;
    final lock = controller.settings.historyScrollLock;
    // 官网生成一开始就把这批放进历史（还没图时是空格子），点它回去看生成中的那批。
    final pending = controller.pendingBatch && !widget.directorMode ? 1 : 0;
    final following = pending == 1 && controller.followingGeneration;
    final phone = widget.onSelected != null;
    final grid = phone && !horizontal;
    final key = phone ? PageStorageKey(('history', widget.directorMode, horizontal)) : null;
    final count = history.length + pending;
    const gap = 8.0;
    const padding = EdgeInsets.all(gap);

    // 新批次插在最前面，让已加载的图和还在解码的图都跟着记录移动。
    // 变体里的原图和旧记录会共用文件，所以用记录本身区分。
    int? indexOf(Key key) {
      if (key == const ValueKey('pending')) return pending == 1 ? 0 : null;
      if (key is! ValueKey<HistoryEntry>) return null;
      final index = history.indexOf(key.value);
      return index < 0 ? null : index + pending;
    }

    Widget item(BuildContext context, int i) {
      if (i < pending) {
        return _PendingThumb(
          key: const ValueKey('pending'),
          controller: controller,
          selected: following,
          onSelected: widget.onSelected,
        );
      }
      final e = history[i - pending];
      return _Thumb(
        key: ValueKey(e),
        controller: controller,
        entry: e,
        tile: grid,
        selected: !following && e == controller.selected,
        checked: controller.historySelection.contains(e),
        directorMode: widget.directorMode,
        onSelected: widget.onSelected,
        onReused: phone ? widget.onReused ?? onCollapse : null,
      );
    }

    final list = grid
        ? LayoutBuilder(
            builder: (context, box) {
              final width = box.maxWidth - padding.horizontal;
              return GridView.builder(
                key: key,
                controller: _scroll,
                padding: padding,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: max(3, (width + gap) ~/ 128),
                  crossAxisSpacing: gap,
                  mainAxisSpacing: gap,
                ),
                itemCount: count,
                findChildIndexCallback: indexOf,
                itemBuilder: item,
              );
            },
          )
        : ListView.separated(
            key: key,
            controller: _scroll,
            scrollDirection: horizontal ? Axis.horizontal : Axis.vertical,
            padding: padding,
            itemCount: count,
            findItemIndexCallback: indexOf,
            separatorBuilder: (_, _) => const SizedBox.square(dimension: gap),
            itemBuilder: item,
          );

    if (phone) {
      return Material(
        color: Palette.panel,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 14, right: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      selecting
                          ? context.l10n.selectedImages(controller.historySelection.length)
                          : context.l10n.history,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (history.isNotEmpty) ...[
                    if (selecting)
                      FlatIconButton(
                        size: 44,
                        icon: Icons.deselect,
                        tooltip: context.l10n.deselect,
                        onPressed: controller.clearHistorySelection,
                      )
                    else
                      FlatIconButton(
                        size: 44,
                        icon: lock ? Icons.lock_outline : Icons.lock_open,
                        color: lock ? Palette.accent : Palette.muted,
                        tooltip: lock ? context.l10n.autoScroll : context.l10n.lockScroll,
                        onPressed: () {
                          controller.settings.historyScrollLock = !lock;
                          controller.settingsChanged();
                        },
                      ),
                    FlatIconButton(
                      size: 44,
                      icon: Icons.download_outlined,
                      tooltip: selecting ? context.l10n.zipSelected : context.l10n.zipAll,
                      onPressed: () => downloadHistoryZip(context, controller),
                    ),
                    FlatIconButton(
                      size: 44,
                      icon: Icons.delete_outline,
                      tooltip: selecting
                          ? context.l10n.removeSelectedKeepFiles
                          : context.l10n.clearKeepFiles,
                      onPressed: _deleteSelected,
                    ),
                  ],
                  FlatIconButton(
                    size: 48,
                    iconSize: 22,
                    icon: Icons.close,
                    tooltip: context.l10n.closeHistory,
                    onPressed: onCollapse,
                  ),
                ],
              ),
            ),
            const Divider(),
            if (controller.hasPins && !widget.directorMode)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
                child: _PinsButton(controller: controller, onSelected: widget.onSelected),
              ),
            Expanded(child: list),
          ],
        ),
      );
    }

    if (horizontal) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: Palette.panel,
          border: Border(top: BorderSide(color: Palette.border, width: 0.8)),
        ),
        child: list,
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Palette.panel,
        border: Border(left: BorderSide(color: Palette.border, width: 0.8)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onCollapse,
            child: SizedBox(
              height: 40,
              child: Padding(
                padding: const EdgeInsets.only(left: 12, right: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: selecting
                            ? Text(
                                context.l10n.selectedCount(controller.historySelection.length),
                                style: TextStyle(fontSize: 12, color: Palette.accent),
                              )
                            : Text(
                                context.l10n.history,
                                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                              ),
                      ),
                    ),
                    if (onCollapse != null)
                      Icon(Icons.chevron_right, size: 20, color: Palette.muted),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                if (selecting)
                  FlatIconButton(
                    icon: Icons.close,
                    iconSize: 14,
                    size: 28,
                    tooltip: context.l10n.deselect,
                    onPressed: controller.clearHistorySelection,
                  )
                else
                  FlatIconButton(
                    icon: lock ? Icons.lock : Icons.lock_open,
                    iconSize: 14,
                    size: 28,
                    color: lock ? Palette.accent : Palette.faint,
                    tooltip: context.l10n.lockScrollHint,
                    onPressed: () {
                      controller.settings.historyScrollLock = !lock;
                      controller.settingsChanged();
                    },
                  ),
                FlatIconButton(
                  icon: Icons.download_outlined,
                  iconSize: 15,
                  size: 28,
                  tooltip: selecting ? context.l10n.zipSelected : context.l10n.zipAll,
                  onPressed: history.isEmpty ? null : () => downloadHistoryZip(context, controller),
                ),
                FlatIconButton(
                  icon: Icons.delete_outline,
                  iconSize: 15,
                  size: 28,
                  tooltip: selecting
                      ? context.l10n.removeSelectedKeepFiles
                      : context.l10n.clearKeepFiles,
                  onPressed: history.isEmpty ? null : _deleteSelected,
                ),
              ],
            ),
          ),
          // 官网钉了图以后历史最上面多一个「钉图」入口，点了看钉图板。
          if (controller.hasPins)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
              child: _PinsButton(controller: controller),
            ),
          Expanded(child: list),
          if (canOpenFolders)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 10),
              child: SquareButton(
                icon: Icons.folder_open_outlined,
                tooltip: context.l10n.openImageFolder,
                onPressed: () => openFolder(controller.imageStore.root),
              ),
            ),
        ],
      ),
    );
  }
}

class _PinsButton extends StatelessWidget {
  const _PinsButton({required this.controller, this.onSelected});

  final VoidCallback? onSelected;

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final on = c.viewingPins;
    return Tooltip(
      message: on ? context.l10n.backToResults : context.l10n.openBoard,
      child: Material(
        color: on ? Palette.raised : Colors.transparent,
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: () {
            c.showPinBoard(!on);
            onSelected?.call();
          },
          child: Container(
            height: onSelected == null ? 28 : 42,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: on ? Palette.text : Palette.border, width: 0.8),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.push_pin_outlined, size: 14),
                const SizedBox(width: 6),
                Text(context.l10n.pin, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                const SizedBox(width: 6),
                Text(
                  '${c.activeBoard.pins.length}',
                  style: TextStyle(fontSize: 12, color: Palette.muted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 生成中那批的占位格：和官网一样还没出图时中间一个加载图标；多张时左上角标张数。
class _PendingThumb extends StatelessWidget {
  const _PendingThumb({
    super.key,
    required this.controller,
    required this.selected,
    this.onSelected,
  });

  final VoidCallback? onSelected;

  final GenerateController controller;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () {
          c.followGeneration();
          onSelected?.call();
        },
        child: AspectRatio(
          aspectRatio: c.pendingWidth / c.pendingHeight,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Palette.inset,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: selected ? Palette.accent : Colors.transparent, width: 2),
            ),
            child: Stack(
              children: [
                const Center(child: LoadingRings()),
                if (c.pendingCount > 1)
                  Positioned(
                    left: 4,
                    top: 4,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Palette.background.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                        child: Text('×${c.pendingCount}', style: const TextStyle(fontSize: 11)),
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

/// 官网历史栏里生成中那格的加载图标：24×24 里两个同心的半圈在转。
/// 外圈 4 粗、白色（75%），0.8 秒一圈；内圈 3 粗、浅金色（60%），0.7 秒一圈，晚 0.2 秒。
class LoadingRings extends StatefulWidget {
  const LoadingRings({super.key});

  @override
  State<LoadingRings> createState() => _LoadingRingsState();
}

class _LoadingRingsState extends State<LoadingRings> with SingleTickerProviderStateMixin {
  // 5.6 秒正好是 0.8 和 0.7 的整数倍，循环接得上。
  late final _spin = AnimationController(vsync: this, duration: const Duration(milliseconds: 5600))
    ..repeat();

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      SizedBox.square(dimension: 24, child: CustomPaint(painter: _RingsPainter(_spin)));
}

class _RingsPainter extends CustomPainter {
  final theme = Palette.current;
  _RingsPainter(this.spin) : super(repaint: spin);

  final Animation<double> spin;

  // 官网每圈的缓动 cubic-bezier(0.46, 0.26, 0.68, 0.81)。
  static const _curve = Cubic(0.46, 0.26, 0.68, 0.81);

  @override
  void paint(Canvas canvas, Size size) {
    final t = spin.value * 5.6;
    double turn(double period, double delay) => _curve.transform(((t - delay) % period) / period);
    final center = size.center(Offset.zero);
    final outer = size.shortestSide / 2;
    _ring(canvas, center, outer, 4, Palette.text.withValues(alpha: 0.75), turn(0.8, 0));
    _ring(canvas, center, outer - 2, 3, Palette.accent.withValues(alpha: 0.6), turn(0.7, 0.2));
  }

  /// CSS 圆框只给上边和右边上色：从左上斜角顺时针到右下斜角的半圈，跟着 [turn] 转。
  void _ring(Canvas canvas, Offset center, double outer, double width, Color color, double turn) {
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: outer - width / 2),
      -3 * pi / 4 + turn * 2 * pi,
      pi,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_RingsPainter old) => old.theme != theme || old.spin != spin;
}

const historyThumbWidth = 240;
const _tileWidths = [historyThumbWidth, 384, 576];

// 方格最宽不到 163，按 3.5 倍屏分档，竖图只算实际占用的宽度。
ImageProvider historyThumbImage(HistoryEntry e, [double? tilePixels]) {
  if (tilePixels == null) {
    return LocalImageProvider(path: e.file?.path, bytes: e.bytes, width: historyThumbWidth);
  }
  final width = tilePixels * min(1.0, e.width / e.height);
  final bucket = _tileWidths.firstWhere((w) => w >= width, orElse: () => _tileWidths.last);
  return _tileImage(e, bucket);
}

ImageProvider _tileImage(HistoryEntry e, int width) {
  final source = e.image;
  // Windows 本地文件由 CPU 缩放，其他图片直接给引擎指定解码尺寸。
  if (source is LocalImageProvider) {
    return LocalImageProvider(path: source.path, width: width, height: _tileWidths.last);
  }
  return ResizeImage(source, width: width, height: _tileWidths.last, policy: ResizeImagePolicy.fit);
}

// 点开历史图时，原图解好前先显示已经加载的方格，不额外请求缩略图。
Image? cachedHistoryThumb(HistoryEntry e, {FilterQuality quality = FilterQuality.medium}) {
  for (final width in _tileWidths.reversed) {
    final thumb = _tileImage(e, width);
    // 本地文件和内存图的 obtainKey 都同步返回，ResizeImage 的缓存键包含尺寸。
    var cached = false;
    thumb.obtainKey(ImageConfiguration.empty).then((key) {
      cached = imageCache.statusForKey(key).tracked;
    });
    if (cached) {
      return Image(
        image: thumb,
        fit: BoxFit.fill,
        filterQuality: quality,
        errorBuilder: (_, _, _) => const SizedBox.expand(),
      );
    }
  }
  return null;
}

enum _HistoryAction { reuse, seed, both, tool, select, remove }

class _Thumb extends StatefulWidget {
  const _Thumb({
    super.key,
    required this.controller,
    required this.entry,
    required this.tile,
    required this.selected,
    this.checked = false,
    this.directorMode = false,
    this.onSelected,
    this.onReused,
  });

  final GenerateController controller;
  final HistoryEntry entry;
  final bool tile;
  final bool selected;
  final bool directorMode;

  final VoidCallback? onSelected;
  final VoidCallback? onReused;

  /// 多选里选中了。
  final bool checked;

  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  bool _hover = false;
  int _retry = 0;

  Future<void> _remove() async {
    final e = widget.entry;
    if (await _confirm(context, tr.removeImageTitle, tr.removeImageHint, tr.deleteItem) &&
        mounted) {
      widget.controller.removeFromHistory(e);
    }
  }

  Future<void> _actions() async {
    final e = widget.entry;
    final c = widget.controller;
    Widget item(BuildContext sheet, _HistoryAction action, IconData icon, String text) => ListTile(
      leading: Icon(icon, size: 22),
      title: Text(text),
      onTap: () => Navigator.pop(sheet, action),
    );
    final action = await showModalBottomSheet<_HistoryAction>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Palette.panel,
      showDragHandle: true,
      builder: (context) => SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          children: [
            if (widget.directorMode) ...[
              if (e.reusableTool != null)
                item(context, _HistoryAction.tool, Icons.tune, tr.reuseTool),
            ] else if (e.hasParams) ...[
              item(context, _HistoryAction.reuse, Icons.tune, tr.reuseWithoutSeed),
              item(context, _HistoryAction.seed, Icons.casino_outlined, tr.reuseSeedOnly),
              item(context, _HistoryAction.both, Icons.restore, tr.reuseWithSeed),
            ],
            item(context, _HistoryAction.select, Icons.checklist, tr.multiSelect),
            item(context, _HistoryAction.remove, Icons.delete_outline, tr.removeFromHistory),
          ],
        ),
      ),
    );
    if (!mounted || !c.history.contains(e)) return;
    switch (action) {
      case _HistoryAction.reuse || _HistoryAction.seed || _HistoryAction.both:
        c.reuse(
          e,
          reuseParams: action != _HistoryAction.seed,
          reuseSeed: action != _HistoryAction.reuse,
        );
        final what = switch (action) {
          _HistoryAction.reuse => tr.parameters,
          _HistoryAction.seed => tr.seed,
          _ => tr.parametersAndSeed,
        };
        showMessage(context, tr.reusedFromImage(what));
        widget.onReused?.call();
      case _HistoryAction.tool:
        if (c.copyToolSettings(e)) widget.onReused?.call();
      case _HistoryAction.select:
        c.toggleHistorySelection(e);
      case _HistoryAction.remove:
        await _remove();
      case null:
        return;
    }
  }

  void _onTap() {
    if ((touchOnly || widget.onSelected != null) && widget.controller.historySelection.isNotEmpty) {
      widget.controller.toggleHistorySelection(widget.entry);
      return;
    }
    final keys = HardwareKeyboard.instance;
    final ctrl = keys.isControlPressed;
    final shift = keys.isShiftPressed;
    final e = widget.entry;
    // 官网：Alt 加 Ctrl 点击加减一张，Alt 加 Shift 点击选一段。
    if (keys.isAltPressed && (ctrl || shift)) {
      widget.controller.toggleHistorySelection(e, range: shift);
      return;
    }
    if (widget.directorMode) {
      if (ctrl) {
        widget.controller.copyToolSettings(e);
      } else {
        widget.controller.select(e);
        widget.onSelected?.call();
      }
      return;
    }
    if (!ctrl && !shift) {
      widget.controller.select(e);
      widget.onSelected?.call();
      return;
    }
    if (!e.hasParams) {
      showMessage(context, tr.noReusableParameters);
      return;
    }
    widget.controller.reuse(e, reuseParams: ctrl, reuseSeed: shift);
    final what = ctrl && shift
        ? tr.parametersAndSeed
        : ctrl
        ? tr.parameters
        : tr.seed;
    showMessage(context, tr.reusedFromImage(what));
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    final c = widget.controller;
    final removeSize = widget.tile
        ? 28.0
        : widget.onSelected == null
        ? 22.0
        : 36.0;

    Widget badge(Widget child) => DecoratedBox(
      decoration: BoxDecoration(
        color: Palette.background.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1), child: child),
    );

    // 手机上长按会弹悬停提示，提示里全是键盘操作，不显示。
    return Tooltip(
      message: _thumbTip(e, widget.directorMode),
      waitDuration: const Duration(milliseconds: 900),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: _onTap,
          onLongPress: widget.onSelected == null && !touchOnly
              ? null
              : c.historySelection.isEmpty
              ? _actions
              : () => c.toggleHistorySelection(e, range: true),
          child: AspectRatio(
            aspectRatio: widget.tile ? 1 : e.width / e.height,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final width = box.maxWidth * MediaQuery.devicePixelRatioOf(context);
                      final image = widget.tile
                          ? historyThumbImage(e, width)
                          : width > historyThumbWidth * 1.25
                          ? e.image
                          : historyThumbImage(e);
                      return Image(
                        key: ValueKey(_retry),
                        image: image,
                        fit: widget.tile ? BoxFit.contain : BoxFit.cover,
                        frameBuilder: (_, child, frame, _) {
                          if (frame != null && !widget.tile) return child;
                          return ColoredBox(
                            color: Palette.inset,
                            child: frame != null
                                ? child
                                : Center(child: Icon(Icons.image_outlined, color: Palette.faint)),
                          );
                        },
                        errorBuilder: (_, _, _) => ColoredBox(
                          color: Palette.raised,
                          child: Center(
                            child: FlatIconButton(
                              icon: Icons.refresh,
                              tooltip: context.l10n.retryImage,
                              onPressed: () {
                                image.evict();
                                setState(() => _retry++);
                              },
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: widget.selected ? Palette.accent : Colors.transparent,
                        width: 2,
                      ),
                    ),
                  ),
                ),
                if (e.variationOriginal || e.batchSize > 1)
                  Positioned(
                    left: 4,
                    top: 4,
                    right: widget.tile ? removeSize + 7 : null,
                    child: FittedBox(
                      alignment: Alignment.topLeft,
                      fit: BoxFit.scaleDown,
                      child: badge(
                        Text(
                          e.variationOriginal ? context.l10n.sourceImage : '×${e.batchSize}',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                    ),
                  ),
                if (!e.variationOriginal && (e.action != GenerateAction.generate || e.tool != null))
                  Positioned(
                    left: 4,
                    bottom: 4,
                    child: badge(
                      Icon(
                        e.tool != null
                            ? Icons.auto_fix_high
                            : e.action == GenerateAction.infill
                            ? Icons.brush_outlined
                            : Icons.edit_outlined,
                        size: 12,
                      ),
                    ),
                  ),
                if (widget.checked)
                  IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Palette.accent.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: Palette.accent.withValues(alpha: 0.7),
                          width: 1.5,
                        ),
                      ),
                      child: Align(
                        alignment: Alignment.topRight,
                        child: Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(Icons.check_circle, size: 16, color: Palette.accent),
                        ),
                      ),
                    ),
                  ),
                if (c.isPinned(e))
                  Positioned(
                    right: 4,
                    bottom: 4,
                    child: Icon(Icons.push_pin, size: 14, color: Palette.accent),
                  ),
                // 手机上没有悬停，选中的那张显示删除按钮。
                if ((_hover || ((touchOnly || widget.onSelected != null) && c.selected == e)) &&
                    c.historySelection.isEmpty)
                  Positioned(
                    right: 3,
                    top: 3,
                    child: Material(
                      color: Palette.background.withValues(alpha: 0.85),
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: _remove,
                        child: SizedBox.square(
                          dimension: removeSize,
                          child: const Icon(Icons.close, size: 16),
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

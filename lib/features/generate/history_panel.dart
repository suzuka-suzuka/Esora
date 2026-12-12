import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/generation.dart';
import '../../app/palette.dart';
import '../../core/image_store.dart';
import '../../core/local_image.dart';
import 'generate_controller.dart';
import 'import_flow.dart';
import 'widgets.dart';

const _thumbTip =
    'Ctrl+点击：复用参数（不含种子）\n'
    'Shift+点击：复用种子\n'
    'Ctrl+Alt+点击：多选；Shift+Alt+点击：选一段';

Future<bool> _confirm(BuildContext context, String title, String text, String button) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('算了')),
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
    selected ? '下载选中的图片？' : '下载全部图片？',
    selected ? '会把选中的 ${entries.length} 张打成 ZIP 下载。' : '图片很多时可能要等一会儿，也可能失败。',
    '下载 ZIP',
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
    single = (await getSaveLocation(
      suggestedName: '${base}_1-of-1.zip',
      acceptedTypeGroups: const [
        XTypeGroup(label: '压缩包', extensions: ['zip']),
      ],
    ))?.path;
    if (single == null) return;
  } else {
    folder = await getDirectoryPath(confirmButtonText: '存到这里');
    if (folder == null) return;
  }
  if (context.mounted) showMessage(context, '正在打包 ${entries.length} 张图（$count 个 ZIP）…');
  try {
    final zips = await c.zipEntries(entries);
    for (final (i, zip) in zips.indexed) {
      final path = single ?? '$folder${Platform.pathSeparator}${base}_${i + 1}-of-$count.zip';
      await File(path).writeAsBytes(zip, flush: true);
    }
    if (context.mounted) showMessage(context, '图片已下载');
  } on FileSystemException catch (e) {
    if (context.mounted) showMessage(context, '保存失败：${e.message}');
  }
}

/// 右侧历史栏（竖排）；窄窗口时放在图片下面（横排）。
class HistoryPanel extends StatefulWidget {
  const HistoryPanel({
    super.key,
    required this.controller,
    this.horizontal = false,
    this.onCollapse,
    this.directorMode = false,
  });

  final GenerateController controller;
  final bool horizontal;
  final VoidCallback? onCollapse;

  /// 在导演工具页里：Ctrl+点击复用工具设置，不复用生成参数（官网也是）。
  final bool directorMode;

  @override
  State<HistoryPanel> createState() => _HistoryPanelState();
}

class _HistoryPanelState extends State<HistoryPanel> {
  final _scroll = ScrollController();
  late int _seen = widget.controller.historyAdded;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 出了新图：没锁定滚动时滚到最新（官网的自动滚动）。
  void _follow() {
    final c = widget.controller;
    if (c.historyAdded == _seen) return;
    _seen = c.historyAdded;
    if (c.settings.historyScrollLock) return;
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
      selected ? '删掉选中的图？' : '清空历史？',
      selected
          ? '从历史里删掉选中的 ${c.historySelection.length} 张图（文件保留在图片文件夹里）。'
          : '确定要清空历史吗？图片文件会保留在图片文件夹里。',
      selected ? '删掉选中的' : '清空历史',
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
    final horizontal = widget.horizontal;
    final onCollapse = widget.onCollapse;
    _follow();
    final history = controller.history;
    final selecting = controller.historySelection.isNotEmpty;
    final lock = controller.settings.historyScrollLock;
    // 官网生成一开始就把这批放进历史（还没图时是空格子），点它回去看生成中的那批。
    final pending = controller.pendingBatch && !widget.directorMode ? 1 : 0;
    final following = pending == 1 && controller.followingGeneration;
    final list = ListView.separated(
      controller: _scroll,
      scrollDirection: horizontal ? Axis.horizontal : Axis.vertical,
      padding: const EdgeInsets.all(8),
      itemCount: history.length + pending,
      // 新批次插在最前面，让已加载的图和还在解码的图都跟着记录移动。
      // 变体里的原图和旧记录会共用文件，所以用记录本身区分。
      findItemIndexCallback: (key) {
        if (key == const ValueKey('pending')) return pending == 1 ? 0 : null;
        if (key is! ValueKey<HistoryEntry>) return null;
        final index = history.indexOf(key.value);
        return index < 0 ? null : index + pending;
      },
      separatorBuilder: (_, _) => const SizedBox(width: 8, height: 8),
      itemBuilder: (_, i) {
        if (i < pending) {
          return _PendingThumb(
            key: const ValueKey('pending'),
            controller: controller,
            selected: following,
          );
        }
        final e = history[i - pending];
        return _Thumb(
          key: ValueKey(e),
          controller: controller,
          entry: e,
          selected: !following && e == controller.selected,
          checked: controller.historySelection.contains(e),
          directorMode: widget.directorMode,
        );
      },
    );

    if (horizontal) {
      return DecoratedBox(
        decoration: const BoxDecoration(
          color: Palette.panel,
          border: Border(top: BorderSide(color: Palette.border, width: 0.8)),
        ),
        child: list,
      );
    }
    return DecoratedBox(
      decoration: const BoxDecoration(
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
                    const Text('历史', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    if (selecting) ...[
                      const SizedBox(width: 6),
                      Text(
                        '已选 ${controller.historySelection.length}',
                        style: const TextStyle(fontSize: 12, color: Palette.accent),
                      ),
                    ],
                    const Spacer(),
                    if (onCollapse != null)
                      const Icon(Icons.chevron_right, size: 20, color: Palette.muted),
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
                    tooltip: '取消选择',
                    onPressed: controller.clearHistorySelection,
                  )
                else
                  FlatIconButton(
                    icon: lock ? Icons.lock : Icons.lock_open,
                    iconSize: 14,
                    size: 28,
                    color: lock ? Palette.accent : Palette.faint,
                    tooltip: '锁定滚动位置（出新图时不自动滚动）',
                    onPressed: () {
                      controller.settings.historyScrollLock = !lock;
                      controller.settingsChanged();
                    },
                  ),
                FlatIconButton(
                  icon: Icons.download_outlined,
                  iconSize: 15,
                  size: 28,
                  tooltip: selecting ? '选中的打包下载（ZIP）' : '全部打包下载（ZIP）',
                  onPressed: history.isEmpty ? null : () => downloadHistoryZip(context, controller),
                ),
                FlatIconButton(
                  icon: Icons.delete_outline,
                  iconSize: 15,
                  size: 28,
                  tooltip: selecting ? '删掉选中的（文件保留）' : '清空历史（文件保留）',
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
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 10),
            child: SquareButton(
              icon: Icons.folder_open_outlined,
              tooltip: '打开图片文件夹',
              onPressed: () => openFolder(controller.imageStore.root),
            ),
          ),
        ],
      ),
    );
  }
}

class _PinsButton extends StatelessWidget {
  const _PinsButton({required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final on = c.viewingPins;
    return Tooltip(
      message: on ? '回到生成的图' : '看钉图板',
      child: Material(
        color: on ? Palette.raised : Colors.transparent,
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: () => c.showPinBoard(!on),
          child: Container(
            height: 28,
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
                const Text('钉图', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                const SizedBox(width: 6),
                Text(
                  '${c.activeBoard.pins.length}',
                  style: const TextStyle(fontSize: 12, color: Palette.muted),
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
  const _PendingThumb({super.key, required this.controller, required this.selected});

  final GenerateController controller;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: c.followGeneration,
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
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 24,
    child: CustomPaint(painter: _RingsPainter(_spin)),
  );
}

class _RingsPainter extends CustomPainter {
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
    _ring(canvas, center, outer, 4, Colors.white.withValues(alpha: 0.75), turn(0.8, 0));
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
  bool shouldRepaint(_RingsPainter old) => old.spin != spin;
}

class _Thumb extends StatefulWidget {
  const _Thumb({
    super.key,
    required this.controller,
    required this.entry,
    required this.selected,
    this.checked = false,
    this.directorMode = false,
  });

  final GenerateController controller;
  final HistoryEntry entry;
  final bool selected;
  final bool directorMode;

  /// 多选里选中了。
  final bool checked;

  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  bool _hover = false;
  int _retry = 0;

  void _onTap() {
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
      }
      return;
    }
    if (!ctrl && !shift) {
      widget.controller.select(e);
      return;
    }
    widget.controller.reuse(e, reuseParams: ctrl, reuseSeed: shift);
    final what = ctrl && shift
        ? '参数和种子'
        : ctrl
        ? '参数'
        : '种子';
    showMessage(context, '已复用这张图的$what');
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    final c = widget.controller;

    Widget badge(Widget child) => DecoratedBox(
      decoration: BoxDecoration(
        color: Palette.background.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1), child: child),
    );

    return Tooltip(
      message: _thumbTip,
      waitDuration: const Duration(milliseconds: 900),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: _onTap,
          child: AspectRatio(
            aspectRatio: e.width / e.height,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: Image(
                    key: ValueKey(_retry),
                    image: LocalImageProvider(path: e.file?.path, bytes: e.bytes, width: 240),
                    fit: BoxFit.cover,
                    frameBuilder: (_, child, frame, _) => frame != null
                        ? child
                        : const ColoredBox(
                            color: Palette.inset,
                            child: Center(child: Icon(Icons.image_outlined, color: Palette.faint)),
                          ),
                    errorBuilder: (_, _, _) => ColoredBox(
                      color: Palette.raised,
                      child: Center(
                        child: FlatIconButton(
                          icon: Icons.refresh,
                          tooltip: '缩略图加载失败，点击重试',
                          onPressed: () => setState(() => _retry++),
                        ),
                      ),
                    ),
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
                if (e.variationOriginal)
                  Positioned(
                    left: 4,
                    top: 4,
                    child: badge(const Text('原图', style: TextStyle(fontSize: 11))),
                  )
                else if (e.batchSize > 1)
                  Positioned(
                    left: 4,
                    top: 4,
                    child: badge(Text('×${e.batchSize}', style: const TextStyle(fontSize: 11))),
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
                      child: const Align(
                        alignment: Alignment.topRight,
                        child: Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(Icons.check_circle, size: 16, color: Palette.accent),
                        ),
                      ),
                    ),
                  ),
                if (c.isPinned(e))
                  const Positioned(
                    right: 4,
                    bottom: 4,
                    child: Icon(Icons.push_pin, size: 14, color: Palette.accent),
                  ),
                if (_hover)
                  Positioned(
                    right: 3,
                    top: 3,
                    child: Material(
                      color: Palette.background.withValues(alpha: 0.85),
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () async {
                          if (await _confirm(context, '删掉这张图？', '从历史里拿掉（文件保留在图片文件夹里）。', '删掉')) {
                            c.removeFromHistory(e);
                          }
                        },
                        child: const Padding(
                          padding: EdgeInsets.all(3),
                          child: Icon(Icons.close, size: 13),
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

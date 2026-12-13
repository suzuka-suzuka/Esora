import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../app/phone_layout.dart';
import '../../core/image_store.dart';
import '../../core/local_image.dart';
import '../generate/generate_controller.dart';
import '../generate/import_flow.dart';
import '../generate/widgets.dart';
import 'gallery_controller.dart';
import 'gallery_index.dart';

/// 图库右边的详情：选中一张时是大图、参数和按钮；多选时是几张一起的操作。
class GalleryDetail extends StatelessWidget {
  const GalleryDetail({
    super.key,
    required this.gallery,
    required this.controller,
    required this.onOpenGenerate,
    this.onOpenViewer,
    this.showPreview = true,
  });

  final GalleryController gallery;
  final GenerateController controller;

  /// 用作基础图、复用参数这些做完后回生成页。
  final VoidCallback onOpenGenerate;

  /// 点预览图看大图。
  final VoidCallback? onOpenViewer;

  /// 看大图时详情里不再放预览图。
  final bool showPreview;

  @override
  Widget build(BuildContext context) {
    final selection = gallery.selection;
    final Widget child;
    if (selection.length > 1) {
      child = _MultiSelection(gallery: gallery, controller: controller, items: selection);
    } else if (selection.isEmpty) {
      child = const Center(child: Icon(Icons.photo_outlined, size: 40, color: Palette.raised));
    } else {
      child = _ItemDetail(
        key: ValueKey(selection.single.path),
        gallery: gallery,
        controller: controller,
        item: selection.single,
        onOpenGenerate: onOpenGenerate,
        onOpenViewer: onOpenViewer,
        showPreview: showPreview,
      );
    }
    return Container(
      decoration: const BoxDecoration(
        color: Palette.panel,
        border: Border(left: BorderSide(color: Palette.border)),
      ),
      child: child,
    );
  }
}

class _ItemDetail extends StatelessWidget {
  const _ItemDetail({
    super.key,
    required this.gallery,
    required this.controller,
    required this.item,
    required this.onOpenGenerate,
    required this.onOpenViewer,
    required this.showPreview,
  });

  final GalleryController gallery;
  final GenerateController controller;
  final GalleryItem item;
  final VoidCallback onOpenGenerate;
  final VoidCallback? onOpenViewer;
  final bool showPreview;

  Future<Uint8List?> _read(BuildContext context) async {
    try {
      return await File(item.path).readAsBytes();
    } on FileSystemException catch (e) {
      if (context.mounted) showMessage(context, '读不了这张图：${e.message}');
      return null;
    }
  }

  VoidCallback? _onBaseReady(BuildContext context) {
    final window = MediaQuery.sizeOf(context);
    return usePhoneWorkspace(window, window.width) ? controller.previewBaseImage : null;
  }

  Future<void> _reuse(BuildContext context) async {
    final bytes = await _read(context);
    if (bytes == null || !context.mounted) return;
    if (await showImageImportDialog(
      context,
      controller,
      bytes,
      filename: item.name,
      onBaseReady: _onBaseReady(context),
    )) {
      onOpenGenerate();
    }
  }

  Future<void> _use(BuildContext context, Future<bool> Function(Uint8List bytes) action) async {
    final bytes = await _read(context);
    if (bytes == null) return;
    if (await action(bytes)) onOpenGenerate();
  }

  @override
  Widget build(BuildContext context) {
    final favorite = gallery.isFavorite(item);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final settings = [
      if (item.steps != null) '${item.steps} 步',
      if (item.scale != null) '引导 ${_number(item.scale!)}',
      ?item.sampler,
    ].join(' · ');
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        if (showPreview) ...[
          MouseRegion(
            cursor: SystemMouseCursors.zoomIn,
            child: GestureDetector(
              onTap: onOpenViewer,
              // 框按图的比例，最高 300，不留黑边。
              child: LayoutBuilder(
                builder: (context, constraints) {
                  var w = constraints.maxWidth;
                  var h = w / item.aspect;
                  if (h > 300) {
                    h = 300;
                    w = h * item.aspect;
                  }
                  return Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: SizedBox(
                        width: w,
                        height: h,
                        child: Image(
                          image: LocalImageProvider(
                            path: item.path,
                            modified: item.modified,
                            // 固定按面板最大的尺寸解，拖窗口大小时不用一直重解。
                            width: (340 * dpr).round(),
                            height: (300 * dpr).round(),
                          ),
                          fit: BoxFit.contain,
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) => const ColoredBox(
                            color: Palette.inset,
                            child: Center(
                              child: Icon(Icons.broken_image_outlined, color: Palette.faint),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        Row(
          children: [
            Expanded(
              child: Tooltip(
                message: item.path,
                child: Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
            ),
            FlatIconButton(
              icon: favorite ? Icons.star : Icons.star_outline,
              tooltip: favorite ? '取消收藏' : '收藏',
              color: favorite ? Palette.accent : null,
              onPressed: () => toggleFavoriteIn(context, gallery, [item]),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _Info('模型', item.model?.label ?? (item.hasParams ? '旧模型' : '—')),
        if (item.width > 0) _Info('尺寸', '${item.width} × ${item.height}'),
        if (item.seed != null)
          _Info(
            '种子',
            '${item.seed}',
            trailing: FlatIconButton(
              icon: Icons.copy,
              tooltip: '复制种子',
              size: 24,
              iconSize: 14,
              onPressed: () {
                Clipboard.setData(ClipboardData(text: '${item.seed}'));
                showMessage(context, '已复制种子');
              },
            ),
          ),
        if (settings.isNotEmpty) _Info('参数', settings),
        _Info('方式', item.kindLabel),
        _Info('时间', _time(item.time)),
        _Info('大小', _bytes(item.size)),
        if (item.prompt.isNotEmpty) _TextBlock('提示词', item.prompt),
        for (final (i, c) in item.characters.indexed) _TextBlock('角色 ${i + 1}', c),
        if (item.negative.isNotEmpty) _TextBlock('负面提示词', item.negative),
        const SizedBox(height: 14),
        if (item.hasParams) ...[
          FilledButton(onPressed: () => _reuse(context), child: const Text('复用参数')),
          const SizedBox(height: 8),
        ],
        Row(
          children: [
            for (final (i, (label, action)) in <(String, Future<bool> Function(Uint8List))>[
              (
                '用作基础图',
                (bytes) async {
                  if (!context.mounted) return false;
                  final show = _onBaseReady(context);
                  final saved = await controller.setBaseImage(bytes);
                  if (saved) show?.call();
                  return saved;
                },
              ),
              ('Vibe 迁移', controller.addVibeImage),
              ('精准参考', (b) => controller.addPreciseImage(b, filename: item.name)),
            ].indexed) ...[
              if (i > 0) const SizedBox(width: 6),
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                  ),
                  onPressed: () => _use(context, action),
                  child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 4,
          children: [
            if (canShareFiles)
              TextButton.icon(
                onPressed: () => shareFile(item.path),
                icon: const Icon(Icons.share_outlined, size: 18),
                label: const Text('分享'),
              )
            else if (canOpenFolders)
              TextButton.icon(
                onPressed: () => revealInExplorer(item.path),
                icon: const Icon(Icons.folder_open_outlined, size: 18),
                label: const Text('在文件夹中显示'),
              ),
            TextButton.icon(
              onPressed: () => deleteFromGallery(context, gallery, controller, [item]),
              style: TextButton.styleFrom(foregroundColor: Palette.danger),
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text('移到回收站'),
            ),
          ],
        ),
      ],
    );
  }
}

/// 多选时：收藏、移到回收站、取消选择。
class _MultiSelection extends StatelessWidget {
  const _MultiSelection({required this.gallery, required this.controller, required this.items});

  final GalleryController gallery;
  final GenerateController controller;
  final List<GalleryItem> items;

  @override
  Widget build(BuildContext context) {
    final allFavorite = items.every(gallery.isFavorite);
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Text(
          '已选 ${items.length} 张',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        HintText('共 ${_bytes(items.fold(0, (a, i) => a + i.size))}', color: Palette.faint),
        const SizedBox(height: 16),
        OutlinedButton.icon(
          onPressed: () => toggleFavoriteIn(context, gallery, items),
          icon: Icon(allFavorite ? Icons.star : Icons.star_outline, size: 18),
          label: Text(allFavorite ? '取消收藏' : '收藏'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => deleteFromGallery(context, gallery, controller, items),
          style: OutlinedButton.styleFrom(foregroundColor: Palette.danger),
          icon: const Icon(Icons.delete_outline, size: 18),
          label: const Text('移到回收站'),
        ),
        const SizedBox(height: 8),
        TextButton(onPressed: gallery.clearSelection, child: const Text('取消选择')),
      ],
    );
  }
}

/// 收藏（复制一份到收藏文件夹）或取消收藏，没做成时提示一句。
Future<void> toggleFavoriteIn(
  BuildContext context,
  GalleryController gallery,
  List<GalleryItem> items,
) async {
  final verb = items.every(gallery.isFavorite) ? '取消收藏' : '收藏';
  final failed = await gallery.toggleFavorite(items);
  if (failed > 0 && context.mounted) {
    showMessage(
      context,
      items.length == 1 ? '没能$verb，文件可能正被别的程序占用' : '有 $failed 张没能$verb，文件可能正被别的程序占用',
    );
  }
}

/// 问一句再移到回收站；移走的图也从历史栏和钉图板上拿掉。
Future<void> deleteFromGallery(
  BuildContext context,
  GalleryController gallery,
  GenerateController controller,
  List<GalleryItem> items,
) async {
  if (items.isEmpty) return;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: const Text('移到回收站？'),
      content: Text(
        items.length == 1
            ? '「${items.single.name}」会移到回收站，可以从回收站还原'
            : '这 ${items.length} 张图会移到回收站，可以从回收站还原',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('移到回收站')),
      ],
    ),
  );
  if (ok != true) return;
  final removed = await gallery.delete(items);
  final gone = {for (final i in removed) galleryPathKey(i.path)};
  controller.removeEntries([
    for (final e in controller.history)
      if (e.file != null && gone.contains(galleryPathKey(e.file!.path))) e,
  ]);
  final failed = items.length - removed.length;
  if (failed > 0 && context.mounted) {
    showMessage(context, '有 $failed 张没移走，可能正被别的程序占用');
  }
}

class _Info extends StatelessWidget {
  const _Info(this.label, this.value, {this.trailing});

  final String label;
  final String value;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 52,
            child: Text(label, style: const TextStyle(fontSize: 13, color: Palette.faint)),
          ),
          Expanded(child: SelectableText(value, maxLines: 1, style: const TextStyle(fontSize: 13))),
          ?trailing,
        ],
      ),
    );
  }
}

class _TextBlock extends StatelessWidget {
  const _TextBlock(this.title, this.text);

  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(title, style: const TextStyle(fontSize: 13, color: Palette.faint)),
              ),
              FlatIconButton(
                icon: Icons.copy,
                tooltip: '复制',
                size: 24,
                iconSize: 14,
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: text));
                  showMessage(context, '已复制$title');
                },
              ),
            ],
          ),
          const SizedBox(height: 4),
          Container(
            constraints: const BoxConstraints(maxHeight: 180),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: Palette.inset, borderRadius: BorderRadius.circular(6)),
            child: SingleChildScrollView(
              child: SelectableText(
                text,
                style: const TextStyle(fontSize: 13, height: 1.5, color: Palette.muted),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _number(double v) => v == v.roundToDouble() ? '${v.round()}' : '$v';

String _two(int n) => n.toString().padLeft(2, '0');

String _time(DateTime t) =>
    '${t.year}-${_two(t.month)}-${_two(t.day)} ${_two(t.hour)}:${_two(t.minute)}';

String _bytes(int n) {
  if (n >= 1 << 20) return '${(n / (1 << 20)).toStringAsFixed(1)} MB';
  if (n >= 1 << 10) return '${(n / (1 << 10)).round()} KB';
  return '$n B';
}

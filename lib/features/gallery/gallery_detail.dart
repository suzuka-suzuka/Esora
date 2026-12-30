import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../app/phone_layout.dart';
import '../../core/image_store.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import '../generate/generate_controller.dart';
import '../generate/import_flow.dart';
import '../generate/widgets.dart';
import 'gallery_controller.dart';
import 'gallery_index.dart';

/// 图库右边的详情：选中一张时是参数和用途；多选时是几张一起的操作。
class GalleryDetail extends StatelessWidget {
  const GalleryDetail({
    super.key,
    required this.gallery,
    required this.controller,
    required this.onOpenGenerate,
    required this.onOpenDirector,
  });

  final GalleryController gallery;
  final GenerateController controller;

  /// 用作基础图、复用参数这些做完后回生成页。
  final VoidCallback onOpenGenerate;
  final VoidCallback onOpenDirector;

  @override
  Widget build(BuildContext context) {
    final selection = gallery.selection;
    final Widget child;
    if (gallery.hasExplicitSelection && selection.isNotEmpty) {
      child = _MultiSelection(gallery: gallery, controller: controller, items: selection);
    } else if (selection.isEmpty) {
      child = Center(child: Icon(Icons.photo_outlined, size: 40, color: Palette.raised));
    } else {
      child = GalleryItemDetail(
        controller: controller,
        item: selection.single,
        onOpenGenerate: onOpenGenerate,
        onOpenDirector: onOpenDirector,
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: Palette.panel,
        border: Border(left: BorderSide(color: Palette.border)),
      ),
      child: child,
    );
  }
}

/// 图库里一张图的几种用途：做完就回生成页（导演工具是打开那一页）。
enum GalleryUse {
  base(Icons.photo_outlined),
  vibe(Icons.blur_on),
  precise(Icons.person_search_outlined),
  director(Icons.auto_fix_high);

  const GalleryUse(this.icon);

  final IconData icon;

  String get label => switch (this) {
    base => tr.useAsBase,
    vibe => tr.vibeTransfer,
    precise => tr.preciseReference,
    director => tr.directorTools,
  };
}

Future<Uint8List?> _read(BuildContext context, GalleryItem item) async {
  try {
    return await File(item.path).readAsBytes();
  } on FileSystemException catch (e) {
    if (context.mounted) showMessage(context, tr.readImageFailed(e.message));
    return null;
  }
}

VoidCallback? _onBaseReady(BuildContext context, GenerateController controller) {
  final window = MediaQuery.sizeOf(context);
  return usePhoneWorkspace(window, window.width) ? controller.previewBaseImage : null;
}

Future<void> useGalleryImage(
  BuildContext context,
  GenerateController controller,
  GalleryItem item,
  GalleryUse use, {
  required VoidCallback onOpenGenerate,
  required VoidCallback onOpenDirector,
}) async {
  final showBase = _onBaseReady(context, controller);
  final bytes = await _read(context, item);
  if (bytes == null) return;
  final saved = await switch (use) {
    GalleryUse.base => controller.setBaseImage(bytes),
    GalleryUse.vibe => controller.addVibeImage(bytes),
    GalleryUse.precise => controller.addPreciseImage(bytes, filename: item.name),
    GalleryUse.director => controller.sendFileToDirector(bytes, path: item.path),
  };
  if (!saved || !context.mounted) return;
  if (use == GalleryUse.base) showBase?.call();
  use == GalleryUse.director ? onOpenDirector() : onOpenGenerate();
}

Future<void> copyGalleryImage(
  BuildContext context,
  GenerateController controller,
  GalleryItem item,
) => copyImage(context, controller, () => File(item.path).readAsBytes());

Future<void> saveGalleryImage(
  BuildContext context,
  GenerateController controller,
  GalleryItem item,
) {
  final file = File(item.path);
  final name = item.name;
  final dot = name.lastIndexOf('.');
  return saveImageCopy(
    context,
    file.readAsBytes,
    source: file,
    name: controller.settings.privateExport
        ? null
        : dot > 0
        ? name.substring(0, dot)
        : name,
  );
}

/// 一张图的参数和用途。大图和图库共用，操作留在底部。
class GalleryItemDetail extends StatefulWidget {
  const GalleryItemDetail({
    super.key,
    required this.controller,
    required this.item,
    required this.onOpenGenerate,
    required this.onOpenDirector,
    this.onClose,
    this.scrollController,
  });

  final GenerateController controller;
  final GalleryItem item;
  final VoidCallback onOpenGenerate;
  final VoidCallback onOpenDirector;
  final VoidCallback? onClose;
  final ScrollController? scrollController;

  @override
  State<GalleryItemDetail> createState() => _GalleryItemDetailState();
}

class _GalleryItemDetailState extends State<GalleryItemDetail> {
  final _localScroll = ScrollController();
  ScrollController get _scroll => widget.scrollController ?? _localScroll;

  @override
  void didUpdateWidget(GalleryItemDetail old) {
    super.didUpdateWidget(old);
    if (old.item.path != widget.item.path && _scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  void dispose() {
    _localScroll.dispose();
    super.dispose();
  }

  Future<void> _reuse(BuildContext context) async {
    final bytes = await _read(context, widget.item);
    if (bytes == null || !context.mounted) return;
    if (await showImageImportDialog(
      context,
      widget.controller,
      bytes,
      filename: widget.item.name,
      onBaseReady: _onBaseReady(context, widget.controller),
    )) {
      widget.onOpenGenerate();
    }
  }

  Widget _use(BuildContext context, GalleryUse use) => Expanded(
    child: OutlinedButton.icon(
      style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
      onPressed: () => useGalleryImage(
        context,
        widget.controller,
        widget.item,
        use,
        onOpenGenerate: widget.onOpenGenerate,
        onOpenDirector: widget.onOpenDirector,
      ),
      icon: Icon(use.icon, size: 16),
      label: FittedBox(fit: BoxFit.scaleDown, child: Text(use.label, maxLines: 1)),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final GalleryItemDetail(:controller, :item, :onClose) = widget;
    final viewer = onClose != null;
    // 手机上看大图：顶栏写不下整个文件名，用途在底栏的「用图」里。
    final below = viewer && MediaQuery.sizeOf(context).width < 640;
    final settings = [
      if (item.steps case final steps?) context.l10n.stepCount(steps),
      if (item.scale != null) context.l10n.guidanceValue(_number(item.scale!)),
      ?item.sampler,
    ].join(' · ');
    final title = Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 8),
      child: Row(
        children: [
          Expanded(
            child: Tooltip(
              message: item.path,
              child: Text(
                item.name,
                maxLines: below ? 3 : 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          if (onClose != null)
            FlatIconButton(
              icon: Icons.close,
              tooltip: withShortcut(context.l10n.hideParameters, 'I'),
              onPressed: onClose,
            ),
        ],
      ),
    );
    final info = [
      _Info(
        context.l10n.model,
        item.model?.label ?? (item.hasParams ? context.l10n.legacyModel : '—'),
      ),
      if (item.width > 0) _Info(context.l10n.dimensions, '${item.width} × ${item.height}'),
      if (item.seed != null)
        _Info(
          context.l10n.seed,
          '${item.seed}',
          trailing: FlatIconButton(
            icon: Icons.copy,
            tooltip: context.l10n.copySeed,
            size: 24,
            iconSize: 14,
            onPressed: () {
              Clipboard.setData(ClipboardData(text: '${item.seed}'));
              showMessage(context, context.l10n.seedCopied);
            },
          ),
        ),
      if (settings.isNotEmpty) _Info(context.l10n.parameters, settings),
      _Info(context.l10n.method, item.kindLabel),
      _Info(context.l10n.time, _time(item.time)),
      _Info(context.l10n.fileSize, _bytes(item.size)),
      if (item.prompt.isNotEmpty) _TextBlock(context.l10n.prompt, item.prompt),
      for (final (i, c) in item.characters.indexed)
        _TextBlock(context.l10n.characterNumber(i + 1), c),
      if (item.negative.isNotEmpty) _TextBlock(context.l10n.negativePrompt, item.negative),
    ];
    final actions = Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (item.hasParams) ...[
            FilledButton(
              onPressed: () => _reuse(context),
              child: Text(context.l10n.reuseParameters),
            ),
            const SizedBox(height: 8),
          ],
          if (!below) ...[
            for (final (a, b) in const [
              (GalleryUse.base, GalleryUse.vibe),
              (GalleryUse.precise, GalleryUse.director),
            ]) ...[
              Row(children: [_use(context, a), const SizedBox(width: 6), _use(context, b)]),
              const SizedBox(height: 6),
            ],
            const SizedBox(height: 2),
          ],
          Wrap(
            spacing: 4,
            children: [
              // 电脑上看大图时底栏有复制；手机底栏那个位置是分享。
              if (viewer && canShareFiles)
                TextButton.icon(
                  onPressed: () => copyGalleryImage(context, controller, item),
                  icon: const Icon(Icons.copy_outlined, size: 18),
                  label: Text(context.l10n.copyImage),
                ),
              if (canShareFiles) ...[
                if (!viewer)
                  TextButton.icon(
                    onPressed: () => shareImage(context, File(item.path), controller),
                    icon: const Icon(Icons.share_outlined, size: 18),
                    label: Text(context.l10n.share),
                  ),
              ] else if (canOpenFolders)
                TextButton.icon(
                  onPressed: () => revealInExplorer(item.path),
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                  label: Text(context.l10n.revealInFolder),
                ),
              TextButton.icon(
                onPressed: () => saveCleanImage(context, item.path),
                icon: const Icon(Icons.privacy_tip_outlined, size: 18),
                label: Text(context.l10n.saveCleanCopy),
              ),
            ],
          ),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // 矮窗口或大字号时让操作也能滚动，避免挡住参数。
        final fixed =
            !below &&
            MediaQuery.sizeOf(context).height >= 560 &&
            constraints.maxHeight >= MediaQuery.textScalerOf(context).scale(400);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            title,
            Expanded(
              child: ListView(
                controller: _scroll,
                padding: EdgeInsets.zero,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: info),
                  ),
                  if (!fixed) actions,
                ],
              ),
            ),
            if (fixed)
              DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: Palette.border)),
                ),
                child: actions,
              ),
          ],
        );
      },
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
          context.l10n.selectedImages(items.length),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        HintText(
          context.l10n.totalSize(_bytes(items.fold(0, (a, i) => a + i.size))),
          color: Palette.faint,
        ),
        const SizedBox(height: 16),
        OutlinedButton.icon(
          onPressed: () => toggleFavoriteIn(context, gallery, items),
          icon: Icon(allFavorite ? Icons.star : Icons.star_outline, size: 18),
          label: Text(allFavorite ? context.l10n.unfavorite : context.l10n.favorite),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => deleteFromGallery(context, gallery, controller, items),
          style: OutlinedButton.styleFrom(foregroundColor: Palette.dangerText),
          icon: const Icon(Icons.delete_outline, size: 18),
          label: Text(context.l10n.moveToTrash),
        ),
        const SizedBox(height: 8),
        TextButton(onPressed: gallery.clearSelection, child: Text(context.l10n.deselect)),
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
  final verb = items.every(gallery.isFavorite) ? tr.unfavorite : tr.favorite;
  final failed = await gallery.toggleFavorite(items);
  if (failed > 0 && context.mounted) {
    showMessage(
      context,
      items.length == 1 ? tr.favoriteFailed(verb) : tr.favoritesFailed(failed, verb),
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
      title: Text(tr.trashConfirm),
      content: Text(
        items.length == 1 ? tr.trashOne(items.single.name) : tr.trashMany(items.length),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr.cancel)),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr.moveToTrash)),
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
    showMessage(context, tr.trashFailed(failed));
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
          Expanded(
            child: Text(label, style: TextStyle(fontSize: 13, color: Palette.faint)),
          ),
          const SizedBox(width: 6),
          Expanded(
            flex: 2,
            // 按钮放在值这一列里面，有没有按钮，值都从同一处开始。
            child: Row(
              children: [
                Expanded(
                  child: SelectableText(value, maxLines: 1, style: const TextStyle(fontSize: 13)),
                ),
                ?trailing,
              ],
            ),
          ),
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
                child: Text(title, style: TextStyle(fontSize: 13, color: Palette.faint)),
              ),
              FlatIconButton(
                icon: Icons.copy,
                tooltip: context.l10n.copy,
                size: 24,
                iconSize: 14,
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: text));
                  showMessage(context, context.l10n.copiedField(title));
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
                style: TextStyle(fontSize: 13, height: 1.5, color: Palette.muted),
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

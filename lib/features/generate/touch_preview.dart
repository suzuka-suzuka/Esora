import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
import 'widgets.dart';

/// 生图和导演工具共用。仅缩放图片，不让按钮和切换条跟着移动。
class TouchPreview extends StatelessWidget {
  const TouchPreview({super.key, required this.child, this.fullscreen});

  final WidgetBuilder? fullscreen;

  final Widget child;

  Widget _zoom() => InteractiveViewer(maxScale: 8, child: child);

  @override
  Widget build(BuildContext context) {
    if (!touchOnly) return child;
    return Semantics(
      label: context.l10n.fullscreenPreview,
      hint: context.l10n.pinchToZoom,
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showDialog<void>(
          context: context,
          builder: (context) => Dialog.fullscreen(
            backgroundColor: Palette.background,
            child: fullscreen?.call(context) ?? FullscreenImage(child: child),
          ),
        ),
        child: _zoom(),
      ),
    );
  }
}

/// 切图时按需重建 InteractiveViewer。开关本身不改变当前的缩放和平移。
class ImageZoom extends StatefulWidget {
  const ImageZoom({super.key, required this.imageId, required this.locked, required this.child});

  final Object imageId;
  final bool locked;
  final Widget child;

  @override
  State<ImageZoom> createState() => _ImageZoomState();
}

class _ImageZoomState extends State<ImageZoom> {
  Key _key = UniqueKey();

  @override
  void didUpdateWidget(ImageZoom oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.locked && widget.imageId != oldWidget.imageId) _key = UniqueKey();
  }

  @override
  Widget build(BuildContext context) =>
      InteractiveViewer(key: _key, minScale: 0.5, maxScale: 16, child: widget.child);
}

class ZoomLockButton extends StatelessWidget {
  const ZoomLockButton({super.key, required this.controller, required this.onChanged});

  final GenerateController controller;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final locked = controller.settings.lockGalleryZoom;
    return FlatIconButton(
      icon: locked ? Icons.lock_outline : Icons.lock_open_outlined,
      tooltip: locked ? context.l10n.unlockZoom : context.l10n.lockZoom,
      size: touchOnly ? 44 : 32,
      color: locked ? Palette.accent : null,
      onPressed: () {
        controller.settings.lockGalleryZoom = !locked;
        controller.settingsChanged();
        onChanged();
      },
    );
  }
}

class FullscreenImage extends StatefulWidget {
  const FullscreenImage({
    super.key,
    required this.child,
    this.controller,
    this.entry,
    this.buildEntry,
  });

  final Widget child;
  final GenerateController? controller;
  final HistoryEntry? entry;
  final Widget Function(HistoryEntry)? buildEntry;

  @override
  State<FullscreenImage> createState() => _FullscreenImageState();
}

class _FullscreenImageState extends State<FullscreenImage> {
  // 本次浏览的顺序固定，后台生成的新图不会挤走用户正在查看的图。
  late final _items = widget.controller?.history.toList() ?? <HistoryEntry>[];
  late int _index = widget.entry == null ? -1 : _items.indexOf(widget.entry!);

  void _step(int delta) {
    setState(() => _index += delta);
    final controller = widget.controller!;
    if (controller.history.contains(_items[_index])) controller.select(_items[_index]);
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final browse = controller != null && _index >= 0 && _items.length > 1;
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.pop(context),
          child: browse
              ? ImageZoom(
                  imageId: _items[_index],
                  locked: controller.settings.lockGalleryZoom,
                  child: widget.buildEntry!(_items[_index]),
                )
              : InteractiveViewer(maxScale: 8, child: widget.child),
        ),
        if (browse)
          for (final delta in [-1, 1])
            if (_index + delta >= 0 && _index + delta < _items.length)
              Positioned(
                left: delta < 0 ? 8 : null,
                right: delta > 0 ? 8 : null,
                top: 0,
                bottom: 0,
                child: Center(
                  child: SquareButton(
                    icon: delta < 0 ? Icons.chevron_left : Icons.chevron_right,
                    tooltip: delta < 0 ? context.l10n.previousImage : context.l10n.nextImage,
                    height: 44,
                    iconSize: 24,
                    onPressed: () => _step(delta),
                  ),
                ),
              ),
        Positioned(
          right: 8,
          top: 8,
          child: Row(
            children: [
              if (browse) ...[
                Text('${_index + 1} / ${_items.length}'),
                ZoomLockButton(controller: controller, onChanged: () => setState(() {})),
              ],
              IconButton.filledTonal(
                tooltip: context.l10n.closeFullscreen,
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../app/status_bar.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
import 'image_area.dart' show OutputImage;
import 'photo_pager.dart';

class OriginalButton extends StatefulWidget {
  const OriginalButton({super.key, required this.held, required this.onChanged, this.barButton});

  final bool held;
  final ValueChanged<bool> onChanged;
  final Widget Function(IconData icon, String tooltip, VoidCallback release)? barButton;

  @override
  State<OriginalButton> createState() => _OriginalButtonState();
}

class _OriginalButtonState extends State<OriginalButton> {
  Object? _press;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onInactive: _release);
  }

  void _hold(Object press) {
    if (_press != null) return;
    _press = press;
    widget.onChanged(true);
  }

  void _release() {
    if (_press == null) return;
    _press = null;
    widget.onChanged(false);
  }

  void _endPointer(PointerEvent event) {
    if (_press == event.pointer) _release();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.space &&
        key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) _hold(key);
    if (event is KeyUpEvent && _press == key) _release();
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    if (_press != null && widget.barButton != null) {
      // 按住时工具条可能被移除，等这一帧结束后再通知页面。
      final release = widget.onChanged;
      WidgetsBinding.instance.addPostFrameCallback((_) => release(false));
    }
    _press = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.showOriginal;
    final tooltip = touchOnly ? '' : label;
    final icon = widget.held ? Icons.visibility : Icons.visibility_outlined;
    return MergeSemantics(
      child: Semantics(
        button: true,
        label: label,
        child: Focus(
          canRequestFocus: false,
          onKeyEvent: _onKey,
          onFocusChange: (focused) {
            if (!focused) _release();
          },
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (event) => _hold(event.pointer),
            onPointerUp: _endPointer,
            onPointerCancel: _endPointer,
            child:
                widget.barButton?.call(icon, tooltip, _release) ??
                IconButton.filledTonal(
                  tooltip: tooltip,
                  onPressed: _release,
                  icon: Icon(icon, color: widget.held ? Palette.accent : null),
                ),
          ),
        ),
      ),
    );
  }
}

void _openPhoto(BuildContext context, FullscreenImage photo) => pushPhoto(
  context,
  DialogRoute(
    context: context,
    useSafeArea: false,
    builder: (_) => Dialog.fullscreen(backgroundColor: Colors.transparent, child: photo),
  ),
);

/// 基础图和导演工具输入图只看单张。
class TouchPreview extends StatelessWidget {
  const TouchPreview({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!touchOnly) return child;
    return Semantics(
      label: context.l10n.fullscreenPreview,
      hint: context.l10n.pinchToZoom,
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openPhoto(context, FullscreenImage(child: child)),
        child: InteractiveViewer(maxScale: 8, child: child),
      ),
    );
  }
}

class OutputPreview extends StatelessWidget {
  const OutputPreview({super.key, required this.controller, this.live, this.director = false});

  final GenerateController controller;
  final LiveBatch? live;
  final bool director;

  @override
  Widget build(BuildContext context) {
    final batch = live;
    final entry = controller.selected;
    final items = batch == null ? controller.history.toList() : const <HistoryEntry>[];
    var index = batch == null ? items.indexOf(entry!) : 0;
    if (index < 0) {
      items.add(entry!);
      index = items.length - 1;
    }
    return Semantics(
      label: context.l10n.fullscreenPreview,
      hint: director ? context.l10n.pinchToZoom : null,
      button: batch == null,
      child: _outputPager(
        controller: controller,
        items: items,
        index: index,
        director: director,
        live: batch,
        holding: !director && controller.showingOriginal,
        onPage: batch == null ? (i) => controller.select(items[i]) : null,
        onTap: batch == null
            ? () => _openPhoto(
                context,
                FullscreenImage.history(
                  controller: controller,
                  items: items,
                  index: index,
                  director: director,
                ),
              )
            : null,
      ),
    );
  }
}

PhotoPager _outputPager({
  required GenerateController controller,
  required List<HistoryEntry> items,
  required int index,
  required bool director,
  required bool holding,
  required ValueChanged<int>? onPage,
  required VoidCallback? onTap,
  LiveBatch? live,
  ValueNotifier<double>? pull,
}) {
  final embedded = pull == null;
  return PhotoPager(
    embedded: embedded,
    zoomable: !embedded || director,
    // 单图预览会轮播一批的各个样本，入库时选中的是第一张结果。
    ids: live != null
        ? [(live.id, live.firstIndex)]
        : embedded
        ? [for (final e in items) (e.batch, e.index)]
        : items,
    index: index,
    sizeOf: (i) => Size(
      (live?.width ?? items[i].width).toDouble(),
      (live?.height ?? items[i].height).toDouble(),
    ),
    scaleUp: director || controller.settings.imageScaleUp,
    doubleTapScale: 2.5,
    pull: pull,
    onPage: onPage,
    onTap: onTap,
    onDismiss: embedded ? null : onTap,
    builder: (_, i, {required current, required load}) => OutputImage(
      live == null ? items[i] : null,
      settings: controller.settings,
      live: live,
      director: director,
      fill: true,
      load: load || current,
      original: current && holding,
    ),
  );
}

class FullscreenImage extends StatefulWidget {
  const FullscreenImage({super.key, required Widget this.child})
    : controller = null,
      items = const [],
      index = -1,
      director = false;

  const FullscreenImage.history({
    super.key,
    required GenerateController this.controller,
    required this.items,
    required this.index,
    required this.director,
  }) : child = null;

  final Widget? child;
  final GenerateController? controller;
  final List<HistoryEntry> items;
  final int index;
  final bool director;

  @override
  State<FullscreenImage> createState() => _FullscreenImageState();
}

class _FullscreenImageState extends State<FullscreenImage> {
  // 本次浏览的顺序固定，后台生成的新图不会挤走用户正在查看的图。
  List<HistoryEntry> get _items => widget.items;
  late int _index = widget.index;
  bool _holding = false;
  final _pull = ValueNotifier(0.0);

  @override
  void dispose() {
    _pull.dispose();
    super.dispose();
  }

  void _show(int index) {
    setState(() {
      _holding = false;
      _index = index;
    });
    final controller = widget.controller!;
    if (controller.history.contains(_items[index])) controller.select(_items[index]);
  }

  void _close() => Navigator.pop(context);

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final browse = controller != null && _index >= 0;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (browse)
          _outputPager(
            controller: controller,
            items: _items,
            index: _index,
            director: widget.director,
            holding: _holding,
            pull: _pull,
            onPage: _show,
            onTap: _close,
          )
        else
          ColoredBox(
            color: Palette.background,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _close,
              child: InteractiveViewer(maxScale: 8, child: widget.child!),
            ),
          ),
        Positioned(
          right: 8,
          top: MediaQuery.paddingOf(context).top + 8,
          child: ValueListenableBuilder(
            valueListenable: _pull,
            builder: (_, pull, child) =>
                Opacity(opacity: (1 - pull * 3).clamp(0.0, 1.0), child: child),
            child: Row(
              children: [
                if (browse && _items.length > 1)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: Palette.panel.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      child: Text(
                        '${_index + 1} / ${_items.length}',
                        style: TextStyle(color: Palette.text),
                      ),
                    ),
                  ),
                if (browse && _items[_index].original != null)
                  OriginalButton(
                    key: ObjectKey(_items[_index]),
                    held: _holding,
                    onChanged: (held) => setState(() => _holding = held),
                  ),
                IconButton.filledTonal(
                  tooltip: context.l10n.closeFullscreen,
                  onPressed: _close,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

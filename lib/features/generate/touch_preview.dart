import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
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

/// 生图和导演工具共用。仅缩放图片，不让按钮和切换条跟着移动。
class TouchPreview extends StatelessWidget {
  const TouchPreview({super.key, required this.child, this.fullscreen, this.canOpen = true});

  final bool canOpen;

  final WidgetBuilder? fullscreen;

  final Widget child;

  Widget _zoom() => InteractiveViewer(maxScale: 8, child: child);

  @override
  Widget build(BuildContext context) {
    if (!touchOnly) return child;
    return Semantics(
      label: context.l10n.fullscreenPreview,
      hint: context.l10n.pinchToZoom,
      button: canOpen,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: !canOpen
            ? null
            : () => showDialog<void>(
                context: context,
                builder: (context) => Dialog.fullscreen(
                  // 往下拖关掉时能看到后面的页面，底色由里面自己画。
                  backgroundColor: Colors.transparent,
                  child: fullscreen?.call(context) ?? FullscreenImage(child: child),
                ),
              ),
        child: _zoom(),
      ),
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
  final Widget Function(HistoryEntry, {required bool load})? buildEntry;

  @override
  State<FullscreenImage> createState() => _FullscreenImageState();
}

class _FullscreenImageState extends State<FullscreenImage> {
  // 本次浏览的顺序固定，后台生成的新图不会挤走用户正在查看的图。
  late final _items = widget.controller?.history.toList() ?? <HistoryEntry>[];
  late int _index = widget.entry == null ? -1 : _items.indexOf(widget.entry!);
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
          PhotoPager(
            ids: _items,
            index: _index,
            sizeOf: (i) => Size(_items[i].width.toDouble(), _items[i].height.toDouble()),
            scaleUp: controller.settings.imageScaleUp,
            doubleTapScale: 2.5,
            pull: _pull,
            onPage: _show,
            onTap: _close,
            onDismiss: _close,
            builder: (_, i, {required current, required load}) {
              final entry = _items[i];
              final result = widget.buildEntry!(entry, load: load || current);
              if (entry.original == null) return result;
              final show = current && _holding;
              // 保留解好的结果图，松手时不用再等大图或缩略图。
              return Stack(
                fit: StackFit.expand,
                children: [
                  Offstage(offstage: show, child: result),
                  if (show) widget.buildEntry!(entry.original!, load: true),
                ],
              );
            },
          )
        else
          ColoredBox(
            color: Palette.background,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _close,
              child: InteractiveViewer(maxScale: 8, child: widget.child),
            ),
          ),
        Positioned(
          right: 8,
          top: 8,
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

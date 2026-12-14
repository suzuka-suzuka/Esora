import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import '../generate/generate_controller.dart';
import '../generate/widgets.dart';
import '../generate/touch_preview.dart';
import 'gallery_controller.dart';
import 'gallery_detail.dart';

/// 整页看图库里选中的那张：滚轮缩放、拖动，← → 换图，I 开关参数栏，Esc 关掉。
Future<void> openGalleryViewer(
  BuildContext context, {
  required GalleryController gallery,
  required GenerateController controller,
  required VoidCallback onOpenGenerate,
}) {
  return Navigator.of(context).push(
    PageRouteBuilder<void>(
      pageBuilder: (_, _, _) =>
          GalleryViewer(gallery: gallery, controller: controller, onOpenGenerate: onOpenGenerate),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
      transitionDuration: const Duration(milliseconds: 120),
      reverseTransitionDuration: const Duration(milliseconds: 100),
    ),
  );
}

class GalleryViewer extends StatefulWidget {
  const GalleryViewer({
    super.key,
    required this.gallery,
    required this.controller,
    required this.onOpenGenerate,
  });

  final GalleryController gallery;
  final GenerateController controller;
  final VoidCallback onOpenGenerate;

  @override
  State<GalleryViewer> createState() => _GalleryViewerState();
}

class _GalleryViewerState extends State<GalleryViewer> {
  bool? _info;

  GalleryController get _g => widget.gallery;

  void _close() => Navigator.of(context).maybePop();

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
        event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _g.step(-1);
    } else if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
        event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _g.step(1);
    } else if (event.logicalKey == LogicalKeyboardKey.escape) {
      _close();
    } else if (event.logicalKey == LogicalKeyboardKey.keyI && event is KeyDownEvent) {
      setState(() => _info = !(_info ?? true));
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _g,
      builder: (context, _) {
        final item = _g.focused;
        if (item == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _close();
          });
          return const ColoredBox(color: Palette.background);
        }
        final list = _g.visible;
        final index = list.indexOf(item);
        final size = MediaQuery.sizeOf(context);
        final wide = size.width >= 900;
        // 手机上参数放在图下面，不放右边。
        final narrow = size.width < 640;
        final info = _info ?? wide;
        return PopScope(
          canPop: !touchOnly || !info,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && touchOnly && info) setState(() => _info = false);
          },
          child: Scaffold(
            backgroundColor: Palette.background,
            body: Focus(
              autofocus: true,
              onKeyEvent: _onKey,
              child: Flex(
                direction: narrow ? Axis.vertical : Axis.horizontal,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          height: 44,
                          color: touchOnly ? Palette.panel : null,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Row(
                            children: [
                              FlatIconButton(
                                icon: Icons.close,
                                tooltip: withShortcut(context.l10n.close, 'Esc'),
                                size: touchOnly ? 44 : 32,
                                onPressed: _close,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 14),
                                ),
                              ),
                              if (index >= 0)
                                HintText('${index + 1} / ${list.length}', color: Palette.faint),
                              const SizedBox(width: 8),
                              if (list.length > 1)
                                ZoomLockButton(
                                  controller: widget.controller,
                                  onChanged: () => setState(() {}),
                                ),
                              FlatIconButton(
                                icon: Icons.info_outline,
                                tooltip: withShortcut(
                                  info ? context.l10n.hideParameters : context.l10n.showParameters,
                                  'I',
                                ),
                                size: touchOnly ? 44 : 32,
                                color: info ? Palette.accent : null,
                                onPressed: () => setState(() => _info = !info),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: Stack(
                            children: [
                              Positioned.fill(
                                child: ImageZoom(
                                  imageId: item.path,
                                  locked: widget.controller.settings.lockGalleryZoom,
                                  child: Center(
                                    child: Image.file(
                                      File(item.path),
                                      fit: BoxFit.contain,
                                      gaplessPlayback: true,
                                      filterQuality: FilterQuality.medium,
                                      errorBuilder: (_, _, _) => const Icon(
                                        Icons.broken_image_outlined,
                                        size: 48,
                                        color: Palette.faint,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (index > 0)
                                Positioned(
                                  left: 8,
                                  top: 0,
                                  bottom: 0,
                                  child: Center(
                                    child: SquareButton(
                                      icon: Icons.chevron_left,
                                      tooltip: withShortcut(context.l10n.previousImage, '←'),
                                      height: touchOnly ? 44 : 40,
                                      iconSize: 24,
                                      onPressed: () => _g.step(-1),
                                    ),
                                  ),
                                ),
                              if (index >= 0 && index < list.length - 1)
                                Positioned(
                                  right: 8,
                                  top: 0,
                                  bottom: 0,
                                  child: Center(
                                    child: SquareButton(
                                      icon: Icons.chevron_right,
                                      tooltip: withShortcut(context.l10n.nextImage, '→'),
                                      height: touchOnly ? 44 : 40,
                                      iconSize: 24,
                                      onPressed: () => _g.step(1),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (info)
                    SizedBox(
                      width: narrow ? null : 340,
                      height: narrow ? size.height * 0.45 : null,
                      child: GalleryDetail(
                        gallery: _g,
                        controller: widget.controller,
                        showPreview: false,
                        onOpenGenerate: () {
                          Navigator.of(context).pop();
                          widget.onOpenGenerate();
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../generate/generate_controller.dart';
import '../generate/widgets.dart';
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
        final wide = MediaQuery.sizeOf(context).width >= 900;
        final info = _info ?? wide;
        return Scaffold(
          backgroundColor: Palette.background,
          body: Focus(
            autofocus: true,
            onKeyEvent: _onKey,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        height: 44,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(
                          children: [
                            FlatIconButton(
                              icon: Icons.close,
                              tooltip: '关闭（Esc）',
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
                            FlatIconButton(
                              icon: Icons.info_outline,
                              tooltip: info ? '收起参数（I）' : '显示参数（I）',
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
                              child: InteractiveViewer(
                                key: ValueKey(item.path),
                                minScale: 0.5,
                                maxScale: 16,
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
                                    tooltip: '上一张（←）',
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
                                    tooltip: '下一张（→）',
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
                    width: 340,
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
        );
      },
    );
  }
}

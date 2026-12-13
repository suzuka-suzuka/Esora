import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../core/touch.dart';

/// 生图和导演工具共用。仅缩放图片，不让按钮和切换条跟着移动。
class TouchPreview extends StatelessWidget {
  const TouchPreview({super.key, required this.child});

  final Widget child;

  Widget _zoom() => InteractiveViewer(maxScale: 8, child: child);

  @override
  Widget build(BuildContext context) {
    if (!touchOnly) return child;
    return Semantics(
      label: '全屏预览',
      hint: '双指缩放，单击打开大图',
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showDialog<void>(
          context: context,
          builder: (context) => Dialog.fullscreen(
            backgroundColor: Palette.background,
            child: Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.pop(context),
                  child: _zoom(),
                ),
                Positioned(
                  right: 8,
                  top: 8,
                  child: IconButton.filledTonal(
                    tooltip: '关闭大图',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ),
              ],
            ),
          ),
        ),
        child: _zoom(),
      ),
    );
  }
}

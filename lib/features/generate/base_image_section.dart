import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/generation.dart';
import '../../app/palette.dart';
import 'canvas_editor.dart';
import 'generate_controller.dart';
import 'inpaint_editor.dart';
import 'widgets.dart';

/// 选一张本地图片作为基础图。
Future<void> pickBaseImage(GenerateController controller) async {
  const group = XTypeGroup(label: '图片', extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif']);
  final file = await openFile(acceptedTypeGroups: [group]);
  if (file == null) return;
  await controller.setBaseImage(await file.readAsBytes());
}

/// 左栏「参考图」里的图生图卡片。涂了蒙版就变成局部重绘。
class BaseImageCard extends StatelessWidget {
  const BaseImageCard({super.key, required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final base = c.baseImage;
    final busy = c.busy;
    VoidCallback? idle(VoidCallback f) => busy ? null : f;

    if (base == null) {
      return NaiCard(
        child: CardHeader(
          icon: Icons.photo_outlined,
          title: '图生图',
          subtitle: '改造你的图片。',
          actions: [
            SquareButton(
              icon: Icons.upload_outlined,
              tooltip: '上传图片',
              onPressed: idle(() => pickBaseImage(c)),
            ),
            SquareButton(
              icon: Icons.edit_outlined,
              tooltip: '从零开始画',
              onPressed: idle(() => editInCanvas(context, c)),
            ),
          ],
        ),
      );
    }

    final p = c.params;
    final infill = c.action == GenerateAction.infill;
    return NaiCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CardHeader(
            leading: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: SizedBox(
                width: 42,
                height: 42,
                child: MaskedThumbnail(image: base, prefs: c.settings.maskPrefs),
              ),
            ),
            title: infill ? '局部重绘' : '图生图',
            subtitle: '${base.width} × ${base.height}',
            actions: [
              SquareButton(
                icon: Icons.brush_outlined,
                tooltip: base.hasMask ? '编辑蒙版' : '局部重绘',
                width: 40,
                onPressed: idle(() => openInpaintEditor(context, c)),
              ),
              SquareButton(
                icon: Icons.edit_outlined,
                tooltip: '在画布里编辑',
                width: 40,
                onPressed: idle(() => editInCanvas(context, c, image: base.bytes)),
              ),
              SquareButton(
                icon: Icons.upload_outlined,
                tooltip: '换一张',
                width: 40,
                onPressed: idle(() => pickBaseImage(c)),
              ),
              SquareButton(
                icon: Icons.delete_outline,
                tooltip: '移除',
                width: 40,
                onPressed: idle(c.removeBaseImage),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (infill) ...[
            // V3 的重绘没有强度，总是完全重画。
            if (p.model.hasInpaintStrength) ...[
              NumberSlider(
                label: '强度',
                value: p.inpaintStrength,
                min: 0.01,
                max: 1,
                step: 0.01,
                onChanged: busy ? null : (v) => c.update((p) => p.inpaintStrength = v),
              ),
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                if (base.focused)
                  const Text('聚焦重绘', style: TextStyle(fontSize: 13, color: Palette.muted)),
                const Spacer(),
                TextButton(onPressed: idle(c.clearMask), child: const Text('清除蒙版')),
              ],
            ),
          ] else ...[
            NumberSlider(
              label: '强度',
              value: p.strength,
              min: 0.01,
              max: 0.99,
              step: 0.01,
              onChanged: busy ? null : (v) => c.update((p) => p.strength = v),
            ),
            const SizedBox(height: 12),
            NumberSlider(
              label: '噪声',
              value: p.noise,
              min: 0,
              max: 0.99,
              step: 0.01,
              onChanged: busy ? null : (v) => c.update((p) => p.noise = v),
            ),
          ],
        ],
      ),
    );
  }
}

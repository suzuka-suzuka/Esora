import 'package:material_ui/material_ui.dart';

import '../../api/generation.dart';
import '../../app/palette.dart';
import 'canvas_editor.dart';
import 'generate_controller.dart';
import 'import_flow.dart';
import 'inpaint_editor.dart';
import 'widgets.dart';

/// 选一张本地图片作为基础图。
Future<bool> pickBaseImage(BuildContext context, GenerateController controller) async {
  final file = await pickImage(context);
  if (file == null || !context.mounted) return false;
  return controller.setBaseImage(await file.readAsBytes());
}

/// 左栏「参考图」里的图生图卡片。涂了蒙版就变成局部重绘。
class BaseImageCard extends StatelessWidget {
  const BaseImageCard({super.key, required this.controller, this.onBaseReady, this.mobileActions});

  final GenerateController controller;
  final VoidCallback? onBaseReady;
  final Widget? mobileActions;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final base = c.baseImage;
    final busy = c.busy;
    VoidCallback? idle(VoidCallback f) => busy ? null : f;
    VoidCallback? edit(Future<bool> Function() action) => idle(() async {
      if (await action() && context.mounted) onBaseReady?.call();
    });

    if (base == null) {
      return NaiCard(
        child: Column(
          children: [
            CardHeader(
              icon: Icons.photo_outlined,
              title: '图生图',
              subtitle: mobileActions == null ? '改造你的图片' : null,
              actions: [
                SquareButton(
                  icon: Icons.upload_outlined,
                  tooltip: '上传图片',
                  onPressed: edit(() => pickBaseImage(context, c)),
                ),
                if (mobileActions == null)
                  SquareButton(
                    icon: Icons.edit_outlined,
                    tooltip: '从零开始画',
                    onPressed: edit(() => editInCanvas(context, c)),
                  ),
              ],
            ),
            ?mobileActions,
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
                onPressed: edit(() => openInpaintEditor(context, c)),
              ),
              SquareButton(
                icon: Icons.edit_outlined,
                tooltip: '在画布里编辑',
                width: 40,
                onPressed: edit(() => editInCanvas(context, c, image: base.bytes)),
              ),
              SquareButton(
                icon: Icons.upload_outlined,
                tooltip: '换一张',
                width: 40,
                onPressed: edit(() => pickBaseImage(context, c)),
              ),
              SquareButton(
                icon: Icons.delete_outline,
                tooltip: '移除',
                width: 40,
                onPressed: idle(c.removeBaseImage),
              ),
            ],
          ),
          ?mobileActions,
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

import 'package:material_ui/material_ui.dart';

import '../../api/generation.dart';
import '../../app/palette.dart';
import '../../l10n/language.dart';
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
              title: context.l10n.imageToImage,
              subtitle: mobileActions == null ? context.l10n.transformImage : null,
              actions: [
                SquareButton(
                  icon: Icons.upload_outlined,
                  tooltip: context.l10n.uploadImage,
                  onPressed: edit(() => pickBaseImage(context, c)),
                ),
                if (mobileActions == null)
                  SquareButton(
                    icon: Icons.edit_outlined,
                    tooltip: context.l10n.drawFromScratch,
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
            title: infill ? context.l10n.inpaint : context.l10n.imageToImage,
            subtitle: '${base.width} × ${base.height}',
            actions: [
              SquareButton(
                icon: Icons.brush_outlined,
                tooltip: base.hasMask ? context.l10n.editMask : context.l10n.inpaint,
                width: 40,
                onPressed: edit(() => openInpaintEditor(context, c)),
              ),
              SquareButton(
                icon: Icons.edit_outlined,
                tooltip: context.l10n.editOnCanvas,
                width: 40,
                onPressed: edit(() => editInCanvas(context, c, image: base.bytes)),
              ),
              SquareButton(
                icon: Icons.upload_outlined,
                tooltip: context.l10n.replaceImage,
                width: 40,
                onPressed: edit(() => pickBaseImage(context, c)),
              ),
              SquareButton(
                icon: Icons.delete_outline,
                tooltip: context.l10n.remove,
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
                label: context.l10n.strength,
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
                  Expanded(
                    child: Text(
                      context.l10n.focusedInpaint,
                      style: const TextStyle(fontSize: 13, color: Palette.muted),
                    ),
                  )
                else
                  const Spacer(),
                TextButton(onPressed: idle(c.clearMask), child: Text(context.l10n.clearMask)),
              ],
            ),
          ] else ...[
            NumberSlider(
              label: context.l10n.strength,
              value: p.strength,
              min: 0.01,
              max: 0.99,
              step: 0.01,
              onChanged: busy ? null : (v) => c.update((p) => p.strength = v),
            ),
            const SizedBox(height: 12),
            NumberSlider(
              label: context.l10n.noise,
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

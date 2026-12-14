// 选中 3D 图层时画布左上角的工具栏：照官网是模型列表、「导入」「复位」，再加移动 / 旋转 / 缩放。
import 'package:material_ui/material_ui.dart';

import '../../../app/palette.dart';
import '../../../core/touch.dart';
import '../../../l10n/language.dart';
import '../widgets.dart';
import 'gizmo.dart';
import 'model3d_editor.dart';
import 'model3d_state.dart';

class Model3DToolCard extends StatelessWidget {
  const Model3DToolCard({super.key, required this.editor});

  final Model3DEditor editor;

  @override
  Widget build(BuildContext context) {
    final s = editor.state;
    final tool = editor.tool;
    final models = s?.models ?? const [];
    String? status;
    if (editor.error != null) {
      status = editor.error;
    } else if (editor.loading) {
      status = context.l10n.loadingModel;
    } else if (models.isEmpty) {
      status = context.l10n.importModelHint;
    } else if (tool == Model3DTool.pose) {
      final bone = s?.selectedBone;
      status = bone == null ? context.l10n.selectBone : context.l10n.boneName(boneLabel(bone));
    } else if (s?.selected == null) {
      status = context.l10n.selectModel;
    }
    return Container(
      constraints: const BoxConstraints(maxWidth: 620),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Palette.panel,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Palette.border, width: 0.8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!touchOnly)
                SizedBox(
                  width: 56,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(tool.icon, size: 18),
                      const SizedBox(height: 2),
                      Text(tool.label, style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                ),
              for (final m in models)
                _ModelChip(
                  name: m.name,
                  selected: m.id == s?.selectedModel,
                  onTap: () => editor.selectModel(m.id),
                  onRemove: () => editor.removeModel(m.id),
                ),
              _TextButton(
                icon: Icons.file_upload_outlined,
                label: context.l10n.importFile,
                tooltip: context.l10n.import3d,
                onPressed: editor.error == null ? editor.pickAndImport : null,
              ),
              _TextButton(
                icon: Icons.restart_alt,
                label: context.l10n.resetTransform,
                tooltip: context.l10n.resetTransformHint,
                onPressed: s?.selected == null ? null : editor.resetSelected,
              ),
              MiniSegmented<TransformMode>(
                values: TransformMode.values,
                selected: editor.mode,
                label: (m) => m.label,
                onChanged: editor.setMode,
              ),
            ],
          ),
          if (status != null) ...[
            const SizedBox(height: 6),
            Text(
              status,
              style: TextStyle(
                fontSize: 12,
                color: editor.error != null ? Palette.danger : Palette.muted,
              ),
            ),
          ],
          const SizedBox(height: 2),
          if (editor.error == null)
            Text(
              touchOnly ? context.l10n.cameraTouch : context.l10n.cameraMouse,
              style: TextStyle(fontSize: 11, color: Palette.muted),
            ),
        ],
      ),
    );
  }
}

class _ModelChip extends StatelessWidget {
  const _ModelChip({
    required this.name,
    required this.selected,
    required this.onTap,
    required this.onRemove,
  });

  final String name;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 28,
      padding: const EdgeInsets.only(left: 8, right: 2),
      decoration: BoxDecoration(
        color: selected ? Palette.raised : Colors.transparent,
        borderRadius: BorderRadius.circular(3),
        border: Border.all(color: selected ? Palette.accent : Palette.border, width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Text(
                name,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: selected ? Palette.text : Palette.muted),
              ),
            ),
          ),
          FlatIconButton(
            icon: Icons.close,
            tooltip: context.l10n.removeModel,
            size: 22,
            iconSize: 13,
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}

class _TextButton extends StatelessWidget {
  const _TextButton({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: TextButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 16),
        label: Text(label, style: const TextStyle(fontSize: 13)),
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 30),
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
      ),
    );
  }
}

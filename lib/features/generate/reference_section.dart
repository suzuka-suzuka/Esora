import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/generation.dart';
import '../../api/references.dart';
import '../../app/palette.dart';
import '../../core/image_ops.dart';
import '../../core/image_store.dart';
import '../../core/png_metadata.dart';
import '../../core/save_location.dart';
import 'generate_controller.dart';
import 'import_flow.dart';
import 'widgets.dart';

/// 参考图的小图。只有编码、没有原图的 Vibe 和官网一样画成格子，两种颜色取自 id 的头尾。
class _Thumb extends StatelessWidget {
  const _Thumb(this.bytes, {this.id});

  final Uint8List? bytes;
  final String? id;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        width: 42,
        height: 42,
        child: bytes != null
            ? Image.memory(bytes!, fit: BoxFit.cover, gaplessPlayback: true)
            : id != null
            ? CustomPaint(painter: _Checker(id!))
            : const ColoredBox(
                color: Palette.raised,
                child: Icon(Icons.data_object, size: 18, color: Palette.muted),
              ),
      ),
    );
  }
}

class _Checker extends CustomPainter {
  _Checker(this.id);

  final String id;

  static Color _color(String hex) => Color(0xFF000000 | int.parse(hex, radix: 16));

  @override
  void paint(Canvas canvas, Size size) {
    final even = Paint()..color = _color(id.substring(0, 6));
    final odd = Paint()..color = _color(id.substring(id.length - 6));
    const cell = 7.0;
    for (var y = 0; y * cell < size.height; y++) {
      for (var x = 0; x * cell < size.width; x++) {
        canvas.drawRect(Rect.fromLTWH(x * cell, y * cell, cell, cell), (x + y).isEven ? even : odd);
      }
    }
  }

  @override
  bool shouldRepaint(_Checker old) => old.id != id;
}

/// 卡片里每一张参考图的深色小框。关掉的那张和官网一样变半透明。
class _Tile extends StatelessWidget {
  const _Tile({required this.children, this.enabled = true});

  final List<Widget> children;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: NaiCard(
        color: Palette.inset,
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
        child: Opacity(
          opacity: enabled ? 1 : 0.5,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(text, style: const TextStyle(fontSize: 12, color: Palette.warning)),
    );
  }
}

/// 参考图标题栏右边那个开关（官网每张都能单独关掉）。
class _EnabledSwitch extends StatelessWidget {
  const _EnabledSwitch({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: value ? '关掉这张（不发送）' : '打开这张',
      child: SizedBox(
        height: 28,
        child: FittedBox(
          child: Switch(value: value, onChanged: onChanged),
        ),
      ),
    );
  }
}

/// 「(3)」或「(2/3)」：打开的张数，关掉了几张时加上总数；超过上限时用警告色。
class _Count extends StatelessWidget {
  const _Count({required this.enabled, required this.total, required this.max});

  final int enabled;
  final int total;
  final int? max;

  @override
  Widget build(BuildContext context) {
    final over = max != null && enabled > max!;
    return Opacity(
      opacity: 0.6,
      child: Text.rich(
        TextSpan(
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w400),
          children: [
            const TextSpan(text: '('),
            TextSpan(
              text: '$enabled',
              style: TextStyle(color: over ? Palette.warning : Palette.text),
            ),
            if (enabled != total) TextSpan(text: '/$total'),
            const TextSpan(text: ')'),
          ],
        ),
      ),
    );
  }
}

/// 存文件：弹「另存为」，存好后提示。
Future<void> _saveFile(
  BuildContext context,
  List<int> bytes,
  String name,
  String label,
  List<String> extensions,
) async {
  final path = await chooseSaveLocation(
    suggestedName: name,
    acceptedTypeGroups: [XTypeGroup(label: label, extensions: extensions)],
  );
  if (path == null) return;
  try {
    await File(path).writeAsBytes(bytes, flush: true);
    await savedFile(path);
    if (context.mounted) showMessage(context, '已保存：$path');
  } on FileSystemException catch (e) {
    if (context.mounted) showMessage(context, '保存失败：${e.message}');
  }
}

String _today() => DateTime.now().toIso8601String().substring(0, 10);

/// 左栏「参考图」里的 Vibe 迁移（V5 不能用，V5 下只在已经加了图时显示）。
class VibeCard extends StatelessWidget {
  const VibeCard({super.key, required this.controller});

  final GenerateController controller;

  Future<void> _exportBundle(BuildContext context) async {
    final text = await controller.exportVibeBundle();
    if (!context.mounted) return;
    if (text == null) return showMessage(context, 'Vibe 文件导出失败');
    await _saveFile(context, _utf8(text), '${_today()}.naiv4vibebundle', 'Vibe 合集', [
      'naiv4vibebundle',
    ]);
  }

  /// 官网的「嵌入图片」：选一张图，把 Vibe 合集写进这张图（PNG 的 naidata 文字块）另存。
  Future<void> _embedIntoImage(BuildContext context) async {
    final file = await pickImage(context);
    if (file == null || !context.mounted) return;
    final text = await controller.exportVibeBundle();
    if (!context.mounted) return;
    if (text == null) return showMessage(context, 'Vibe 文件导出失败');
    try {
      var bytes = await file.readAsBytes();
      if (imageExtension(bytes) != 'png') bytes = await toPng(bytes);
      final png = writePngText(bytes, {'naidata': base64Encode(_utf8(text))});
      final dot = file.name.indexOf('.');
      final stem = dot <= 0 ? _today() : file.name.substring(0, dot);
      if (!context.mounted) return;
      await _saveFile(context, png, '$stem.naiv4vibebundle.png', 'PNG 图片', ['png']);
    } on Exception catch (e) {
      if (context.mounted) showMessage(context, '嵌入失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final vibes = c.vibes;
    final enabled = c.enabledVibes.length;
    final notice = c.vibeNotice;
    final model = c.params.model;
    final canExport = c.canExportVibeBundle;

    return NaiCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CardHeader(
            icon: Icons.blur_on,
            title: 'Vibe 迁移',
            subtitle: vibes.isEmpty ? '借用图片的画风和氛围' : null,
            count: vibes.isEmpty
                ? null
                : _Count(enabled: enabled, total: vibes.length, max: maxVibes),
            actions: [
              if (vibes.isNotEmpty && model.encodesVibes)
                MenuAnchor(
                  menuChildren: [
                    MenuItemButton(
                      leadingIcon: const Icon(Icons.download, size: 16),
                      onPressed: canExport ? () => _exportBundle(context) : null,
                      child: const Text('导出合集'),
                    ),
                    Tooltip(
                      message: '把 Vibe 文件嵌进选中的一张图里',
                      waitDuration: Duration(milliseconds: canExport ? 0 : 500),
                      child: MenuItemButton(
                        leadingIcon: const Icon(Icons.image_outlined, size: 16),
                        onPressed: canExport ? () => _embedIntoImage(context) : null,
                        child: const Text('嵌入图片'),
                      ),
                    ),
                    Tooltip(
                      message: '只导出编码，不带原图：别的模型或别的信息提取值用不了，也没法重新编码',
                      waitDuration: const Duration(milliseconds: 500),
                      child: CheckboxMenuButton(
                        value: c.exportVibesAsEncodings,
                        closeOnActivate: false,
                        onChanged: (v) => c.setExportVibesAsEncodings(v ?? false),
                        child: const Text('导出为编码'),
                      ),
                    ),
                  ],
                  builder: (context, menu, _) => FlatIconButton(
                    icon: Icons.more_vert,
                    tooltip: canExport ? '导出' : '所有打开的 Vibe 都编码过才能导出合集',
                    onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                  ),
                ),
              if (Platform.isAndroid)
                FlatIconButton(
                  icon: Icons.folder_open_outlined,
                  tooltip: '导入 Vibe 文件或合集',
                  onPressed: c.busy ? null : () => pickVibes(context, c, fromFiles: true),
                ),
              SquareButton(
                icon: Icons.add,
                tooltip: Platform.isAndroid ? '从手机相册添加图片' : '添加图片或 Vibe 文件',
                onPressed: c.busy ? null : () => pickVibes(context, c),
              ),
            ],
          ),
          if (notice != null) _Notice(notice),
          for (final v in vibes) _VibeTile(key: ObjectKey(v), controller: c, vibe: v),
          if (vibes.isNotEmpty && model.encodesVibes) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Tooltip(
                  message: '用了几张参考图时，按比例缩小各张的参考强度，免得加起来超过推荐值',
                  waitDuration: const Duration(milliseconds: 500),
                  child: CheckRow(
                    label: '标准化参考强度',
                    value: c.params.normalizeReferenceStrength,
                    onChanged: c.busy
                        ? null
                        : (v) => c.update((p) => p.normalizeReferenceStrength = v),
                  ),
                ),
              ),
            ),
            if (enabled > 4)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '第 4 张以后每张 Vibe 每张图加收 2 点'
                  '（现在共 ${max(0, enabled - 4) * 2 * c.params.nSamples} 点）',
                  style: const TextStyle(fontSize: 13, color: Palette.muted),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

List<int> _utf8(String text) => utf8.encode(text);

class _VibeTile extends StatelessWidget {
  const _VibeTile({super.key, required this.controller, required this.vibe});

  final GenerateController controller;
  final VibeReference vibe;

  Future<void> _export(BuildContext context) async {
    final text = await controller.exportVibe(vibe);
    if (!context.mounted) return;
    if (text == null) return showMessage(context, 'Vibe 文件导出失败');
    final name = vibe.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    await _saveFile(context, _utf8(text), '$name.naiv4vibe', 'Vibe 文件', ['naiv4vibe']);
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final v = vibe;
    final busy = c.busy;
    final model = c.params.model;
    final wire = c.params.wireModel;
    final encoded = model.encodesVibes && c.vibeEncoded(v);
    final encoding = c.encodingVibes.contains(v);
    final available = v.image == null ? v.availableExtractions(wire) : const <double>[];

    void changed() => c.referencesChanged();

    return _Tile(
      enabled: v.enabled,
      children: [
        Row(
          children: [
            _Thumb(v.preview, id: v.preview == null ? v.id : null),
            const SizedBox(width: 10),
            Expanded(
              child: model.encodesVibes
                  ? _NameField(
                      name: v.name,
                      onChanged: (name) {
                        v.name = name;
                        changed();
                      },
                    )
                  : const SizedBox.shrink(),
            ),
            if (model.encodesVibes) ...[
              const SizedBox(width: 6),
              if (encoded)
                FlatIconButton(
                  icon: Icons.download,
                  iconSize: 16,
                  tooltip: '下载 Vibe 文件',
                  onPressed: () => _export(context),
                )
              else if (v.image != null)
                Tooltip(
                  message: '现在就编码（不用等生成）',
                  child: OutlinedButton(
                    onPressed: encoding || busy ? null : () => c.encodeVibeNow(v),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 30),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: encoding
                        ? const SizedBox.square(
                            dimension: 12,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('2 点', style: TextStyle(fontSize: 13)),
                  ),
                ),
            ],
            const SizedBox(width: 4),
            FlatIconButton(
              icon: Icons.close,
              iconSize: 14,
              tooltip: '移除',
              onPressed: busy ? null : () => c.removeVibe(v),
            ),
            _EnabledSwitch(
              value: v.enabled,
              onChanged: busy
                  ? null
                  : (on) {
                      v.enabled = on;
                      changed();
                    },
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (v.image != null || !model.encodesVibes)
          NumberSlider(
            label: '信息提取',
            value: v.informationExtracted,
            min: 0.01,
            max: 1,
            step: 0.01,
            onChanged: busy || v.image == null
                ? null
                : (x) {
                    v.informationExtracted = x;
                    changed();
                  },
          )
        else
          Row(
            children: [
              const Text('信息提取', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const Spacer(),
              if (available.isEmpty)
                const Text('—', style: TextStyle(color: Palette.muted))
              else
                NaiDropdown<double>(
                  value: available.contains(v.informationExtracted)
                      ? v.informationExtracted
                      : available.first,
                  items: available,
                  itemLabel: (x) => x.toStringAsFixed(2),
                  enabled: !busy,
                  onSelected: (x) {
                    v.informationExtracted = x;
                    changed();
                  },
                ),
            ],
          ),
        const SizedBox(height: 12),
        NumberSlider(
          label: '参考强度',
          value: v.strength,
          min: 0.01,
          max: 1,
          step: 0.01,
          uncapped: true,
          onChanged: busy
              ? null
              : (x) {
                  v.strength = x;
                  changed();
                },
        ),
        if (!v.worksFor(wire))
          const _Notice('这张 Vibe 是给别的模型用的，生成时会跳过')
        else if (v.image == null && !model.encodesVibes)
          _Notice('这张只有编码，${model.label} 要用原图，生成时会跳过'),
        if (model.encodesVibes && v.image != null && !encoded)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('需要编码，下次生成时会花 2 点', style: TextStyle(fontSize: 13, color: Palette.muted)),
          ),
      ],
    );
  }
}

/// Vibe 的名字：可以直接改，停手 1 秒后保存（官网也是这样）。
class _NameField extends StatefulWidget {
  const _NameField({required this.name, required this.onChanged});

  final String name;
  final ValueChanged<String> onChanged;

  @override
  State<_NameField> createState() => _NameFieldState();
}

class _NameFieldState extends State<_NameField> {
  late final _text = TextEditingController(text: widget.name);
  final _focus = FocusNode();
  Timer? _timer;

  @override
  void didUpdateWidget(_NameField old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && _text.text != widget.name) _text.text = widget.name;
  }

  @override
  void dispose() {
    if (_timer?.isActive ?? false) widget.onChanged(_text.text);
    _timer?.cancel();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 30,
      child: TextField(
        controller: _text,
        focusNode: _focus,
        style: const TextStyle(fontSize: 14),
        decoration: const InputDecoration(
          isDense: true,
          contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        ),
        onChanged: (text) {
          _timer?.cancel();
          _timer = Timer(const Duration(seconds: 1), () => widget.onChanged(text));
        },
      ),
    );
  }
}

/// 左栏「参考图」里的精准参考：照着参考图画同一个角色、画风（V5 还有服装）。
class PreciseCard extends StatelessWidget {
  const PreciseCard({super.key, required this.controller});

  final GenerateController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final refs = c.preciseRefs;
    final notice = c.preciseNotice;
    final model = c.params.model;
    // 官网：重绘时风格类参考的强度加起来超过 0.8 容易变形。
    final styleStrength = c.enabledPrecise
        .where((r) => r.type == ReferenceType.style || r.type == ReferenceType.characterAndStyle)
        .fold<double>(0, (a, r) => a + r.strength);

    return NaiCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CardHeader(
            icon: Icons.person_search_outlined,
            title: '精准参考',
            subtitle: refs.isEmpty ? '照着参考图画角色或画风' : null,
            actions: [
              if (refs.isNotEmpty)
                FlatIconButton(
                  icon: Icons.download,
                  tooltip: '全部打包下载（zip）',
                  onPressed: () => _saveFile(
                    context,
                    c.exportPreciseZip(),
                    'reference_images.zip',
                    '压缩包',
                    ['zip'],
                  ),
                ),
              if (Platform.isAndroid)
                FlatIconButton(
                  icon: Icons.folder_open_outlined,
                  tooltip: '导入精准参考 ZIP 包',
                  onPressed: c.busy ? null : () => pickPrecise(context, c, fromFiles: true),
                ),
              SquareButton(
                icon: Icons.add,
                tooltip: Platform.isAndroid ? '从手机相册添加参考图' : '添加参考图（也可以选打包下载的 zip）',
                onPressed: c.busy ? null : () => pickPrecise(context, c),
              ),
            ],
          ),
          if (!model.isV5 && refs.any((r) => r.type == ReferenceType.costume))
            const _Notice('这个模型不能用服装参考，会跳过'),
          if (c.action == GenerateAction.infill && model.hasPreciseInInpaint && styleStrength > 0.8)
            const _Notice('局部重绘时风格参考的强度太高，可能会变形'),
          if (notice != null) _Notice(notice),
          for (final r in refs) _PreciseTile(key: ObjectKey(r), controller: c, reference: r),
        ],
      ),
    );
  }
}

class _PreciseTile extends StatelessWidget {
  const _PreciseTile({super.key, required this.controller, required this.reference});

  final GenerateController controller;
  final PreciseReference reference;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final r = reference;
    final model = c.params.model;
    final v5 = model.isV5;
    final busy = c.busy;
    final maxStrength = maxPreciseStrength(model);
    final types = ReferenceType.values.where((t) => t.availableFor(model)).toList();

    void changed() => c.referencesChanged();

    return _Tile(
      enabled: r.enabled,
      children: [
        CardHeader(
          leading: _Thumb(r.image),
          title: '类型',
          actions: [
            NaiDropdown<ReferenceType>(
              value: r.type,
              items: types.contains(r.type) ? types : [...types, r.type],
              itemLabel: (t) => t.label,
              enabled: !busy,
              onSelected: (t) {
                r
                  ..type = t
                  ..sameOutfit = t.defaultSameOutfit;
                changed();
              },
            ),
            FlatIconButton(
              icon: Icons.close,
              iconSize: 14,
              tooltip: '移除',
              onPressed: busy ? null : () => c.removePrecise(r),
            ),
            _EnabledSwitch(
              value: r.enabled,
              onChanged: busy
                  ? null
                  : (on) {
                      r.enabled = on;
                      changed();
                    },
            ),
          ],
        ),
        const SizedBox(height: 10),
        NumberSlider(
          label: '强度',
          value: r.strength,
          min: 0,
          max: maxStrength,
          step: v5 ? 0.1 : 0.05,
          uncapped: true,
          onChanged: busy
              ? null
              : (x) {
                  r.strength = x;
                  changed();
                },
        ),
        if (!v5) ...[
          const SizedBox(height: 12),
          NumberSlider(
            label: '保真度',
            value: r.fidelity,
            min: 0,
            max: 1,
            step: 0.05,
            uncapped: true,
            onChanged: busy
                ? null
                : (x) {
                    r.fidelity = x;
                    changed();
                  },
          ),
        ],
        if (v5 && r.type.hasOutfitOption) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: CheckRow(
              label: '保留原服装',
              value: r.sameOutfit,
              onChanged: busy
                  ? null
                  : (x) {
                      r.sameOutfit = x;
                      changed();
                    },
            ),
          ),
        ],
      ],
    );
  }
}

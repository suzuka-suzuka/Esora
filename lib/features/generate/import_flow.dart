import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pasteboard/pasteboard.dart';

import '../../api/metadata_import.dart';
import '../../api/references.dart';
import '../../app/palette.dart';
import '../../core/android_bridge.dart';
import '../../core/image_fields.dart';
import '../../core/image_store.dart';
import '../../core/image_ops.dart';
import '../../core/save_location.dart';
import '../../core/private_image.dart';
import '../../l10n/language.dart';
import 'generate_controller.dart';
import 'widgets.dart';

const imageExtensions = ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif'];
const vibeExtensions = ['naiv4vibe', 'naiv4vibebundle'];

XTypeGroup get imageGroup => XTypeGroup(label: tr.image, extensions: imageExtensions);
XTypeGroup get vibeGroup =>
    XTypeGroup(label: tr.vibeFile, extensions: ['naiv4vibe', 'naiv4vibeBundle']);

String _extension(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
}

bool isVibeFile(String name) => vibeExtensions.contains(_extension(name));
bool isImageFile(String name) => imageExtensions.contains(_extension(name));

void showMessage(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 3)));
}

bool isZipFile(String name) => _extension(name) == 'zip';

/// 单图、批量参考图、图库加图共用手机相册。取消选择时不打开第二个选择器。
Future<T?> pickFromAlbum<T>(
  BuildContext context, {
  required bool multiple,
  required Future<T> Function(List<XFile>) use,
}) async {
  try {
    return await AndroidBridge.withPhotos<T>(
      multiple: multiple,
      use: (paths) => use([for (final path in paths) XFile(path)]),
    );
  } on PlatformException catch (e) {
    if (context.mounted) {
      final text = context.l10n;
      showMessage(context, switch (e.code) {
        'busy' => text.photosBusy,
        'unavailable' => text.photosUnavailable,
        'photo_read' => text.photosReadError,
        _ => e.message ?? text.cannotOpenPhotos,
      });
    }
  } on FileSystemException {
    if (context.mounted) showMessage(context, tr.cannotReadPhotos);
  }
  return null;
}

Future<XFile?> pickImage(BuildContext context) {
  if (!Platform.isAndroid) return openFile(acceptedTypeGroups: [imageGroup]);
  return pickFromAlbum<XFile>(
    context,
    multiple: false,
    use: (files) async {
      final file = files.single;
      return XFile.fromData(await file.readAsBytes(), path: file.name);
    },
  );
}

/// 「导入图片」和图生图的上传，照官网：选一个文件，和拖进窗口一样处理。
Future<void> pickImport(
  BuildContext context,
  GenerateController c, {
  VoidCallback? onBaseReady,
}) async {
  final file = Platform.isAndroid
      ? await pickImage(context)
      : await openFile(
          acceptedTypeGroups: [
            XTypeGroup(
              label: tr.imageOrVibe,
              extensions: [...imageExtensions, ...vibeExtensions, 'zip'],
            ),
          ],
        );
  if (file == null || !context.mounted) return;
  try {
    await _handleFile(context, c, file, onBaseReady: onBaseReady);
  } on FileSystemException catch (e) {
    if (context.mounted) showMessage(context, tr.cannotLoadImage(e.message));
  }
}

/// 一个文件：zip 当精准参考包；Vibe 文件和带 Vibe 的 PNG 当 Vibe 导入；别的图片弹「这张图要怎么用」。
Future<void> _handleFile(
  BuildContext context,
  GenerateController c,
  XFile file, {
  VoidCallback? onBaseReady,
}) async {
  if (isZipFile(file.name)) {
    final error = await c.importPreciseZip(await file.readAsBytes());
    if (error != null && context.mounted) showMessage(context, error);
    return;
  }
  if (isVibeFile(file.name)) return importFilesAsVibes(context, c, [file]);
  final bytes = await file.readAsBytes();
  if (!context.mounted) return;
  if (vibeFileFromPng(bytes) != null) return importFilesAsVibes(context, c, [file]);
  await showImageImportDialog(context, c, bytes, filename: file.name, onBaseReady: onBaseReady);
}

/// 官网的「导入多个文件当 Vibe」：图片（带 Vibe 的 PNG 按 Vibe 文件读）、.naiv4vibe、
/// .naiv4vibeBundle 都加进 Vibe。文件里记了模型时换到那个模型（按最后一个文件）。
Future<void> importFilesAsVibes(
  BuildContext context,
  GenerateController c,
  List<XFile> files,
) async {
  final list = <VibeReference>[];
  String? model;
  for (final f in files) {
    try {
      String? text;
      if (isVibeFile(f.name)) {
        text = await f.readAsString();
      } else {
        final bytes = await f.readAsBytes();
        text = vibeFileFromPng(bytes);
        if (text == null) {
          final v = await c.vibeFromImage(bytes);
          if (v == null) return;
          list.add(v);
          continue;
        }
      }
      final vibes = parseVibeFile(text);
      list.addAll(vibes);
      model = vibes.last.sourceModel ?? c.params.model.id;
    } on FormatException catch (e) {
      if (context.mounted) showMessage(context, tr.vibeImportFailed(f.name, e.message));
      return;
    } on Exception catch (e) {
      if (context.mounted) showMessage(context, tr.vibeReadFailed(f.name, e));
      return;
    }
  }
  if (list.isEmpty) return;
  c.addVibes(list, model: model);
  if (context.mounted) showMessage(context, tr.vibesImported(list.length));
}

/// Vibe 的「添加」：可以选图片，也可以选官网导出的 Vibe 文件，一次多个。
Future<void> pickVibes(BuildContext context, GenerateController c, {bool fromFiles = false}) async {
  if (Platform.isAndroid && !fromFiles) {
    await pickFromAlbum<void>(
      context,
      multiple: true,
      use: (files) async {
        if (context.mounted) await importFilesAsVibes(context, c, files);
      },
    );
    return;
  }
  final files = await openFiles(
    acceptedTypeGroups: [
      XTypeGroup(
        label: tr.imageOrVibe,
        extensions: [...imageExtensions, 'naiv4vibe', 'naiv4vibeBundle'],
      ),
    ],
  );
  if (files.isEmpty || !context.mounted) return;
  await importFilesAsVibes(context, c, files);
}

/// 精准参考的「添加」：图片，或者官网「全部打包下载」的 zip。
Future<void> pickPrecise(
  BuildContext context,
  GenerateController c, {
  bool fromFiles = false,
}) async {
  if (Platform.isAndroid && !fromFiles) {
    await pickFromAlbum<void>(
      context,
      multiple: true,
      use: (files) async {
        if (context.mounted) await _importPrecise(context, c, files);
      },
    );
    return;
  }
  final files = await openFiles(
    acceptedTypeGroups: [
      XTypeGroup(label: tr.imageOrArchive, extensions: [...imageExtensions, 'zip']),
    ],
  );
  if (context.mounted) await _importPrecise(context, c, files);
}

Future<void> _importPrecise(BuildContext context, GenerateController c, List<XFile> files) async {
  for (final f in files) {
    if (isZipFile(f.name)) {
      final error = await c.importPreciseZip(await f.readAsBytes());
      if (error != null && context.mounted) showMessage(context, error);
    } else if (!await c.addPreciseImage(await f.readAsBytes(), filename: f.name)) {
      return;
    }
  }
}

/// 拖进窗口的文件，照官网：
/// - 一个文件：普通图片弹「这张图要怎么用」；带 Vibe 的 PNG 和 Vibe 文件当 Vibe 导入；zip 当精准参考包。
/// - 几个文件：已经有 Vibe 时都当 Vibe；已经有精准参考时都当精准参考；都没有时问放进哪种。
Future<void> handleDroppedFiles(
  BuildContext context,
  GenerateController c,
  List<XFile> files, {
  bool askForTarget = false,
}) async {
  final usable = [
    for (final f in files)
      if (isImageFile(f.name) || isVibeFile(f.name) || isZipFile(f.name)) f,
  ];
  if (usable.isEmpty) {
    showMessage(context, tr.dropSupportedFiles);
    return;
  }
  if (usable.length == 1) return _handleFile(context, c, usable.first);
  if (!askForTarget && (c.vibes.isNotEmpty || usable.any((f) => !isImageFile(f.name)))) {
    return importFilesAsVibes(context, c, usable);
  }
  if (!askForTarget && c.preciseRefs.isNotEmpty) {
    for (final f in usable) {
      if (!await c.addPreciseImage(await f.readAsBytes(), filename: f.name)) return;
    }
    return;
  }
  final target = await showDialog<_Use>(
    context: context,
    builder: (_) => _UseDialog(count: usable.length),
  );
  if (target == null || !context.mounted) return;
  if (target == _Use.vibe) return importFilesAsVibes(context, c, usable);
  for (final f in usable) {
    if (!await c.addPreciseImage(await f.readAsBytes(), filename: f.name)) return;
  }
}

/// 外部分享总是先让用户选用途，即使生成页已经有参考图也不自动追加。
Future<void> importSharedPhotos(
  BuildContext context,
  GenerateController controller,
  List<String> paths,
) async {
  for (final path in paths) {
    final bytes = await File(path).readAsBytes();
    await readImageSize(bytes);
    if (!context.mounted) return;
    if (paths.length == 1) {
      await showImageImportDialog(
        context,
        controller,
        bytes,
        filename: XFile(path).name,
        onBaseReady: controller.previewBaseImage,
      );
      return;
    }
  }
  if (!context.mounted) return;
  await handleDroppedFiles(context, controller, [
    for (final path in paths) XFile(path),
  ], askForTarget: true);
}

/// Ctrl+V：剪贴板里的图片或复制的图片文件。
Future<void> pasteFromClipboard(BuildContext context, GenerateController c) async {
  final files = await Pasteboard.files();
  if (!context.mounted) return;
  final usable = files.where((f) => isImageFile(f) || isVibeFile(f) || isZipFile(f)).toList();
  if (usable.isNotEmpty) {
    await handleDroppedFiles(context, c, [for (final f in usable) XFile(f)]);
    return;
  }
  final image = await Pasteboard.image;
  if (!context.mounted) return;
  if (image == null || image.isEmpty) {
    showMessage(context, tr.noClipboardImage);
    return;
  }
  await showImageImportDialog(context, c, image, filename: 'pasted.png');
}

/// 图库里 Ctrl+V 用：剪贴板里复制的文件；没有文件时是截图之类的图片。
Future<List<XFile>> clipboardFiles() async {
  final files = await Pasteboard.files();
  if (files.isNotEmpty) return [for (final f in files) XFile(f)];
  final image = await Pasteboard.image;
  return [if (image != null && image.isNotEmpty) XFile.fromData(image, path: 'pasted.png')];
}

/// 另存一张图（官网的「下载」；我们生成时已经自动存了一份，这里是另存到别处）。
Future<void> saveEntryAs(BuildContext context, HistoryEntry entry, GenerateController c) async {
  await saveImageCopy(
    context,
    entry.readBytes,
    source: entry.file,
    name: c.settings.privateExport ? null : c.downloadName(entry),
  );
}

Future<void> saveCleanImage(BuildContext context, String path) =>
    saveImageCopy(context, File(path).readAsBytes, source: File(path));

Future<void> saveImageCopy(
  BuildContext context,
  Future<Uint8List> Function() read, {
  required File? source,
  String? name,
}) async {
  try {
    final raw = await read();
    final bytes = name == null ? await privateImage(raw) : raw;
    final ext = imageExtension(bytes);
    final path = await chooseSaveLocation(
      suggestedName: '${name ?? 'Esora-image'}.$ext',
      acceptedTypeGroups: [
        XTypeGroup(label: tr.image, extensions: [ext]),
      ],
    );
    if (path == null) return;
    if (name == null &&
        source != null &&
        await File(path).exists() &&
        await FileSystemEntity.identical(source.path, path)) {
      if (context.mounted) showMessage(context, tr.cleanCopyFailed);
      return;
    }
    await File(path).writeAsBytes(bytes, flush: true);
    await savedFile(path);
    if (context.mounted) showMessage(context, tr.savedFile(path));
  } on FormatException {
    if (context.mounted) showMessage(context, tr.cleanCopyFailed);
  } on Exception catch (e) {
    if (context.mounted) showMessage(context, tr.saveFailed(e.toString()));
  }
}

Future<void> shareImage(BuildContext context, File file, GenerateController c) async {
  try {
    final ok = await shareImageFile(file, clean: c.settings.privateCopy);
    if (!ok && context.mounted) showMessage(context, tr.shareFailed);
  } on FormatException {
    if (context.mounted) showMessage(context, tr.cleanCopyFailed);
  } on Exception {
    if (context.mounted) showMessage(context, tr.shareFailed);
  }
}

/// 生成图、导演工具输入及输出共用同一套剪贴板保护。
Future<void> copyImage(
  BuildContext context,
  GenerateController c,
  Future<Uint8List> Function() read,
) async {
  try {
    final clean = c.settings.privateCopy;
    final bytes = await read();
    await Pasteboard.writeImage(clean ? await privateImage(bytes) : bytes);
    if (context.mounted) showMessage(context, tr.imageCopied);
  } on FormatException {
    if (context.mounted) showMessage(context, tr.cleanCopyFailed);
  } on Exception catch (e) {
    if (context.mounted) showMessage(context, tr.copyFailed(e));
  }
}

enum _Use { vibe, precise }

/// 拖入几张图、当前又没有参考图时：问放进哪种参考。
class _UseDialog extends StatelessWidget {
  const _UseDialog({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    Widget option(_Use use, IconData icon, String title) => ListTile(
      leading: Icon(icon, size: 20),
      title: Text(title),
      onTap: () => Navigator.of(context).pop(use),
    );
    return AlertDialog(
      scrollable: true,
      title: Text(context.l10n.useImages(count)),
      contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            option(_Use.vibe, Icons.blur_on, context.l10n.vibeTransfer),
            option(_Use.precise, Icons.person_search_outlined, context.l10n.preciseReference),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.l10n.cancel)),
      ],
    );
  }
}

/// 官网拿到一张图（拖入、粘贴、打开）时弹的框：上面是图和「图生图 / Vibe 迁移 / 精准参考」三个按钮；
/// 图里有生成参数时下面多一块，勾选要导入的项再点「导入参数」。
/// 选了一种用法或导入了参数时返回 true，直接关掉返回 false。
Future<bool> showImageImportDialog(
  BuildContext context,
  GenerateController c,
  Uint8List bytes, {
  String filename = 'reference.png',
  VoidCallback? onBaseReady,
}) async {
  final fields = await loadImageFields(bytes);
  if (!context.mounted) return false;
  final notices = await showDialog<List<String>>(
    context: context,
    builder: (_) => _ImageImportDialog(
      controller: c,
      image: bytes,
      fields: fields,
      filename: filename,
      onBaseReady: onBaseReady,
    ),
  );
  if (notices != null && notices.isNotEmpty && context.mounted) {
    showMessage(context, notices.join('\n'));
  }
  return notices != null;
}

class _ImageImportDialog extends StatefulWidget {
  const _ImageImportDialog({
    required this.controller,
    required this.image,
    required this.fields,
    required this.filename,
    this.onBaseReady,
  });

  final GenerateController controller;
  final Uint8List image;

  /// 图里的生成参数字段，没有时为空。
  final Map<String, String> fields;
  final String filename;
  final VoidCallback? onBaseReady;

  @override
  State<_ImageImportDialog> createState() => _ImageImportDialogState();
}

class _ImageImportDialogState extends State<_ImageImportDialog> {
  late final GenerateController c = widget.controller;
  late final ImportedMetadata? _data = c.readMetadata(widget.fields);
  late final ImportOptions _o = c.importOptions;

  void _close([List<String>? notices]) => Navigator.of(context).pop(notices);

  Future<void> _use(Future<bool> Function() action) async {
    _close(const []);
    await action();
  }

  void _import() {
    final first = _data!;
    // 照官网：勾了「设置」或导入 Vibe 才换成图的模型，拆提示词时按导入后的模型来，所以按勾选重新读一遍。
    final data = c.readMetadata(
      widget.fields,
      actual: _o.actual && first.hasActualPrompts,
      switchModel: (_o.settings && !first.deprecated) || (_o.vibes && first.vibes.isNotEmpty),
    )!;
    _close(c.applyImport(data, _o));
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final size = MediaQuery.sizeOf(context);
    final compact =
        size.width < 500 || size.height < 500 || MediaQuery.textScalerOf(context).scale(14) > 17;
    Widget group(Widget child) => compact ? child : Expanded(child: child);
    Widget button(IconData icon, String label, Future<bool> Function() action) =>
        OutlinedButton.icon(
          onPressed: () => _use(action),
          icon: Icon(icon, size: 16),
          label: Text(label),
        );
    Widget check(String label, bool value, ValueChanged<bool> set, {bool enabled = true}) =>
        CheckRow(
          label: label,
          value: value,
          onChanged: enabled ? (v) => setState(() => set(v)) : null,
        );
    Widget indented(Widget child) =>
        Padding(padding: const EdgeInsets.only(left: 15), child: child);
    Widget tip(Widget child, String message) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: child),
        const SizedBox(width: 4),
        Tooltip(
          message: message,
          child: Icon(Icons.help_outline, size: 16, color: Palette.faint),
        ),
      ],
    );

    return Dialog(
      insetPadding: compact ? const EdgeInsets.all(12) : null,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 418),
        child: SingleChildScrollView(
          padding: compact ? const EdgeInsets.all(16) : const EdgeInsets.fromLTRB(20, 24, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      context.l10n.useImage,
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                    ),
                  ),
                  FlatIconButton(
                    icon: Icons.close,
                    tooltip: context.l10n.close,
                    onPressed: () => _close(),
                  ),
                ],
              ),
              Container(
                margin: const EdgeInsets.symmetric(vertical: 15),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Palette.inset,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: Palette.border),
                ),
                constraints: compact
                    ? BoxConstraints(maxHeight: (size.height * 0.25).clamp(96, 220))
                    : const BoxConstraints(minHeight: 200, maxHeight: 320),
                child: Image.memory(widget.image, fit: BoxFit.contain),
              ),
              Wrap(
                alignment: WrapAlignment.spaceAround,
                spacing: 10,
                runSpacing: 8,
                children: [
                  button(Icons.photo_outlined, context.l10n.imageToImage, () async {
                    final onReady = widget.onBaseReady;
                    final saved = await c.setBaseImage(widget.image);
                    if (saved) onReady?.call();
                    return saved;
                  }),
                  button(
                    Icons.blur_on,
                    context.l10n.vibeTransfer,
                    () => c.addVibeImage(widget.image),
                  ),
                  button(
                    Icons.person_search_outlined,
                    context.l10n.preciseReference,
                    () => c.addPreciseImage(widget.image, filename: widget.filename),
                  ),
                ],
              ),
              if (data != null) ...[
                const SizedBox(height: 20),
                Text(
                  context.l10n.hasGenerationData,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                Text(
                  context.l10n.importInstead,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                if (data.notReproducible != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      context.l10n.cannotReproduce(data.notReproducible!),
                      style: TextStyle(fontSize: 13, color: Palette.warning),
                    ),
                  ),
                const SizedBox(height: 20),
                Flex(
                  direction: compact ? Axis.vertical : Axis.horizontal,
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: compact
                      ? CrossAxisAlignment.stretch
                      : CrossAxisAlignment.center,
                  children: [
                    group(
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          check(context.l10n.prompt, _o.prompt, (v) => _o.prompt = v),
                          check(context.l10n.negativePrompt, _o.uc, (v) => _o.uc = v),
                          check(context.l10n.character, _o.characters, (v) => _o.characters = v),
                          indented(
                            check(
                              context.l10n.append,
                              _o.appendCharacters,
                              (v) => _o.appendCharacters = v,
                              enabled: _o.characters,
                            ),
                          ),
                          if (data.vibes.isNotEmpty) ...[
                            check(context.l10n.vibeTransfer, _o.vibes, (v) => _o.vibes = v),
                            indented(
                              check(
                                context.l10n.append,
                                _o.appendVibes,
                                (v) => _o.appendVibes = v,
                                enabled: _o.vibes,
                              ),
                            ),
                          ],
                          if (data.deprecated)
                            Padding(
                              padding: EdgeInsets.only(top: 4),
                              child: Text(
                                context.l10n.retiredModel,
                                style: TextStyle(fontSize: 13, color: Palette.warning),
                              ),
                            )
                          else ...[
                            check(context.l10n.settings, _o.settings, (v) => _o.settings = v),
                            check(context.l10n.seed, _o.seed, (v) => _o.seed = v),
                          ],
                        ],
                      ),
                    ),
                    group(
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: compact
                            ? CrossAxisAlignment.start
                            : CrossAxisAlignment.center,
                        children: [
                          if (!compact)
                            FilledButton(
                              onPressed: _import,
                              child: Text(context.l10n.importParameters),
                            ),
                          if (!compact) const SizedBox(height: 20),
                          tip(
                            check(context.l10n.cleanImport, _o.clean, (v) => _o.clean = v),
                            context.l10n.cleanImportHint,
                          ),
                          if (data.hasActualPrompts)
                            tip(
                              check(context.l10n.actualPrompts, _o.actual, (v) => _o.actual = v),
                              context.l10n.actualPromptsHint,
                            ),
                        ],
                      ),
                    ),
                    if (compact) ...[
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _import, child: Text(context.l10n.importParameters)),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 焦点在输入框里时 Ctrl+V 留给输入框。
bool focusInTextField() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  return context.widget is EditableText ||
      context.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// 判断是不是 Ctrl+V（按下）。
bool isPasteKey(KeyEvent event) => _isCtrl(event, LogicalKeyboardKey.keyV);

/// 判断是不是 Ctrl+C（按下）。
bool isCopyKey(KeyEvent event) => _isCtrl(event, LogicalKeyboardKey.keyC);

bool _isCtrl(KeyEvent event, LogicalKeyboardKey key) =>
    event is KeyDownEvent &&
    event.logicalKey == key &&
    HardwareKeyboard.instance.isControlPressed &&
    !HardwareKeyboard.instance.isShiftPressed &&
    !HardwareKeyboard.instance.isAltPressed;

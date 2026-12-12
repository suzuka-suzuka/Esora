import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

/// 把生成的图片原样存进按日期分的文件夹，不重新编码，图里的生成参数会保留。
class ImageStore {
  ImageStore(this.root);

  final Directory root;

  /// 默认是 `<文档>\Esora\images`。
  static Future<ImageStore> open() async {
    final docs = await getApplicationDocumentsDirectory();
    return ImageStore(Directory(_join([docs.path, 'Esora', 'images'])));
  }

  /// 存成 `<日期>\<时分秒>_<种子>.png`（给了 [name] 就用它），重名时加序号。
  Future<File> save(Uint8List bytes, {required int seed, DateTime? time, String? name}) async {
    final t = time ?? DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final dir = Directory(_join([root.path, '${t.year}-${two(t.month)}-${two(t.day)}']));
    await dir.create(recursive: true);

    final base = name ?? '${two(t.hour)}${two(t.minute)}${two(t.second)}_$seed';
    final ext = imageExtension(bytes);
    var file = File(_join([dir.path, '$base.$ext']));
    for (var i = 2; await file.exists(); i++) {
      file = File(_join([dir.path, '${base}_$i.$ext']));
    }
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }
}

/// 按文件头判断图片格式。
String imageExtension(Uint8List bytes) {
  bool starts(List<int> magic) {
    if (bytes.length < magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (bytes[i] != magic[i]) return false;
    }
    return true;
  }

  if (starts(const [0x89, 0x50, 0x4E, 0x47])) return 'png';
  if (starts(const [0xFF, 0xD8, 0xFF])) return 'jpg';
  if (starts(const [0x52, 0x49, 0x46, 0x46]) &&
      bytes.length > 11 &&
      String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
    return 'webp';
  }
  return 'png';
}

String _join(List<String> parts) => parts.join(Platform.pathSeparator);

/// 在资源管理器里打开文件所在位置并选中它。
Future<void> revealInExplorer(String path) async {
  if (Platform.isWindows) {
    await Process.start('explorer.exe', ['/select,', path]);
  }
}

/// 在资源管理器里打开文件夹，不存在就先建出来。
Future<void> openFolder(Directory dir) async {
  await dir.create(recursive: true);
  if (Platform.isWindows) {
    await Process.start('explorer.exe', [dir.path]);
  }
}

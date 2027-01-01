import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';

import 'android_bridge.dart';

/// 把生成的图片原样存进图片文件夹，不重新编码，图里的生成参数会保留。
/// 2027 年 1 月以前的图按日期分在子文件夹里，图库照样能读到。
class ImageStore {
  ImageStore(this.defaultRoot, {String? customPath}) {
    _root = customPath != null && Directory(customPath).isAbsolute
        ? Directory(customPath)
        : defaultRoot;
  }

  final Directory defaultRoot;
  late Directory _root;
  Directory get root => _root;

  /// 先验证新位置能实际创建文件，取消或校验失败时继续使用原目录。
  Future<void> changeRoot(Directory target) async {
    if (!target.isAbsolute) throw FileSystemException('Invalid folder', target.path);
    await target.create(recursive: true);
    final probe = File(
      _join([target.path, 'esora-test-${DateTime.now().microsecondsSinceEpoch}.png']),
    );
    await probe.create(exclusive: true);
    await probe.delete();
    _root = target;
  }

  /// Windows 上是 `<文档>\Esora\images`；Android 上是系统相册的 `Pictures/Esora`，
  /// 相册里看得到，卸载 Esora 也不会删。
  static Future<ImageStore> open({String? customPath}) async {
    if (Platform.isAndroid) {
      final pictures = await AndroidBridge.picturesDir();
      if (pictures != null) {
        return ImageStore(Directory(_join([pictures, 'Esora'])), customPath: customPath);
      }
    }
    final docs = await getApplicationDocumentsDirectory();
    return ImageStore(Directory(_join([docs.path, 'Esora', 'images'])), customPath: customPath);
  }

  /// 存成 [defaultImageName]（给了 [name] 就用它），重名时加序号。
  Future<File> save(Uint8List bytes, {required int? seed, DateTime? time, String? name}) async {
    await root.create(recursive: true);
    final base = name ?? defaultImageName(time ?? DateTime.now(), seed);
    final ext = imageExtension(bytes);
    var file = File(_join([root.path, '$base.$ext']));
    for (var i = 2; await file.exists(); i++) {
      file = File(_join([root.path, '${base}_$i.$ext']));
    }
    await file.writeAsBytes(bytes, flush: true);
    if (Platform.isAndroid) await AndroidBridge.scanFiles([file.path]);
    return file;
  }
}

/// 图片的默认文件名（不含扩展名）：日期_时分秒_种子，比如 `20270101_153012_42`；没有种子就只有
/// 日期和时间。和网页版一样。
String defaultImageName(DateTime t, int? seed) {
  String two(int n) => n.toString().padLeft(2, '0');
  return [
    '${t.year}${two(t.month)}${two(t.day)}',
    '${two(t.hour)}${two(t.minute)}${two(t.second)}',
    ?seed,
  ].join('_');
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

/// 能不能在系统的文件管理器里打开文件夹（只有 Windows 能；手机上这些按钮不显示）。
bool get canOpenFolders => debugAndroidFiles == null ? Platform.isWindows : !debugAndroidFiles!;

/// 手机上「在文件夹中显示」换成「分享」。
bool get canShareFiles => debugAndroidFiles ?? Platform.isAndroid;

/// 测试里假装在安卓上（分享）或电脑上（打开文件夹）。
@visibleForTesting
bool? debugAndroidFiles;

/// 打开系统的分享面板。
Future<void> shareFile(String path) => AndroidBridge.share(path);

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

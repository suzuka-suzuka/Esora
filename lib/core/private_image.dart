import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

import 'android_bridge.dart';

/// 只从像素创建新的静态 PNG。不要沿用 PNG 文本、EXIF、ICC 或 Vibe 数据，
/// 也不要让 NovelAI 在 alpha 最低位写入的 stealth_pngcomp 随副本导出。
Future<Uint8List> privateImage(Uint8List original) async {
  try {
    return await Isolate.run(() => _encodeClean(original));
  } catch (_) {
    // 任何格式或解码错误都应终止操作，绝不回退到原始数据。
    throw const FormatException('Invalid image');
  }
}

Uint8List _encodeClean(Uint8List original) {
  final decoded = img.decodeImage(original, frame: 0);
  if (decoded == null) throw const FormatException();
  final frame = img.bakeOrientation(decoded).convert(format: img.Format.uint8, numChannels: 4);
  final rgba = frame.getBytes();
  for (var i = 3; i < rgba.length; i += 4) {
    // 254/255 恢复成实色，透明图保留透明度（最多相差一级）。
    rgba[i] = rgba[i] >= 254 ? 255 : rgba[i] & 0xfe;
  }
  return img.encodePng(
    img.Image.fromBytes(
      width: frame.width,
      height: frame.height,
      bytes: rgba.buffer,
      bytesOffset: rgba.offsetInBytes,
      numChannels: 4,
    ),
    level: 3,
  );
}

/// 系统分享面板返回时接收方可能还没有读完，保留一天再清理。
Future<bool> shareImageFile(File original, {required bool clean}) async {
  if (!clean) return AndroidBridge.share(original.path);
  final png = await privateImage(await original.readAsBytes());
  final cache = await getTemporaryDirectory();
  final dir = await Directory('${cache.path}/esora-shares').create(recursive: true);
  final now = DateTime.now();
  await for (final item in dir.list(followLinks: false)) {
    if (item is! File) continue;
    try {
      if (now.difference(await item.lastModified()).inDays >= 1) await item.delete();
    } on FileSystemException {
      // 接收方可能还在读取。
    }
  }
  final copy = File('${dir.path}/Esora-${now.microsecondsSinceEpoch}.png');
  await copy.writeAsBytes(png, flush: true);
  return AndroidBridge.share(copy.path);
}

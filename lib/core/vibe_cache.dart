import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

/// 把 Vibe 编码存在本地，同一张图、同一个模型和「信息提取」不用再花点数编码。
class VibeCache {
  VibeCache(this.dir);

  final Directory dir;

  /// Windows 上是 `%APPDATA%\Esora\Esora\vibe_cache`。
  static Future<VibeCache> open() async =>
      VibeCache(Directory('${(await getApplicationSupportDirectory()).path}/vibe_cache'));

  static String fingerprint(Uint8List image) => sha256.convert(image).toString();

  File _file(String hash, String model, double informationExtracted) =>
      File('${dir.path}/${hash}_${model}_${informationExtracted.toStringAsFixed(3)}.bin');

  Future<Uint8List?> read(String hash, String model, double informationExtracted) async {
    final file = _file(hash, model, informationExtracted);
    try {
      return await file.exists() ? await file.readAsBytes() : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> write(String hash, String model, double informationExtracted, Uint8List data) async {
    try {
      await dir.create(recursive: true);
      await _file(hash, model, informationExtracted).writeAsBytes(data, flush: true);
    } on FileSystemException {
      // 存不上只是下次要重新编码。
    }
  }

  /// 有没有存过（用来估算编码费）。
  bool hasSync(String hash, String model, double informationExtracted) {
    try {
      return _file(hash, model, informationExtracted).existsSync();
    } on FileSystemException {
      return false;
    }
  }
}

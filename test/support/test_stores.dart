import 'dart:convert';

import 'package:esora/core/image_store.dart';
import 'package:esora/core/settings.dart';
import 'package:flutter_test/flutter_test.dart';

/// 界面测试只保存快照，不让防抖计时器在模拟时钟里启动真实文件写入。
class MemorySettingsStore extends Fake implements SettingsStore {
  String? _saved;

  @override
  Future<void> save(AppSettings settings) async {
    _saved = jsonEncode(settings.toJson());
  }

  @override
  Future<AppSettings> load() async {
    final saved = _saved;
    if (saved == null) return AppSettings();
    return AppSettings.fromJson(jsonDecode(saved) as Map<String, Object?>);
  }
}

/// 纯界面测试不读写图片。意外访问存图目录或保存图片时让测试直接报错。
class UnusedImageStore extends Fake implements ImageStore {}

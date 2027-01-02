import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// 和 Android 原生代码说话（`android/app/src/main/kotlin/.../MainActivity.kt`，通道 `esora/android`）。
///
/// 只在 Android 上调用；Windows 上这些事各有自己的办法（DPAPI、资源管理器、回收站）。
abstract final class AndroidBridge {
  static const _channel = MethodChannel('esora/android');

  /// 桌面测试可以用临时目录和模拟通道运行 Android 的前后台与分享流程。
  @visibleForTesting
  static Directory? debugSessionCache;

  static bool get supportsSession => Platform.isAndroid || debugSessionCache != null;

  /// 用 Android Keystore 里的密钥加密（AES-GCM），失败时返回 null。
  static Future<String?> seal(String plain) => _call<String>('seal', plain);

  /// 解开 [seal] 的结果；解不开（重装过、数据被改过）时返回 null。
  static Future<String?> open(String sealed) => _call<String>('open', sealed);

  /// 系统相册的 Pictures 文件夹，一般是 `/storage/emulated/0/Pictures`。
  static Future<String?> picturesDir() => _call<String>('picturesDir');

  static Future<String?> chooseImageFolder() => _channel.invokeMethod<String>('chooseImageFolder');

  /// 系统的「下载」文件夹。
  static Future<String?> downloadsDir() => _call<String>('downloadsDir');

  /// 让系统相册马上看到新存的图。
  static Future<void> scanFiles(List<String> paths) async {
    if (paths.isEmpty) return;
    await _call<void>('scanFiles', paths);
  }

  /// 有没有读相册的权限（看得到不是 Esora 自己存的图，比如重装前存的）。
  static Future<bool> hasPhotoAccess() async => await _call<bool>('hasPhotoAccess') ?? false;

  /// 弹系统的权限框，返回给没给。
  static Future<bool> requestPhotoAccess() async =>
      await _call<bool>('requestPhotoAccess') ?? false;

  /// 相册只授权读取用户所选的图片。临时副本仅在 [use] 期间有效。
  static Future<T?> withPhotos<T>({
    required bool multiple,
    required Future<T> Function(List<String> paths) use,
  }) async {
    final cache = await getTemporaryDirectory();
    final dir = await cache.createTemp('esora-photos-');
    try {
      final paths = await _channel.invokeListMethod<String>('pickPhotos', {
        'multiple': multiple,
        'directory': dir.path,
      });
      if (paths == null || paths.isEmpty) return null;
      return await use(paths);
    } finally {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // 系统也可能已回收缓存。
      }
    }
  }

  /// 冷启动的分享由首帧主动读取，已启动时由 onNewIntent 通知。
  static void listenForShares(void Function()? onShared) {
    _channel.setMethodCallHandler(
      onShared == null
          ? null
          : (call) async {
              if (call.method == 'imagesShared') onShared();
            },
    );
  }

  static Future<bool> withSharedPhotos(Future<void> Function(List<String>) use) async {
    final cache = debugSessionCache ?? await getTemporaryDirectory();
    final dir = await cache.createTemp('esora-incoming-');
    try {
      final paths = await _channel.invokeListMethod<String>('takeSharedPhotos', dir.path);
      if (paths == null || paths.isEmpty) return false;
      await use(paths);
      return true;
    } finally {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // 缓存可能已被系统收回。
      }
    }
  }

  /// 只在任务开始时启动服务，后续进度直接更新同一条通知。无参数时停止。
  static Future<bool> generationService({
    String? title,
    String? text,
    String? channelName,
    int? progress,
    bool update = false,
  }) async =>
      await _call<bool>(
        update ? 'generationProgress' : 'generationService',
        title == null
            ? null
            : {'title': title, 'text': text, 'channel': channelName, 'progress': progress},
      ) ??
      false;

  static Future<void> generationResult(String channelName, String title, String text) =>
      _call<void>('generationResult', {'channel': channelName, 'title': title, 'text': text});

  /// 藏起或放回状态栏。
  static Future<void> hideStatusBar(bool hidden) => _call<void>('hideStatusBar', hidden);

  /// 移到系统回收站（相册里能还原 30 天），系统会先让用户确认。返回没移走的文件。
  static Future<List<String>> trash(List<String> paths) async {
    final failed = await _channel.invokeListMethod<String>('trash', paths);
    return failed ?? paths;
  }

  /// 打开系统的分享面板。
  static Future<bool> share(String path) async => await _call<bool>('share', path) ?? false;

  /// 校验 APK 并打开系统安装器。未授权时先打开此应用的安装来源设置。
  static Future<String?> installUpdate(String path) => _call<String>('installUpdate', path);

  static Future<bool> openReleases(String url) async =>
      await _call<bool>('openReleases', url) ?? false;

  static Future<T?> _call<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

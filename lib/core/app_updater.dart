import 'dart:io';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../api/app_updates.dart';
import '../api/proxy.dart';
import '../app/window_frame.dart';
import '../l10n/language.dart';
import 'android_bridge.dart';
import 'settings.dart';

/// 启动检查和「关于」用同一个更新器。手动检查优先，随时读取最新的代理设置。
class AppUpdater {
  AppUpdater(this.settings);

  final AppSettings settings;
  UpdateClient? _active;

  void cancel() {
    _active?.close();
    _active = null;
  }

  Future<T> _request<T>(Future<T> Function(UpdateClient) run) async {
    cancel();
    final client = UpdateClient(
      ProxyHttpClient(mode: settings.proxyMode, address: settings.proxyAddress),
    );
    _active = client;
    try {
      final result = await run(client);
      if (_active != client) throw UpdateException(tr.canceled);
      return result;
    } finally {
      if (_active == client) cancel();
    }
  }

  Future<AppUpdate?> check() => _request((client) => client.check());

  Future<Directory> _cache() async {
    final root = await getApplicationCacheDirectory();
    return Directory.fromUri(root.uri.resolve('esora-updates/'));
  }

  Future<void> clearOldPackages() async {
    try {
      final dir = await _cache();
      if (!await dir.exists()) return;
      final cutoff = DateTime.now().subtract(const Duration(days: 1));
      await for (final file in dir.list(followLinks: false)) {
        if (file is File &&
            file.uri.pathSegments.last.startsWith('Esora-v') &&
            (await file.lastModified()).isBefore(cutoff)) {
          await file.delete();
        }
      }
    } on Exception {
      // 缓存可能还在被另一个实例或系统安装器占用，不影响检查。
    }
  }

  Future<File> download(AppUpdate update, void Function(int) progress) =>
      _request((client) async => client.download(update, await _cache(), progress));

  Future<void> openReleases(AppUpdate? update) async {
    final url = update == null ? '$releasesUrl/latest' : '$releasesUrl/tag/${update.tag}';
    if (Platform.isWindows) {
      await Process.start('explorer.exe', [url], mode: ProcessStartMode.detached);
    } else if (!await AndroidBridge.openReleases(url)) {
      throw UpdateException(tr.cannotOpenBrowser);
    }
  }

  Future<void> install(AppUpdate update, File file) async {
    // 下载完成后用户可能停留很久，交给系统前再次核对路径和实际内容。
    final expected = (await _cache()).uri.resolve(update.filename);
    if (file.uri != expected || !await update.verified(file)) {
      throw const UpdateFileChanged();
    }
    if (Platform.isAndroid) {
      switch (await AndroidBridge.installUpdate(file.path)) {
        case 'opened':
          return;
        case 'permission':
          throw UpdateException(tr.allowInstall);
        case 'invalid':
          throw UpdateException(tr.packageMismatch);
        default:
          throw UpdateException(tr.cannotStartInstaller);
      }
    }
    if (!Platform.isWindows || !kReleaseMode) {
      throw UpdateException(tr.windowsReleaseOnly);
    }
    final dir = File(Platform.resolvedExecutable).parent;
    final installerLanguage = switch (tr.localeName) {
      'zh' => 'zhCN',
      'zh_Hant' => 'zhTW',
      'ja' => 'ja',
      _ => 'en',
    };
    // 用当前副本所在的目录。安装器会保留免安装模式，成功后再拉起新版。
    await Process.start(
      file.path,
      [
        '/SP-',
        '/LANG=$installerLanguage',
        '/SILENT',
        '/NORESTART',
        '/NOCLOSEAPPLICATIONS',
        '/DIR=${dir.path}',
        '/ESORAUPDATE=1',
        '/ESORARESTART=1',
      ],
      workingDirectory: file.parent.path,
      mode: ProcessStartMode.detached,
    );
    await const MethodChannel(windowChannelName).invokeMethod<void>('close');
  }
}

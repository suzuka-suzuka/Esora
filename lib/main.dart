import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'api/proxy.dart';
import 'app/app.dart';
import 'core/error_log.dart';
import 'core/image_store.dart';
import 'core/settings.dart';
import 'core/vibe_cache.dart';
import 'core/vibe_store.dart';
import 'features/gallery/gallery_index.dart';
import 'features/generate/history_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Android 11–14 默认不铺到状态栏和导航栏底下；统一铺满，再由 SafeArea 让开（15 起系统本来就这样）。
  if (Platform.isAndroid) await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  final errorLog = await ErrorLog.open()
    ..install();
  final AppSettings settings;
  final SettingsStore settingsStore;
  final ImageStore imageStore;
  final VibeCache vibeCache;
  final VibeStore vibeStore;
  final HistoryStore historyStore;
  final GalleryStore galleryStore;
  try {
    settingsStore = await SettingsStore.open();
    settings = await settingsStore.load();
    errorLog.secrets = () => [settings.apiKey, ?_proxyPassword(settings.proxyAddress)];
    imageStore = await ImageStore.open(customPath: settings.imageFolder);
    vibeCache = await VibeCache.open();
    vibeStore = await VibeStore.open();
    historyStore = await HistoryStore.open();
    galleryStore = await GalleryStore.open();
  } catch (error, stack) {
    errorLog.record(error, stack, context: '启动时出错');
    rethrow;
  }
  runApp(
    EsoraApp(
      settings: settings,
      settingsStore: settingsStore,
      imageStore: imageStore,
      vibeCache: vibeCache,
      vibeStore: vibeStore,
      historyStore: historyStore,
      galleryStore: galleryStore,
      splash: true,
    ),
  );
}

/// 手动代理里的密码，写错误日志时要抹掉。
String? _proxyPassword(String address) {
  if (!address.contains('@')) return null;
  try {
    return ProxyServer.parse(address).password;
  } on FormatException {
    return null;
  }
}

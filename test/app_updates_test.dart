import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:esora/api/app_updates.dart';
import 'package:esora/app/app.dart';
import 'package:esora/app/shell.dart';
import 'package:esora/app/version.dart';
import 'package:esora/core/app_updater.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/generate_page.dart';
import 'package:esora/l10n/language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_stores.dart';
import 'support/widget_io.dart';

const _bytes = [1, 2, 3, 4];

Map<String, Object?> _release({
  String tag = 'v0.10.0',
  List<UpdateTarget> targets = UpdateTarget.values,
}) => {
  'tag_name': tag,
  'draft': false,
  'prerelease': false,
  'body': '## 下载与安装\n\n安装说明\n\n## 本次更新\n\n- **自动更新**\n\n## 文件校验\n\n其他',
  'assets': [
    for (final target in targets.reversed)
      <String, Object?>{
        'name': 'Esora-$tag-${target.suffix}',
        'size': _bytes.length,
        'digest': 'sha256:${sha256.convert(_bytes)}',
        'state': 'uploaded',
        'browser_download_url': 'https://other.example.com/other.exe',
      },
  ],
};

AppUpdate _update([UpdateTarget target = UpdateTarget.windows]) =>
    AppUpdate.parse(_release(), target, current: '0.2.0')!;

class _Updater extends AppUpdater {
  _Updater(super.settings);

  int checks = 0;
  int installs = 0;
  int downloads = 0;
  bool offline = false;
  bool changed = false;
  AppUpdate? available = _update();
  Completer<File>? pending;

  @override
  Future<void> clearOldPackages() async {}

  @override
  Future<AppUpdate?> check() async {
    checks++;
    if (offline) throw const SocketException('offline');
    return available;
  }

  @override
  Future<File> download(AppUpdate update, void Function(int) progress) async {
    downloads++;
    progress(2);
    if (pending != null) return pending!.future;
    return File('fixture');
  }

  @override
  Future<void> install(AppUpdate update, File file) async {
    if (changed) throw const UpdateFileChanged();
    installs++;
  }
}

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('esora-update-'));
  tearDown(() => temp.deleteSync(recursive: true));

  test('旧设置默认自动检查，可关闭并记住跳过的版本', () async {
    final store = SettingsStore(File.fromUri(temp.uri.resolve('settings.json')));
    final settings = AppSettings.fromJson({});
    expect(settings.autoCheckUpdates, isTrue);
    settings.autoCheckUpdates = false;
    settings.skippedUpdate = 'v0.10.0';
    await store.save(settings);
    final saved = await store.load();
    expect(saved.autoCheckUpdates, isFalse);
    expect(saved.skippedUpdate, 'v0.10.0');
  });

  test('按三段数字比较，过滤相等、旧版本、草稿、预发布和异常标签', () {
    AppUpdate? parse(Object data) => AppUpdate.parse(data, UpdateTarget.windows, current: '0.9.9');
    expect(parse(_release())!.tag, 'v0.10.0');
    expect(parse(_release(tag: 'v1.0.0')), isNotNull);
    expect(parse(_release(tag: 'v0.9.10')), isNotNull);
    expect(parse(_release(tag: 'v0.9.9')), isNull);
    expect(parse(_release(tag: 'v0.8.999')), isNull);
    for (final bad in [
      _release()..['draft'] = true,
      _release()..['prerelease'] = true,
      _release(tag: 'v0.10.0-beta.1'),
      _release(tag: 'v2.3.4/../../x'),
      _release(tag: 'v1.2'),
      _release(targets: [UpdateTarget.arm]),
    ]) {
      expect(() => parse(bad), throwsA(isA<UpdateException>()));
    }
  });

  test('更新提示跟随当前界面语言，兼容单一语言的旧发布说明', () {
    addTearDown(() => setAppLocale(const Locale('zh')));
    final release = _release()
      ..['body'] =
          '## 本次更新\r\n- 简体\r\n## 更新內容\n- 繁體\n'
          "## What's New\n- **English**\n## 変更点\n- 日本語\n## 文件校验\n- SHA256";
    final update = AppUpdate.parse(release, UpdateTarget.windows, current: '0.2.0')!;
    for (final (language, text) in [
      (AppLanguage.simplified, '简体'),
      (AppLanguage.traditional, '繁體'),
      (AppLanguage.english, 'English'),
      (AppLanguage.japanese, '日本語'),
    ]) {
      setAppLocale(language.locale!);
      expect(update.notes, '• $text');
      expect(_update().notes, '• 自动更新');
    }
  });

  test('按当前架构选包，分架构包缺失才回退通用包，提取中文版本说明', () {
    for (final target in UpdateTarget.values) {
      expect(_update(target).target, target);
    }
    expect(_update().filename, 'Esora-v0.10.0-windows-x64-setup.exe');
    expect(_update().notes, '• 自动更新');
    final apk = AppUpdate.parse(
      _release(targets: [UpdateTarget.universal]),
      UpdateTarget.arm64,
      current: '0.1.0',
    );
    expect(apk!.filename, 'Esora-v0.10.0-android.apk');
  });

  test('发布文件必须带有合法的长度和 GitHub SHA-256', () {
    for (final field in [
      {'digest': null},
      {'digest': 'sha256:1234'},
      {'size': 0},
      {'size': 1 << 30},
      {'state': 'starter'},
      {'name': 'Esora-v0.10.0-windows-x64.zip'},
    ]) {
      final data = _release(targets: [UpdateTarget.windows]);
      ((data['assets'] as List).single as Map).addAll(field);
      expect(
        () => AppUpdate.parse(data, UpdateTarget.windows, current: '0.1.0'),
        throwsA(isA<UpdateException>()),
      );
    }
  });

  test('仅从固定仓库检查和下载，不带授权，跟随 GitHub 文件跳转，重复下载先校验缓存', () async {
    final urls = <Uri>[];
    final client = UpdateClient(
      MockClient((request) async {
        expect(request.followRedirects, isFalse);
        expect(request.headers.containsKey('authorization'), isFalse);
        urls.add(request.url);
        return switch (urls.length) {
          1 => http.Response.bytes(utf8.encode(jsonEncode(_release())), 200),
          2 => http.Response(
            '',
            302,
            headers: {'location': 'https://release-assets.githubusercontent.com/test'},
          ),
          _ => http.Response.bytes(_bytes, 200),
        };
      }),
    );
    addTearDown(client.close);
    final update = (await client.check(current: '0.1.0', target: UpdateTarget.arm64))!;
    final progress = <int>[];
    final file = await client.download(update, temp, progress.add);
    expect(await file.readAsBytes(), _bytes);
    expect(progress.last, 4);
    await client.download(update, temp, progress.add);
    expect(urls.map((u) => u.toString()), [
      'https://api.github.com/repos/suzuka-suzuka/Esora/releases/latest',
      'https://github.com/suzuka-suzuka/Esora/releases/download/v0.10.0/Esora-v0.10.0-android-arm64-v8a.apk',
      'https://release-assets.githubusercontent.com/test',
    ]);
    await file.writeAsBytes(_bytes.reversed.toList());
    expect(await update.verified(file), isFalse);
    await client.download(update, temp, progress.add);
    expect(await update.verified(file), isTrue);
    expect(urls.length, 4);
  });

  test('禁止任意外站或明文下载跳转，限流和异常包均不保留待安装文件', () async {
    for (final response in [
      http.Response('', 302, headers: {'location': 'https://github.com.example.com/a'}),
      http.Response('', 302, headers: {'location': 'http://github.com/a'}),
      http.Response('', 429),
      http.Response.bytes([1], 200),
      http.Response.bytes([1, 2, 3, 0], 200),
    ]) {
      final client = UpdateClient(MockClient((_) async => response));
      addTearDown(client.close);
      await expectLater(client.download(_update(), temp, (_) {}), throwsA(isA<UpdateException>()));
      expect(temp.listSync(), isEmpty);
    }
  });

  test('分块下载取消、截断或超长时清理临时文件', () async {
    for (final last in [
      <int>[],
      [3, 4],
      [3, 4, 5],
    ]) {
      final client = UpdateClient(
        MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            Stream.fromIterable([
              [1, 2],
              last,
            ]),
            200,
          ),
        ),
      );
      addTearDown(client.close);
      await expectLater(
        client.download(_update(), temp, (n) {
          if (n == 2 && last.length == 2) client.close();
        }),
        throwsA(isA<UpdateException>()),
      );
      expect(temp.listSync(), isEmpty);
    }
  });

  Future<void> start(WidgetTester t, _Updater updater, {Size size = const Size(1280, 800)}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: AppShell(
          settings: updater.settings,
          settingsStore: MemorySettingsStore(),
          imageStore: ImageStore(temp),
          updater: updater,
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String label) async {
    final target = find.text(label);
    await t.ensureVisible(target);
    await t.tap(target);
    await t.pumpAndSettle();
  }

  testWidgets('启动仅提示，跳过后仍能手动检查，生成任务期间禁止重启', (t) async {
    final u = _Updater(AppSettings());
    await start(t, u);
    expect(u.checks, 1);
    expect(u.downloads, 0);
    await tap(t, '查看更新');
    await tap(t, '跳过此版本');
    expect(u.settings.skippedUpdate, 'v0.10.0');
    await tap(t, '设置');
    await tap(t, '关于');
    expect(find.text('Esora $appVersion'), findsOneWidget);
    await tap(t, '启动时自动检查更新');
    expect(u.settings.autoCheckUpdates, isFalse);
    await tap(t, '检查更新');
    expect(u.checks, 2);
    expect(find.text('跳过此版本'), findsNothing);
    await tap(t, '下载更新');
    expect(u.installs, 0);
    final controller = t
        .widget<GeneratePage>(find.byType(GeneratePage, skipOffstage: false))
        .controller!;
    controller.task = GenerationTask.generate;
    await tap(t, '安装并重启');
    expect(find.textContaining('还有生成任务'), findsOneWidget);
    expect(u.installs, 0);
    controller.task = null;
    u.changed = true;
    await tap(t, '安装并重启');
    expect(find.textContaining('请重新下载'), findsOneWidget);
    u.changed = false;
    await tap(t, '下载更新');
    await tap(t, '安装并重启');
    expect(u.installs, 1);
    await unmountImageUi(t);
  });

  testWidgets('关闭启动检查后只在手动检查时联网，失败可重试', (t) async {
    final u = _Updater(AppSettings(autoCheckUpdates: false))..offline = true;
    await start(t, u);
    expect(u.checks, 0);
    await tap(t, '设置');
    await tap(t, '关于');
    await tap(t, '检查更新');
    expect(find.text('检查更新失败'), findsOneWidget);
    expect(find.text(tr.githubOffline), findsOneWidget);
    u.offline = false;
    u.available = null;
    await tap(t, '重新检查');
    expect(find.text('已是最新版本'), findsOneWidget);
    await tap(t, '关闭');
    await unmountImageUi(t);
  });

  testWidgets('安卓更新失败时只提示检查网络，不引导用户设置代理', (t) async {
    debugSupportsProxySettings = false;
    addTearDown(() => debugSupportsProxySettings = null);
    final u = _Updater(AppSettings(autoCheckUpdates: false))..offline = true;
    await start(t, u);
    await tap(t, '设置');
    await tap(t, '关于');
    await tap(t, '检查更新');
    expect(find.text(tr.githubOfflineDirect), findsOneWidget);
    expect(find.textContaining('代理'), findsNothing);
    await unmountImageUi(t);
  });

  testWidgets('跳过的版本不再自动提醒', (t) async {
    final u = _Updater(AppSettings(skippedUpdate: 'v0.10.0'));
    await start(t, u);
    expect(u.checks, 1);
    expect(find.text('查看更新'), findsNothing);
    await unmountImageUi(t);
  });

  testWidgets('窄屏更新可以取消下载，不会自行安装', (t) async {
    final u = _Updater(AppSettings())..available = _update(UpdateTarget.arm64);
    await start(t, u, size: const Size(320, 640));
    await tap(t, '查看更新');
    expect(find.textContaining('Android ARM64'), findsOneWidget);
    u.pending = Completer<File>();
    await tap(t, '下载更新');
    await tap(t, '取消下载');
    u.pending!.complete(File('fixture'));
    await t.pumpAndSettle();
    expect(u.installs, 0);
    await unmountImageUi(t);
  });
}

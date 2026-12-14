import 'dart:async';
import 'dart:io';

import 'package:esora/api/nai_client.dart';
import 'package:esora/app/app.dart';
import 'package:esora/app/shell.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/generate_page.dart';
import 'package:esora/features/settings/settings_page.dart';
import 'package:esora/features/settings/welcome_page.dart';
import 'package:esora/l10n/language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_stores.dart';
import 'support/widget_io.dart';

class _Client extends Fake implements NaiClient {
  _Client(this.check);

  final Future<AccountInfo> Function() check;
  bool closed = false;

  @override
  Future<AccountInfo> account() => check();

  @override
  void close() => closed = true;
}

void main() {
  late Directory root;
  late MemorySettingsStore store;
  late AppSettings settings;
  late List<AppSettings> attempts;
  late Future<AccountInfo> Function() check;
  late _Client client;
  const info = AccountInfo(anlas: 125, active: true, tier: 3);
  final fields = find.byType(TextField);
  final key = find.descendant(of: find.byType(ApiKeyField), matching: fields);
  String textOf(WidgetTester t, Finder field) => t.widget<TextField>(field).controller!.text;

  setUp(() {
    root = Directory.systemTemp.createTempSync('esora_welcome_');
    store = MemorySettingsStore();
    settings = AppSettings(language: AppLanguage.simplified, tagSuggestions: false);
    attempts = [];
    check = () async => info;
  });

  tearDown(() {
    debugSupportsSystemProxy = null;
    setAppLocale(const Locale('zh'));
    root.deleteSync(recursive: true);
  });

  Future<void> start(WidgetTester t, {Size size = const Size(1240, 800)}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      EsoraApp(
        settings: settings,
        settingsStore: store,
        imageStore: ImageStore(root),
        clientFactory: (draft) {
          attempts.add(draft);
          return client = _Client(check);
        },
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  test('首次启动标记写入设置，旧版已连接用户清空密钥后不再触发引导', () async {
    final file = File.fromUri(root.uri.resolve('settings.json'));
    final disk = SettingsStore(file);
    expect((await disk.load()).needsWelcome, isTrue);
    await file.writeAsString('{"baseUrl":"https://relay.example","apiKey":"test"}');
    final previous = await disk.load();
    expect(previous.needsWelcome, isFalse);
    previous.apiKey = '';
    await disk.save(previous);
    expect((await disk.load()).needsWelcome, isFalse);
    await disk.save(AppSettings(welcomeCompleted: true));
    expect((await disk.load()).needsWelcome, isFalse);
    expect((AppSettings()..apiKeyUnreadable = true).needsWelcome, isFalse);
  });

  testWidgets('官方只填密钥，测试一次后直接带余额进入生成页', (t) async {
    await start(t);
    expect(find.byType(WelcomePage), findsOneWidget);
    expect(find.byType(AppShell), findsNothing);
    expect(fields, findsOneWidget);
    expect(t.widget<TextField>(key).obscureText, isTrue);
    await tap(t, find.text(tr.getApiKey));
    expect(find.text(tr.getApiKeyHint), findsOneWidget);
    await tap(t, find.text(tr.connectAndContinue));
    expect(find.text(tr.missingKey), findsOneWidget);
    expect(attempts, isEmpty);
    await t.enterText(key, '  pst-test  ');
    expect(settings.apiKey, isEmpty);
    await tap(t, find.text(tr.connectAndContinue));
    expect(attempts.single.baseUrl, NaiClient.officialUrl);
    expect(attempts.single.apiKey, 'pst-test');
    expect(client.closed, isTrue);
    expect((await store.load()).apiKey, 'pst-test');
    expect((await store.load()).welcomeCompleted, isTrue);
    expect(t.widget<GeneratePage>(find.byType(GeneratePage)).controller!.account, same(info));
    await unmountImageUi(t);
  });

  testWidgets('跳过不保存草稿，重启直达生成，未连接可重新配置并保留提示词', (t) async {
    settings.params.prompt = 'sunrise';
    await start(t);
    await t.enterText(key, 'discard');
    await tap(t, find.text(tr.thirdPartyService));
    await t.enterText(fields.first, 'https://discard.example');
    await t.enterText(key, 'discard too');
    await tap(t, find.text(tr.skipForNow));
    expect(attempts, isEmpty);
    settings = await store.load();
    expect(settings.baseUrl, isEmpty);
    expect(settings.apiKey, isEmpty);
    expect(settings.welcomeCompleted, isTrue);
    await unmountImageUi(t);
    await start(t);
    final controller = t.widget<GeneratePage>(find.byType(GeneratePage)).controller;
    await tap(t, find.text(tr.disconnected));
    expect(find.byType(WelcomePage), findsOneWidget);
    await t.enterText(key, 'pst-new');
    await tap(t, find.text(tr.connectAndContinue));
    expect(t.widget<GeneratePage>(find.byType(GeneratePage)).controller, same(controller));
    expect(controller!.params.prompt, 'sunrise');
    expect(controller.account, same(info));
    expect(attempts, hasLength(1));
    expect((await store.load()).apiKey, 'pst-new');
    await unmountImageUi(t);
  });

  testWidgets('两种服务分别保留输入，手机手动代理校验通过后只提交第三方配置', (t) async {
    debugSupportsSystemProxy = false;
    settings.proxyMode = ProxyMode.none;
    await start(t, size: const Size(360, 740));
    expect(find.text(tr.skipForNow).hitTestable(), findsOneWidget);
    await t.enterText(key, 'pst-official');
    await tap(t, find.byTooltip(tr.show));
    await tap(t, find.text(tr.thirdPartyService));
    expect(textOf(t, key), isEmpty);
    expect(t.widget<TextField>(key).obscureText, isTrue);
    await t.enterText(key, 'third-party');
    await tap(t, find.text(tr.connectAndContinue));
    expect(find.text(tr.missingServer), findsOneWidget);
    await t.enterText(fields.first, '  https://relay.example  ');
    await tap(t, find.text(tr.officialService));
    expect(textOf(t, key), 'pst-official');
    expect(t.widget<TextField>(key).obscureText, isTrue);
    await tap(t, find.text(tr.thirdPartyService));
    expect(textOf(t, key), 'third-party');
    await tap(t, find.text(tr.proxySettings));
    expect(find.text(tr.followSystem), findsNothing);
    await tap(t, find.text(tr.useManualProxy));
    await t.enterText(fields.last, 'socks5://localhost:7890');
    await tap(t, find.text(tr.connectAndContinue));
    expect(find.text(tr.socksUnsupported), findsOneWidget);
    expect(attempts, isEmpty);
    await t.enterText(fields.last, '127.0.0.1:7890');
    await tap(t, find.text(tr.connectAndContinue));
    final saved = await store.load();
    for (final s in [attempts.single, saved]) {
      expect(s.apiKey, 'third-party');
      expect(s.baseUrl, 'https://relay.example');
      expect(s.proxyMode, ProxyMode.manual);
      expect(s.proxyAddress, '127.0.0.1:7890');
    }
    await unmountImageUi(t);
  });

  testWidgets('密钥被拒后可改，网络错误允许保存后进入，不会自动保存', (t) async {
    check = () async => throw NaiException('denied', statusCode: 401);
    await start(t);
    await t.enterText(key, 'pst-1');
    await tap(t, find.text(tr.connectAndContinue));
    expect(find.text(tr.invalidKey), findsOneWidget);
    expect(find.text(tr.saveAndContinue), findsNothing);
    expect(textOf(t, key), 'pst-1');
    expect(settings.welcomeCompleted, isFalse);
    check = () async => throw NaiException('offline');
    await t.enterText(key, 'pst-2');
    await tap(t, find.text(tr.connectAndContinue));
    expect(find.text('offline'), findsOneWidget);
    expect(settings.apiKey, isEmpty);
    await tap(t, find.text(tr.saveAndContinue));
    expect(find.byType(GeneratePage), findsOneWidget);
    expect((await store.load()).apiKey, 'pst-2');
    await unmountImageUi(t);
  });

  for (final skip in [true, false]) {
    testWidgets('验证中${skip ? "跳过" : "切换服务"}，迟到结果不能保存密钥', (t) async {
      final pending = Completer<AccountInfo>();
      check = () => pending.future;
      await start(t);
      await t.enterText(key, 'pst-old');
      await t.tap(find.text(tr.connectAndContinue));
      await t.pump();
      expect(find.text(tr.testingConnection), findsOneWidget);
      await t.tap(find.text(skip ? tr.skipForNow : tr.thirdPartyService));
      await t.pumpAndSettle();
      expect(client.closed, isTrue);
      pending.complete(info);
      await t.pumpAndSettle();
      expect(settings.welcomeCompleted, skip);
      expect((await store.load()).apiKey, isEmpty);
      expect(settings.apiKey, isEmpty);
      expect(find.byType(WelcomePage), skip ? findsNothing : findsOneWidget);
      await unmountImageUi(t);
    });
  }

  testWidgets('再次打开引导后按返回键，退场动画中收到的验证结果也不会生效', (t) async {
    settings.welcomeCompleted = true;
    final pending = Completer<AccountInfo>();
    check = () => pending.future;
    await start(t);
    await tap(t, find.text(tr.disconnected));
    await t.enterText(key, 'pst-cancel');
    await t.tap(find.text(tr.connectAndContinue));
    await t.pump();
    await t.binding.handlePopRoute();
    expect(client.closed, isTrue);
    pending.complete(info);
    await t.pumpAndSettle();
    expect(find.byType(GeneratePage), findsOneWidget);
    expect(settings.apiKey, isEmpty);
    await unmountImageUi(t);
  });

  testWidgets('旧用户直接进入，密钥失效时点提示可修正', (t) async {
    settings
      ..baseUrl = NaiClient.officialUrl
      ..apiKey = 'expired';
    check = () async => throw NaiException('expired', statusCode: 403);
    await start(t);
    expect(find.byType(WelcomePage), findsNothing);
    await tap(t, find.text(tr.invalidKey));
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(textOf(t, key), 'expired');
    await unmountImageUi(t);
  });

  testWidgets('四语切换、键盘弹出及窗口变宽保留输入，跳过后记住语言', (t) async {
    await start(t, size: const Size(320, 640));
    expect(find.text(tr.skipForNow).hitTestable(), findsOneWidget);
    await t.enterText(key, 'draft');
    t.view.viewInsets = const FakeViewPadding(bottom: 286);
    await t.pumpAndSettle();
    await t.ensureVisible(find.text(tr.skipForNow));
    await t.pumpAndSettle();
    expect(find.text(tr.skipForNow).hitTestable(), findsOneWidget);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    for (final lang in [AppLanguage.traditional, AppLanguage.japanese, AppLanguage.english]) {
      await tap(t, find.byKey(const ValueKey('welcome-language')));
      await tap(t, find.text(lang.nativeName!).last);
      expect(find.text(tr.welcomeTitle), findsOneWidget);
      expect(settings.language, lang);
      expect(textOf(t, key), 'draft');
    }
    t.view.physicalSize = const Size(1000, 640);
    await t.pumpAndSettle();
    expect(textOf(t, key), 'draft');
    await tap(t, find.text(tr.skipForNow));
    expect((await store.load()).language, AppLanguage.english);
    await unmountImageUi(t);
  });
}

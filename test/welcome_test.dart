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
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
    debugSupportsProxySettings = null;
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

  void expectSelector(WidgetTester t) {
    double right = 0;
    for (final label in ['星绘', tr.officialService, tr.thirdPartyService]) {
      final choice = find.text(label).hitTestable();
      expect(choice, findsOneWidget);
      final rect = t.getRect(choice);
      expect(rect.left, greaterThanOrEqualTo(right));
      expect(rect.right, lessThanOrEqualTo(320));
      right = rect.right;
    }
  }

  testWidgets('默认选星绘，填入密钥就能连接内置地址', (t) async {
    await start(t);
    expect(fields, findsOneWidget);
    expect(t.widget<TextField>(key).decoration!.hintText, 'skr_…');
    expect(find.text(tr.getApiKey), findsNothing);
    await t.enterText(key, '  skr_test  ');
    await tap(t, find.text(tr.connectAndContinue));
    expect(attempts.single.baseUrl, 'https://relay.tenshimomone.com');
    expect(attempts.single.apiKey, 'skr_test');
    final saved = await store.load();
    expect(saved.baseUrl, NaiClient.xinghuiUrl);
    expect(saved.apiKey, 'skr_test');
    await unmountImageUi(t);
  });

  for (final (url, hint) in [
    ('https://RELAY.tenshimomone.com:8443/custom/', 'skr_…'),
    ('image.novelai.net/', 'pst-…'),
    ('https://image.novelai.net.example/path', null),
  ]) {
    testWidgets('按已有地址的主机选择服务并保留原地址 $url', (t) async {
      settings.baseUrl = url;
      await start(t);
      expect(t.widget<TextField>(key).decoration!.hintText, hint);
      expect(find.text(tr.getApiKey), hint == 'pst-…' ? findsOneWidget : findsNothing);
      expect(find.text(tr.serverUrl), hint == null ? findsOneWidget : findsNothing);
      if (hint == null) expect(textOf(t, fields.first), url);
      await t.enterText(key, 'test');
      await tap(t, find.text(tr.connectAndContinue));
      expect(attempts.single.baseUrl, url);
      expect((await store.load()).baseUrl, url);
      await unmountImageUi(t);
    });
  }

  testWidgets('官方只填密钥，测试一次后直接带余额进入生成页', (t) async {
    await start(t);
    expect(find.byType(WelcomePage), findsOneWidget);
    expect(find.byType(AppShell), findsNothing);
    expect(fields, findsOneWidget);
    expect(t.widget<TextField>(key).obscureText, isTrue);
    await tap(t, find.text(tr.officialService));
    expect(t.widget<TextField>(key).decoration!.hintText, 'pst-…');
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
    await tap(t, find.text(tr.officialService));
    await t.enterText(key, 'pst-new');
    await tap(t, find.text(tr.connectAndContinue));
    expect(t.widget<GeneratePage>(find.byType(GeneratePage)).controller, same(controller));
    expect(controller!.params.prompt, 'sunrise');
    expect(controller.account, same(info));
    expect(attempts, hasLength(1));
    expect((await store.load()).apiKey, 'pst-new');
    await unmountImageUi(t);
  });

  testWidgets('安卓引导不显示代理，三种服务分别保留输入，只提交选中的第三方配置', (t) async {
    debugSupportsProxySettings = false;
    settings = AppSettings(language: AppLanguage.simplified, tagSuggestions: false);
    await start(t, size: const Size(360, 740));
    expect(find.text(tr.proxySettings), findsNothing);
    expect(find.text(tr.skipForNow).hitTestable(), findsOneWidget);
    await t.enterText(key, 'skr_xinghui');
    await tap(t, find.text(tr.officialService));
    expect(textOf(t, key), isEmpty);
    await t.enterText(key, 'pst-official');
    await tap(t, find.byTooltip(tr.show));
    await tap(t, find.text(tr.thirdPartyService));
    expect(textOf(t, key), isEmpty);
    expect(t.widget<TextField>(key).obscureText, isTrue);
    expect(t.widget<TextField>(key).decoration!.hintText, isNull);
    expect(find.text(tr.getApiKey), findsNothing);
    await t.enterText(key, 'third-party');
    await tap(t, find.text(tr.connectAndContinue));
    expect(find.text(tr.missingServer), findsOneWidget);
    await t.enterText(fields.first, '  https://relay.example  ');
    await tap(t, find.text('星绘'));
    expect(textOf(t, key), 'skr_xinghui');
    await tap(t, find.text(tr.officialService));
    expect(textOf(t, key), 'pst-official');
    expect(t.widget<TextField>(key).obscureText, isTrue);
    await tap(t, find.text(tr.thirdPartyService));
    expect(textOf(t, key), 'third-party');
    expect(find.text(tr.proxySettings), findsNothing);
    expect(find.text(tr.followSystem), findsNothing);
    await tap(t, find.text(tr.connectAndContinue));
    final saved = await store.load();
    for (final s in [attempts.single, saved]) {
      expect(s.apiKey, 'third-party');
      expect(s.baseUrl, 'https://relay.example');
      expect(s.proxyMode, ProxyMode.none);
      expect(s.proxyAddress, isEmpty);
    }
    await unmountImageUi(t);
  });

  testWidgets('安卓平板引导隐藏代理，网络异常只提示检查网络连接', (t) async {
    debugSupportsProxySettings = false;
    settings = AppSettings(language: AppLanguage.simplified);
    check = () async => throw const SocketException('offline');
    await start(t);
    expect(find.text(tr.proxySettings), findsNothing);
    await t.enterText(key, 'skr_test');
    await tap(t, find.text(tr.connectAndContinue));
    expect(find.text(tr.connectFailedDirect), findsOneWidget);
    expect(find.textContaining('代理'), findsNothing);
    await unmountImageUi(t);
  });

  testWidgets('Windows 引导保留手动代理校验，连接成功后保存所选代理', (t) async {
    await start(t);
    await t.enterText(key, 'skr_test');
    await tap(t, find.text(tr.proxySettings));
    await tap(t, find.text(tr.followSystem));
    await tap(t, find.text(tr.manualProxy).last);
    await t.enterText(fields.last, 'socks5://localhost:7890');
    await tap(t, find.text(tr.connectAndContinue));
    expect(find.text(tr.socksUnsupported), findsOneWidget);
    expect(attempts, isEmpty);
    await t.enterText(fields.last, '127.0.0.1:7890');
    await tap(t, find.text(tr.connectAndContinue));
    for (final s in [attempts.single, await store.load()]) {
      expect(s.proxyMode, ProxyMode.manual);
      expect(s.proxyAddress, '127.0.0.1:7890');
    }
    await unmountImageUi(t);
  });

  testWidgets('密钥被拒后可改，网络错误允许保存后进入，不会自动保存', (t) async {
    check = () async => throw NaiException('denied', statusCode: 401);
    await start(t);
    await tap(t, find.text(tr.officialService));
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
      await t.enterText(key, 'skr_old');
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
    await t.enterText(key, 'skr_cancel');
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
    expectSelector(t);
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
      expectSelector(t);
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

  testWidgets('连接设置独立保存草稿，测试只发送所选服务的密钥，清空当前密钥立刻生效', (t) async {
    const original = 'https://IMAGE.novelai.net:8443/api/';
    settings
      ..baseUrl = original
      ..apiKey = 'pst-legacy'
      ..proxyMode = ProxyMode.manual
      ..proxyAddress = 'localhost:7890';
    final previous = settings.toJson();
    final sent = <(String, String?)>[];
    var changes = 0;
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1200, 800);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsPage(
            settings: settings,
            imageStore: UnusedImageStore(),
            onChanged: () => changes++,
            clientFactory: (s) => NaiClient(
              baseUrl: s.baseUrl,
              apiKey: s.apiKey,
              httpClient: MockClient((request) async {
                sent.add((request.url.toString(), request.headers['Authorization']));
                return http.Response('{}', 200);
              }),
            ),
          ),
        ),
      ),
    );
    expect(textOf(t, key), 'pst-legacy');
    expect(find.text(tr.serverUrl), findsNothing);
    await tap(t, find.text('星绘'));
    expect(textOf(t, key), isEmpty);
    await tap(t, find.text(tr.testConnection));
    expect(find.text(tr.missingKey), findsOneWidget);
    await tap(t, find.text(tr.thirdPartyService));
    expect(textOf(t, fields.first), isEmpty);
    expect(textOf(t, key), isEmpty);
    await t.enterText(key, 'third');
    await tap(t, find.text(tr.testConnection));
    expect(find.text(tr.missingServer), findsOneWidget);
    expect(sent, isEmpty);
    expect(settings.toJson(), previous);
    expect(changes, 0);
    await t.enterText(fields.first, ' https://third.example/ ');
    expect(settings.baseUrl, 'https://third.example/');
    expect(settings.apiKey, 'third');
    expect(changes, 1);
    await tap(t, find.text(tr.testConnection));
    await tap(t, find.text('星绘'));
    expect(settings.apiKey, 'third');
    expect(changes, 1);
    await t.enterText(key, ' skr_abc ');
    expect(settings.baseUrl, NaiClient.xinghuiUrl);
    expect(settings.apiKey, 'skr_abc');
    await tap(t, find.text(tr.testConnection));
    await tap(t, find.text(tr.officialService));
    expect(textOf(t, key), 'pst-legacy');
    expect(settings.baseUrl, original);
    await tap(t, find.text(tr.testConnection));
    expect(sent, [
      ('https://third.example/user/subscription', 'Bearer third'),
      ('https://relay.tenshimomone.com/user/subscription', 'Bearer skr_abc'),
      ('https://image.novelai.net:8443/api/user/subscription', 'Bearer pst-legacy'),
    ]);
    await tap(t, find.text(tr.thirdPartyService));
    expect(textOf(t, fields.first), ' https://third.example/ ');
    expect(textOf(t, key), 'third');
    await t.enterText(fields.first, 'https://third.example/new-path');
    expect(textOf(t, key), 'third');
    expect(settings.baseUrl, 'https://third.example/new-path');
    // 改地址时填好的密钥留着。
    await t.enterText(fields.first, 'https://other.example/');
    expect(textOf(t, key), 'third');
    expect(settings.baseUrl, 'https://other.example/');
    await t.enterText(key, '');
    expect(settings.apiKey, isEmpty);
    expect(settings.baseUrl, 'https://other.example/');
    expect(settings.proxyMode, ProxyMode.manual);
    expect(settings.proxyAddress, 'localhost:7890');
    expect(changes, 7);
  });

  testWidgets('连接设置切换代理和测试连接时，两个控件始终对齐且尺寸不变', (t) async {
    debugSupportsProxySettings = true;
    t.view.devicePixelRatio = 1.25;
    t.view.physicalSize = const Size(1500, 1000);
    addTearDown(t.view.reset);
    settings
      ..baseUrl = NaiClient.xinghuiUrl
      ..apiKey = 'test';
    final result = Completer<AccountInfo>();
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: SettingsPage(
            settings: settings,
            imageStore: UnusedImageStore(),
            onChanged: () {},
            clientFactory: (_) => _Client(() => result.future),
          ),
        ),
      ),
    );
    final dropdown = find.byType(PopupMenuButton<ProxyMode>);
    final initial = t.getRect(dropdown);
    void expectAligned(String label) {
      // 按钮外层还有点击热区，这里量实际画出边框的 Material。
      final button = find.widgetWithText(OutlinedButton, label);
      final border = t.getRect(find.descendant(of: button, matching: find.byType(Material)));
      expect(t.getRect(dropdown), initial);
      expect(border.left, initial.left);
      expect(border.size, initial.size);
    }

    expectAligned(tr.testConnection);
    for (final mode in [ProxyMode.manual, ProxyMode.none]) {
      await tap(t, dropdown);
      await tap(t, find.text(mode.label).last);
      expect(settings.proxyMode, mode);
      expectAligned(tr.testConnection);
    }
    await tap(t, find.text(tr.testConnection));
    expectAligned(tr.testingConnection);
    result.complete(info);
    await t.pumpAndSettle();
    expectAligned(tr.testConnection);
  });

  testWidgets('手机连接设置四种语言都放得下，分类显示内置服务名称或第三方主机', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 640);
    addTearDown(t.view.reset);
    debugSupportsProxySettings = false;
    for (final language in AppLanguage.values.where((l) => l.locale != null)) {
      setAppLocale(language.locale!);
      for (final (url, label, hint) in [
        ('relay.tenshimomone.com/', '星绘', 'skr_…'),
        ('https://image.novelai.net:8443/', tr.officialService, 'pst-…'),
        ('third.example/path/', 'third.example', null),
      ]) {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SettingsPage(
                key: ValueKey((language, url)),
                settings: AppSettings(baseUrl: url, apiKey: 'initial'),
                imageStore: UnusedImageStore(),
                onChanged: () {},
              ),
            ),
          ),
        );
        expect(find.text(label), findsOneWidget);
        await tap(t, find.text(tr.connection));
        expectSelector(t);
        expect(find.byType(ProxyFields), findsNothing);
        expect(textOf(t, key), 'initial');
        expect(t.widget<TextField>(key).decoration!.hintText, hint);
        expect(find.text(tr.serverUrl), hint == null ? findsOneWidget : findsNothing);
      }
    }
  });
}

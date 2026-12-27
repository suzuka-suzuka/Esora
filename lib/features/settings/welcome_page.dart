import 'dart:io' show FileSystemException;

import 'package:material_ui/material_ui.dart';

import '../../api/nai_client.dart';
import '../../api/proxy.dart';
import '../../app/esora_logo.dart';
import '../../app/palette.dart';
import '../../app/version.dart';
import '../../core/settings.dart';
import '../../l10n/language.dart';
import '../generate/generate_controller.dart' show ClientFactory;
import '../generate/widgets.dart';
import 'settings_page.dart';

/// 连接草稿只在这一页存活。切换服务、验证失败或跳过都不能把草稿写进全局设置。
class WelcomePage extends StatefulWidget {
  const WelcomePage({
    super.key,
    required this.settings,
    required this.settingsStore,
    required this.clientFactory,
    required this.onLanguageChanged,
    required this.onFinished,
  });

  final AppSettings settings;
  final SettingsStore settingsStore;
  final ClientFactory clientFactory;
  final VoidCallback onLanguageChanged;
  final ValueChanged<AccountInfo?> onFinished;

  @override
  State<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends State<WelcomePage> {
  late final _server = TextEditingController(text: widget.settings.baseUrl);
  final _officialKey = TextEditingController();
  final _customKey = TextEditingController();
  late final _proxy = TextEditingController(text: widget.settings.proxyAddress);
  late ProxyMode _mode = widget.settings.proxyMode;
  late bool _custom = _server.text.isNotEmpty && _server.text != NaiClient.officialUrl;
  bool _proxyOpen = false;
  bool _helpOpen = false;
  bool _saving = false;
  bool _allowOffline = false;
  String? _serverError;
  String? _keyError;
  String? _error;
  NaiClient? _checking;

  String get _url => _custom ? _server.text.trim() : NaiClient.officialUrl;
  TextEditingController get _key => _custom ? _customKey : _officialKey;

  @override
  void dispose() {
    _cancelCheck();
    _server.dispose();
    _officialKey.dispose();
    _customKey.dispose();
    _proxy.dispose();
    super.dispose();
  }

  void _cancelCheck() {
    final client = _checking;
    _checking = null;
    client?.close();
  }

  void _edited() {
    _cancelCheck();
    setState(() {
      _serverError = _keyError = _error = null;
      _allowOffline = false;
    });
  }

  Future<void> _connect({bool offline = false}) async {
    if (_checking != null || _saving || (offline && !_allowOffline)) return;
    FocusScope.of(context).unfocus();
    _edited();
    try {
      NaiClient.parseBaseUrl(_url);
    } on NaiException catch (e) {
      setState(() => _serverError = e.message);
      return;
    }
    if (_key.text.trim().isEmpty) {
      setState(() => _keyError = tr.missingKey);
      return;
    }
    if (_mode == ProxyMode.manual) {
      try {
        ProxyServer.parse(_proxy.text);
      } on FormatException catch (e) {
        setState(() {
          _proxyOpen = true;
          if (_proxy.text.trim().isEmpty) _error = e.message;
        });
        return;
      }
    }
    final draft = AppSettings(
      baseUrl: _url,
      apiKey: _key.text.trim(),
      proxyMode: _mode,
      proxyAddress: _proxy.text.trim(),
    );
    if (offline) return _finish(draft: draft);

    NaiClient? client;
    try {
      client = widget.clientFactory(draft);
      setState(() => _checking = client);
      final account = await client.account();
      if (!mounted || _checking != client) return;
      await _finish(draft: draft, account: account);
    } on NaiException catch (e) {
      if (!mounted || _checking != client) return;
      setState(() {
        if (e.statusCode == 401 || e.statusCode == 403) {
          _keyError = tr.invalidKey;
        } else {
          _error = e.message;
          _allowOffline = e.statusCode == null || e.statusCode! >= 500;
        }
      });
    } on Exception {
      if (mounted && _checking == client) setState(() => _error = tr.connectFailed);
    } finally {
      if (mounted && _checking == client) {
        client?.close();
        setState(() => _checking = null);
      }
    }
  }

  Future<void> _finish({AppSettings? draft, AccountInfo? account}) async {
    if (_saving) return;
    _cancelCheck();
    setState(() => _saving = true);
    final settings = widget.settings..welcomeCompleted = true;
    if (draft != null) {
      settings
        ..baseUrl = draft.baseUrl
        ..apiKey = draft.apiKey
        ..apiKeyUnreadable = false
        ..proxyMode = draft.proxyMode
        ..proxyAddress = draft.proxyAddress;
    }
    try {
      await widget.settingsStore.save(settings);
    } on FileSystemException {
      // 存储不可写时也允许使用应用。
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr.settingsSaveFailed)));
      }
    }
    if (mounted) widget.onFinished(account);
  }

  @override
  Widget build(BuildContext context) {
    final lang = context.l10n;
    final languages = NaiDropdown<AppLanguage>(
      key: const ValueKey('welcome-language'),
      value: widget.settings.language,
      items: AppLanguage.values,
      itemLabel: (l) => l.nativeName ?? lang.systemLanguage,
      icon: Icons.language,
      height: 36,
      radius: 10,
      tooltip: lang.appLanguage,
      onSelected: (value) {
        widget.settings.language = value;
        _edited();
        widget.onLanguageChanged();
      },
    );

    return PopScope(
      canPop: !_saving,
      onPopInvokedWithResult: (didPop, _) {
        // 从「未连接」进入时，返回动画结束前页面仍然 mounted。
        if (didPop) _cancelCheck();
      },
      child: Scaffold(
        body: AbsorbPointer(
          absorbing: _saving,
          child: LayoutBuilder(
            builder: (context, size) {
              final wide = size.maxWidth >= 800;
              final form = Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 492),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(wide ? 36 : 24, wide ? 16 : 0, wide ? 36 : 24, 24),
                    child: _form(wide),
                  ),
                ),
              );
              final menu = Padding(
                padding: EdgeInsets.all(wide ? 24 : 14),
                child: Row(
                  mainAxisAlignment: wide ? MainAxisAlignment.end : MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!wide)
                      Flexible(
                        child: TextButton(
                          onPressed: _saving ? null : _finish,
                          style: TextButton.styleFrom(
                            backgroundColor: Palette.raised,
                            minimumSize: const Size(0, 44),
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          child: Text(tr.skipForNow),
                        ),
                      ),
                    Flexible(child: languages),
                  ],
                ),
              );
              if (!wide) {
                final height = (MediaQuery.sizeOf(context).height * .36).clamp(158.0, 360.0);
                return SingleChildScrollView(
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  child: Column(
                    children: [
                      SizedBox(
                        height: height,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [const _BrandPanel(compact: true), menu],
                        ),
                      ),
                      form,
                    ],
                  ),
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Expanded(child: _BrandPanel(compact: false)),
                  SizedBox(
                    width: (size.maxWidth * .48).clamp(432.0, 700.0),
                    child: SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: size.maxHeight),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [menu, form, const SizedBox(height: 48)],
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _form(bool wide) {
    final busy = _checking != null || _saving;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          tr.welcomeTitle,
          style: TextStyle(fontSize: wide ? 32 : 26, fontWeight: FontWeight.w700, height: 1.25),
        ),
        const SizedBox(height: 8),
        Text(tr.welcomeSubtitle, style: const TextStyle(color: Palette.muted, fontSize: 14)),
        SizedBox(height: wide ? 32 : 22),
        _serviceChoice(),
        const SizedBox(height: 20),
        if (_custom) ...[
          Text(tr.serverUrl),
          const SizedBox(height: 8),
          TextField(
            controller: _server,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              hintText: 'https://',
              errorText: _serverError,
              errorMaxLines: 3,
            ),
            onChanged: (_) => _edited(),
          ),
          const SizedBox(height: 6),
          Text(tr.thirdPartyHint, style: const TextStyle(fontSize: 12, color: Palette.muted)),
          const SizedBox(height: 16),
        ],
        Row(
          children: [
            Expanded(child: Text(tr.apiKey)),
            if (!_custom)
              Expanded(
                flex: 2,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: Palette.accent,
                      padding: EdgeInsets.zero,
                    ),
                    onPressed: () => setState(() => _helpOpen = !_helpOpen),
                    child: Text(tr.getApiKey, style: const TextStyle(fontSize: 13)),
                  ),
                ),
              ),
          ],
        ),
        if (_custom) const SizedBox(height: 8),
        ApiKeyField(
          key: ValueKey(_custom),
          controller: _key,
          hint: _custom ? null : 'pst-…',
          error: _keyError,
          onChanged: _edited,
          onSubmitted: _connect,
        ),
        if (!_custom && _helpOpen) ...[
          const SizedBox(height: 8),
          Text(tr.getApiKeyHint, style: const TextStyle(fontSize: 13, color: Palette.muted)),
        ],
        const SizedBox(height: 12),
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _proxyOpen = !_proxyOpen),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                const Icon(Icons.tune, size: 17, color: Palette.muted),
                const SizedBox(width: 8),
                Expanded(child: Text(tr.proxySettings)),
                if (!_proxyOpen)
                  Expanded(
                    child: Text(
                      _mode.label,
                      textAlign: TextAlign.end,
                      style: const TextStyle(color: Palette.muted, fontSize: 13),
                    ),
                  ),
                const SizedBox(width: 4),
                Icon(
                  _proxyOpen ? Icons.expand_less : Icons.expand_more,
                  color: Palette.muted,
                  size: 20,
                ),
              ],
            ),
          ),
        ),
        if (_proxyOpen)
          ProxyFields(
            mode: _mode,
            address: _proxy,
            baseUrl: _url,
            showTitle: false,
            onChanged: (mode) {
              _mode = mode;
              _edited();
            },
          ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: const TextStyle(color: Palette.danger, fontSize: 13)),
        ],
        const SizedBox(height: 20),
        FilledButton(
          onPressed: busy ? null : _connect,
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 54),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(_checking == null ? tr.connectAndContinue : tr.testingConnection),
              ),
              const SizedBox(width: 10),
              if (busy)
                const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                const Icon(Icons.arrow_forward_rounded, size: 19),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (_allowOffline)
          OutlinedButton(onPressed: () => _connect(offline: true), child: Text(tr.saveAndContinue)),
        if (wide)
          TextButton(onPressed: _saving ? null : _finish, child: Text(tr.skipForNow))
        else
          const SizedBox(height: 6),
        Text(
          tr.setupLater,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 12, color: Palette.muted),
        ),
      ],
    );
  }

  Widget _serviceChoice() {
    Widget choice(bool custom, String label) {
      final selected = _custom == custom;
      return Expanded(
        child: Semantics(
          selected: selected,
          button: true,
          child: Material(
            color: selected ? Palette.hover : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () {
                if (selected) return;
                FocusScope.of(context).unfocus();
                _custom = custom;
                _edited();
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: selected ? Palette.accent : Palette.muted,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(color: Palette.inset, borderRadius: BorderRadius.circular(12)),
      child: Row(children: [choice(false, tr.officialService), choice(true, tr.thirdPartyService)]),
    );
  }
}

/// 星轨在画面上方，眼睛在纵向中点。手机横幅优先保住脸和笔。
class _BrandPanel extends StatelessWidget {
  const _BrandPanel({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset(
          'assets/welcome/starlight.webp',
          fit: BoxFit.cover,
          alignment: compact ? const Alignment(0, .04) : Alignment.center,
          excludeFromSemantics: true,
        ),
        if (compact)
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.transparent, Palette.background],
                stops: [.68, 1],
              ),
            ),
          )
        else ...[
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x80070A23), Colors.transparent],
                stops: [0, .27],
              ),
            ),
          ),
          const Positioned(
            top: 32,
            left: 36,
            child: Row(
              children: [
                EsoraLogo(size: 36, color: Palette.accent),
                SizedBox(width: 12),
                Text(
                  appName,
                  style: TextStyle(fontSize: 26, letterSpacing: 1, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../api/nai_client.dart';
import '../../api/proxy.dart';
import '../../app/app_menu.dart';
import '../../app/palette.dart';
import '../../app/phone_layout.dart';
import '../../app/version.dart';
import '../../core/android_bridge.dart';
import '../../core/error_log.dart';
import '../../core/filename_template.dart';
import '../../core/image_store.dart';
import '../../core/settings.dart';
import '../../core/touch.dart';
import '../../l10n/language.dart';
import '../generate/generate_controller.dart' show ClientFactory, defaultClientFactory;
import '../generate/layout/layout_editor.dart';
import '../generate/layout/page_layout.dart';
import '../generate/widgets.dart';
import 'service_selector.dart';
import 'shortcuts.dart';
import 'theme_settings.dart';

/// 设置页的分类。
enum SettingsSection {
  connection(Icons.link),
  generate(Icons.auto_awesome_outlined),
  prompt(Icons.edit_note),
  ui(Icons.dashboard_outlined),
  files(Icons.folder_outlined),
  shortcuts(Icons.keyboard_outlined),
  about(Icons.info_outline);

  const SettingsSection(this.icon);

  static Iterable<SettingsSection> get visible => values.where((s) => s != shortcuts || !touchOnly);

  String get label => switch (this) {
    SettingsSection.connection => tr.connection,
    SettingsSection.generate => tr.generate,
    SettingsSection.prompt => tr.prompt,
    SettingsSection.ui => tr.interface,
    SettingsSection.files => tr.imagesFiles,
    SettingsSection.shortcuts => tr.shortcuts,
    SettingsSection.about => tr.about,
  };
  final IconData icon;
}

/// 外壳的返回键先交给设置页：手机上在某一类里时回到分类列表，返回 true 表示处理了。
class SettingsBack {
  bool Function()? onBack;
  VoidCallback? openConnection;

  bool handle() => onBack?.call() ?? false;
}

/// 设置页：左边分类，右边这一类的设置。改了马上写进 [settings]，由 [onChanged] 负责保存和刷新界面。
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settings,
    required this.imageStore,
    required this.onChanged,
    this.clientFactory = defaultClientFactory,
    this.back,
    this.onCheckUpdates,
    this.onImageFolderChanged,
    this.onLanguageChanged,
    this.onThemeChanged,
  });

  final AppSettings settings;
  final ImageStore imageStore;
  final VoidCallback onChanged;
  final VoidCallback? onCheckUpdates;
  final Future<void> Function(Directory)? onImageFolderChanged;
  final VoidCallback? onLanguageChanged;
  final VoidCallback? onThemeChanged;

  /// 外壳把返回键先交给这一页（手机上从某一类回到分类列表）。
  final SettingsBack? back;

  /// 「测试连接」用它建客户端（带上代理设置）。
  final ClientFactory clientFactory;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final _draft = ConnectionDraft(widget.settings);
  late final _proxy = TextEditingController(text: widget.settings.proxyAddress);
  var _section = SettingsSection.connection;
  bool _testing = false;
  int _connectionRevision = 0;
  String? _testMessage;
  bool _testOk = false;

  AppSettings get _s => widget.settings;

  void _changeLanguage(AppLanguage value) {
    if (_s.language == value) return;
    _set(() {
      _s.language = value;
      _clearTest();
    });
    widget.onLanguageChanged?.call();
  }

  @override
  void initState() {
    super.initState();
    widget.back?.onBack = _onBack;
    widget.back?.openConnection = _openConnection;
  }

  void _openConnection() {
    setState(() {
      _section = SettingsSection.connection;
      _phoneDetail = _narrow;
    });
  }

  bool _onBack() {
    if (!_narrow || !_phoneDetail) return false;
    FocusScope.of(context).unfocus();
    setState(() => _phoneDetail = false);
    return true;
  }

  @override
  void dispose() {
    if (widget.back?.onBack == _onBack) widget.back?.onBack = null;
    if (widget.back?.openConnection == _openConnection) widget.back?.openConnection = null;
    _draft.dispose();
    _proxy.dispose();
    super.dispose();
  }

  /// 改一项设置：写进设置、刷新这一页、通知外面保存。
  void _set(VoidCallback change) {
    setState(change);
    widget.onChanged();
  }

  bool _changingFolder = false;

  Future<void> _changeFolder({bool reset = false}) async {
    if (_changingFolder) return;
    setState(() => _changingFolder = true);
    final store = widget.imageStore;
    try {
      final path = reset
          ? store.defaultRoot.path
          : Platform.isAndroid
          ? await AndroidBridge.chooseImageFolder()
          : await getDirectoryPath(initialDirectory: store.root.path);
      if (!mounted || path == null) return;
      await widget.onImageFolderChanged!(Directory(path));
    } on Exception catch (e) {
      if (mounted) {
        final message = e is PlatformException && e.code == 'invalid_folder'
            ? tr.androidFolders
            : tr.folderWriteFailed;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _changingFolder = false);
    }
  }

  void _clearTest() {
    _connectionRevision++;
    _testMessage = null;
  }

  void _applyConnection() {
    setState(_clearTest);
    final url = _draft.url;
    final key = _draft.key.text.trim();
    // 只是看看别的服务时不动现在的连接，填齐了才换过去。
    if (_draft.service != _draft.saved && !_draft.complete) return;
    _draft.saved = _draft.service;
    if (_s.baseUrl.trim() == url.trim() && _s.apiKey.trim() == key) return;
    _s
      ..baseUrl = url
      ..apiKey = key;
    if (key.isNotEmpty) _s.apiKeyUnreadable = false;
    widget.onChanged();
  }

  void _applyProxy(ProxyMode mode) {
    _set(() {
      _clearTest();
      _s
        ..proxyMode = mode
        ..proxyAddress = _proxy.text.trim();
    });
  }

  Future<void> _test() async {
    final error = _draft.serverError ?? (_draft.key.text.trim().isEmpty ? tr.missingKey : null);
    if (error != null) {
      setState(() {
        _testOk = false;
        _testMessage = error;
      });
      return;
    }
    final revision = _connectionRevision;
    setState(() {
      _testing = true;
      _testMessage = null;
    });
    NaiClient? client;
    String message;
    var ok = false;
    try {
      client = widget.clientFactory(_draft.connection(_s.proxyMode, _s.proxyAddress));
      final info = await client.account();
      final tier = info.active ? tr.subscriptionTier(info.tierName) : info.tierName;
      message = tr.connected(tier, info.anlas);
      ok = true;
    } on NaiException catch (e) {
      message = e.message;
    } finally {
      client?.close();
    }
    if (!mounted) return;
    setState(() {
      _testing = false;
      _testOk = ok;
      _testMessage = revision == _connectionRevision ? message : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Palette.background,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = usePhoneWorkspace(MediaQuery.sizeOf(context), constraints.maxWidth);
          _narrow = narrow;
          final content = SingleChildScrollView(
            key: PageStorageKey(_section),
            padding: EdgeInsets.fromLTRB(narrow ? 16 : 40, narrow ? 16 : 28, narrow ? 16 : 40, 40),
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 手机上标题在顶栏里。
                    if (!narrow) ...[
                      Text(
                        _section.label,
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 16),
                    ],
                    ..._sectionBody(),
                  ],
                ),
              ),
            ),
          );
          if (narrow) return _phone(content);
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SectionList(selected: _section, onSelected: (s) => setState(() => _section = s)),
              Expanded(child: content),
            ],
          );
        },
      ),
    );
  }

  /// 手机上点进了某一类（否则是分类列表）。
  bool _narrow = false;
  bool _phoneDetail = false;

  /// 手机：先是一列分类，点进去是这一类的设置，左上角和返回键回到列表。
  Widget _phone(Widget content) {
    // 返回键由外壳先交给 [_onBack]（见 [SettingsBack]）。
    return _phoneDetail
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _PhoneHeader(
                leading: IconButton(
                  tooltip: tr.back,
                  icon: const Icon(Icons.arrow_back, size: 22),
                  onPressed: _onBack,
                ),
                title: _section.label,
              ),
              Expanded(child: content),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _PhoneHeader(leading: AppMenuButton.maybe(context, size: 44), title: tr.appSettings),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  children: [
                    for (final section in SettingsSection.visible)
                      _PhoneSectionTile(
                        section: section,
                        hint: _sectionHint(section),
                        onTap: () => setState(() {
                          _section = section;
                          _phoneDetail = true;
                        }),
                      ),
                  ],
                ),
              ),
            ],
          );
  }

  /// 分类列表里写在名字下面的一句（现在的状态）。
  String? _sectionHint(SettingsSection section) => switch (section) {
    SettingsSection.connection =>
      _s.isConnectionSet ? ImageService.connectionLabel(_s.baseUrl) : tr.disconnected,
    SettingsSection.about => tr.version(appVersion),
    _ => null,
  };

  List<Widget> _sectionBody() => switch (_section) {
    SettingsSection.connection => _connection(),
    SettingsSection.generate => [
      _SwitchRow(
        title: tr.streamPreview,
        subtitle: tr.streamFallback,
        value: _s.streamPreview,
        onChanged: (v) => _set(() => _s.streamPreview = v),
      ),
      _SwitchRow(
        title: tr.unprocessedPreview,
        subtitle: _s.streamUnprocessed ? tr.previewEveryStep : tr.previewBlurred,
        value: _s.streamUnprocessed,
        onChanged: _s.streamPreview ? (v) => _set(() => _s.streamUnprocessed = v) : null,
      ),
    ],
    SettingsSection.prompt => [
      _SwitchRow(
        title: tr.tagSuggestions,
        subtitle: tr.suggestionsHint,
        value: _s.tagSuggestions,
        onChanged: (v) => _set(() => _s.tagSuggestions = v),
      ),
      _SwitchRow(
        title: tr.weightHighlighting,
        subtitle: tr.weightsHint,
        value: _s.highlightEmphasis,
        onChanged: (v) => _set(() => _s.highlightEmphasis = v),
      ),
    ],
    SettingsSection.ui => [
      ThemeSettings(
        settings: _s,
        onChanged: () {
          widget.onThemeChanged?.call();
          _set(() {});
        },
      ),
      _SettingRow(
        title: context.l10n.appLanguage,
        trailing: NaiDropdown<AppLanguage>(
          key: const ValueKey('app-language'),
          value: _s.language,
          items: AppLanguage.values,
          itemLabel: (value) => value.nativeName ?? context.l10n.systemLanguage,
          icon: Icons.language,
          height: 36,
          onSelected: _changeLanguage,
        ),
      ),
      _LayoutSetting(settings: _s, onChanged: () => _set(() {})),
      _SwitchRow(
        title: tr.simpleOutput,
        subtitle: _s.simpleOutputViewer ? tr.currentImageOnly : tr.wideOutput,
        value: _s.simpleOutputViewer,
        onChanged: (v) => _set(() => _s.simpleOutputViewer = v),
      ),
      _SwitchRow(
        title: tr.lockCamera,
        subtitle: _s.lockViewerCamera ? tr.cameraLocked : tr.cameraUnlocked,
        value: _s.lockViewerCamera,
        onChanged: (v) => _set(() => _s.lockViewerCamera = v),
      ),
      _SwitchRow(
        title: tr.reducedMotion,
        subtitle: _s.reducedMotion ? tr.jumpToSelected : tr.animateViewer,
        value: _s.reducedMotion,
        onChanged: (v) => _set(() => _s.reducedMotion = v),
      ),
      _SwitchRow(
        title: tr.alwaysShowOpusUsageBar,
        subtitle: tr.opusUsageBarHint,
        value: _s.alwaysShowOpusUsageBar,
        onChanged: (v) => _set(() => _s.alwaysShowOpusUsageBar = v),
      ),
    ],
    SettingsSection.files => [
      _SettingRow(
        title: tr.saveFolder,
        subtitle: widget.imageStore.root.path,
        trailing: Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            if (canOpenFolders)
              OutlinedButton(
                onPressed: () => openFolder(widget.imageStore.root),
                child: Text(tr.open),
              ),
            if (widget.onImageFolderChanged != null) ...[
              OutlinedButton(
                onPressed: _changingFolder ? null : () => _changeFolder(),
                child: Text(tr.changeFolder),
              ),
              if (_s.imageFolder != null)
                TextButton(
                  onPressed: _changingFolder ? null : () => _changeFolder(reset: true),
                  child: Text(tr.defaultFolder),
                ),
            ],
          ],
        ),
      ),
      if (widget.onImageFolderChanged != null) ...[
        HintText(tr.folderChangeHint),
        if (Platform.isAndroid) HintText(tr.androidFolders),
      ],
      _SwitchRow(
        title: tr.privateCopy,
        subtitle: tr.privateCopyHint,
        value: _s.privateCopy,
        onChanged: (v) => _set(() => _s.privateCopy = v),
      ),
      _SwitchRow(
        title: tr.privateExport,
        subtitle: tr.privateExportHint,
        value: _s.privateExport,
        onChanged: (v) => _set(() => _s.privateExport = v),
      ),
      _FilenameTemplateSetting(settings: _s, onChanged: () => _set(() {})),
      _SettingRow(
        title: tr.alphaMode,
        trailing: NaiDropdown<bool>(
          value: _s.straightAlpha,
          items: const [true, false],
          itemLabel: (v) => v ? tr.straight : tr.premultiplied,
          height: 32,
          onSelected: (v) => _set(() => _s.straightAlpha = v),
        ),
      ),
    ],
    SettingsSection.shortcuts => [const ShortcutList()],
    SettingsSection.about => [
      _About(
        autoCheck: _s.autoCheckUpdates,
        onAutoCheck: (value) => _set(() => _s.autoCheckUpdates = value),
        onCheck: widget.onCheckUpdates,
      ),
    ],
  };

  // 用当前语言最长的文案定宽，切换代理模式或测试状态时两行都不跳动。
  Size _connectionControlSize() {
    final labels = [
      for (final mode in ProxyMode.values) mode.label,
      tr.testConnection,
      tr.testingConnection,
    ];
    final width = TextPainter.computeWidth(
      text: TextSpan(
        text: labels.join('\n'),
        style: Theme.of(context).textTheme.bodyMedium!
            .copyWith(fontSize: 14, fontWeight: FontWeight.w600),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    // 为下拉箭头和两侧内边距留出空间。
    return Size(width.ceilToDouble() + 40, 38);
  }

  List<Widget> _connection() {
    final controlSize = supportsProxySettings ? _connectionControlSize() : null;
    return [
      ServiceSelector(draft: _draft, onChanged: _applyConnection),
      const SizedBox(height: 18),
      if (_draft.custom) ...[
        _FieldTitle(tr.serverUrl),
        TextField(
          controller: _draft.server,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(hintText: tr.serverUrlHint),
          onChanged: (_) => _applyConnection(),
        ),
        const SizedBox(height: 4),
        HintText(tr.thirdPartyHint, color: Palette.faint),
        const SizedBox(height: 18),
      ],
      _FieldTitle(tr.apiKey),
      ApiKeyField(
        key: ValueKey(_draft.service),
        controller: _draft.key,
        hint: _draft.service.keyHint,
        onChanged: _applyConnection,
      ),
      if (_s.apiKeyUnreadable && _draft.service == _draft.saved) ...[
        const SizedBox(height: 4),
        HintText(tr.keyUnreadable, color: Palette.dangerText),
      ],
      if (controlSize != null) ...[
        const SizedBox(height: 18),
        ProxyFields(
          mode: _s.proxyMode,
          baseUrl: _draft.url,
          address: _proxy,
          onChanged: _applyProxy,
          dropdownSize: controlSize,
        ),
      ],
      const SizedBox(height: 20),
      Row(
        children: [
          SizedBox.fromSize(
            size: controlSize,
            child: OutlinedButton(
              onPressed: _testing ? null : _test,
              child: Text(_testing ? tr.testingConnection : tr.testConnection),
            ),
          ),
          const SizedBox(width: 14),
          if (_testMessage != null)
            Expanded(
              child: SelectableText(
                _testMessage!,
                style: TextStyle(
                  fontSize: 13,
                  color: _testOk ? Palette.accent : Palette.dangerText,
                ),
              ),
            ),
        ],
      ),
    ];
  }
}

/// 欢迎页与设置页使用同一套代理选项，地址的草稿由调用方管理。
class ProxyFields extends StatelessWidget {
  const ProxyFields({
    super.key,
    required this.mode,
    required this.baseUrl,
    required this.address,
    required this.onChanged,
    this.showTitle = true,
    this.dropdownSize,
  });

  final ProxyMode mode;
  final String baseUrl;
  final TextEditingController address;
  final ValueChanged<ProxyMode> onChanged;
  final bool showTitle;
  final Size? dropdownSize;

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _proxySetting());

  Widget _proxyAddressField() {
    String? problem;
    if (address.text.trim().isNotEmpty) {
      try {
        ProxyServer.parse(address.text.trim());
      } on FormatException catch (e) {
        problem = e.message;
      }
    }
    return TextField(
      controller: address,
      keyboardType: TextInputType.url,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(hintText: '127.0.0.1:7890', errorText: problem, errorMaxLines: 3),
      onChanged: (_) => onChanged(mode),
    );
  }

  List<Widget> _proxySetting() {
    return [
      if (showTitle) _FieldTitle(tr.proxy),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: dropdownSize?.width,
            child: NaiDropdown<ProxyMode>(
              value: mode,
              items: ProxyMode.values,
              itemLabel: (m) => m.label,
              height: dropdownSize?.height ?? 38,
              expand: dropdownSize != null,
              onSelected: onChanged,
            ),
          ),
          if (mode == ProxyMode.manual) ...[
            const SizedBox(width: 10),
            Expanded(child: _proxyAddressField()),
          ],
        ],
      ),
      const SizedBox(height: 4),
      HintText(_proxyHint(), color: Palette.faint),
    ];
  }

  String _proxyHint() {
    switch (mode) {
      case ProxyMode.none:
        return tr.directConnection;
      case ProxyMode.manual:
        return tr.desktopProxyHint;
      case ProxyMode.system:
        Uri target;
        try {
          target = NaiClient.parseBaseUrl(baseUrl.isEmpty ? NaiClient.officialUrl : baseUrl);
        } on NaiException {
          target = Uri.parse(NaiClient.officialUrl);
        }
        if (isLoopbackHost(target.host)) return tr.localDirect;
        final system = SystemProxy.read();
        final server = proxyFor(target, ProxyMode.system, '', system: () => system);
        if (server != null) return tr.systemProxyFor(target.host, server.label);
        if (!system.isEmpty) return tr.proxyBypass(target.host);
        if (system.autoConfig) {
          return tr.pacUnsupported;
        }
        return tr.noSystemProxy;
    }
  }
}

class ApiKeyField extends StatefulWidget {
  const ApiKeyField({
    super.key,
    required this.controller,
    required this.onChanged,
    this.onSubmitted,
    this.hint,
    this.error,
  });

  final TextEditingController controller;
  final VoidCallback onChanged;
  final VoidCallback? onSubmitted;
  final String? hint;
  final String? error;

  @override
  State<ApiKeyField> createState() => _ApiKeyFieldState();
}

class _ApiKeyFieldState extends State<ApiKeyField> {
  bool _showKey = false;

  @override
  Widget build(BuildContext context) => TextField(
    controller: widget.controller,
    obscureText: !_showKey,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    decoration: InputDecoration(
      hintText: widget.hint,
      errorText: widget.error,
      errorMaxLines: 3,
      suffixIcon: IconButton(
        tooltip: _showKey ? tr.hide : tr.show,
        icon: Icon(_showKey ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18),
        onPressed: () => setState(() => _showKey = !_showKey),
      ),
    ),
    onChanged: (_) => widget.onChanged(),
    onSubmitted: (_) => widget.onSubmitted?.call(),
  );
}

/// 宽窗口：左边一列分类。
class _SectionList extends StatelessWidget {
  const _SectionList({required this.selected, required this.onSelected});

  final SettingsSection selected;
  final ValueChanged<SettingsSection> onSelected;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 200,
      padding: const EdgeInsets.fromLTRB(10, 20, 10, 10),
      decoration: BoxDecoration(
        color: Palette.panel,
        border: Border(right: BorderSide(color: Palette.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final s in SettingsSection.visible)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Material(
                color: s == selected ? Palette.raised : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => onSelected(s),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    child: Row(
                      children: [
                        Icon(
                          s.icon,
                          size: 18,
                          color: s == selected ? Palette.accent : Palette.muted,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            s.label,
                            style: TextStyle(
                              fontSize: 14,
                              color: s == selected ? Palette.text : Palette.muted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 窄窗口：分类排成一行标签。
/// 手机设置页的顶栏：左边菜单或返回，右边标题。
class _PhoneHeader extends StatelessWidget {
  const _PhoneHeader({required this.leading, required this.title});

  final Widget? leading;
  final String title;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: Palette.panel,
        border: Border(bottom: BorderSide(color: Palette.border)),
      ),
      child: Row(
        children: [
          if (leading != null) leading! else const SizedBox(width: 10),
          const SizedBox(width: 6),
          Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

/// 手机设置页分类列表里的一行：图标、名字（下面一句状态）、右箭头。
class _PhoneSectionTile extends StatelessWidget {
  const _PhoneSectionTile({required this.section, required this.hint, required this.onTap});

  final SettingsSection section;
  final String? hint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        child: Row(
          children: [
            Icon(section.icon, size: 22, color: Palette.muted),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(section.label, style: const TextStyle(fontSize: 16)),
                  if (hint case final hint?) ...[
                    const SizedBox(height: 2),
                    Text(
                      hint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: Palette.faint),
                    ),
                  ],
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 22, color: Palette.faint),
          ],
        ),
      ),
    );
  }
}

class _FieldTitle extends StatelessWidget {
  const _FieldTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(text, style: TextStyle(fontSize: 13, color: Palette.muted)),
  );
}

/// 一行设置：左边标题（下面可以有一行淡色小字），右边控件，底下一条分隔线。
class _SettingRow extends StatelessWidget {
  const _SettingRow({required this.title, this.subtitle, required this.trailing});

  final String title;
  final String? subtitle;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Palette.border)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stack =
              trailing is! Switch &&
              (constraints.maxWidth < (trailing is Wrap ? 560 : 450) ||
                  MediaQuery.textScalerOf(context).scale(14) > 17);
          final labels = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 14)),
              if (subtitle != null) ...[
                const SizedBox(height: 3),
                Text(subtitle!, style: TextStyle(fontSize: 12, color: Palette.faint)),
              ],
            ],
          );
          if (stack) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [labels, const SizedBox(height: 8), trailing],
            );
          }
          return Row(
            children: [
              Expanded(child: labels),
              const SizedBox(width: 16),
              trailing,
            ],
          );
        },
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onChanged == null ? 0.5 : 1,
      child: InkWell(
        onTap: onChanged == null ? null : () => onChanged!(!value),
        child: _SettingRow(
          title: title,
          subtitle: subtitle,
          trailing: Switch(value: value, onChanged: onChanged),
        ),
      ),
    );
  }
}

/// 官网设置里的「页面布局」：生图页怎么排各个面板。可以选内置的布局 A–E，或者自己编辑。
class _LayoutSetting extends StatelessWidget {
  const _LayoutSetting({required this.settings, required this.onChanged});

  final AppSettings settings;
  final VoidCallback onChanged;

  PageLayout _current() {
    if (settings.imageLayoutPresetId == 'custom' && settings.imageCustomLayout != null) {
      return PageLayout.fromJson(settings.imageCustomLayout!);
    }
    return builtInLayout(settings.imageLayoutPresetId);
  }

  Future<void> _edit(BuildContext context) async {
    final layout = await openLayoutEditor(context, _current());
    if (layout == null) return;
    settings
      ..imageCustomLayout = layout.toJson()
      ..imageLayoutPresetId = 'custom';
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final options = <String, String>{
      for (final l in builtInLayouts) l.id: layoutName(l),
      if (settings.imageCustomLayout != null) 'custom': context.l10n.custom,
    };
    final value = options.containsKey(settings.imageLayoutPresetId)
        ? settings.imageLayoutPresetId
        : defaultLayoutId;
    return _SettingRow(
      title: context.l10n.pageLayout,
      subtitle: context.l10n.pageLayoutHint,
      trailing: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          NaiDropdown<String>(
            value: value,
            items: options.keys.toList(),
            itemLabel: (id) => options[id]!,
            height: 32,
            onSelected: (v) {
              settings.imageLayoutPresetId = v;
              onChanged();
            },
          ),
          OutlinedButton(onPressed: () => _edit(context), child: Text(context.l10n.editLayout)),
        ],
      ),
    );
  }
}

/// 官网的「自定义文件名模板」：开着时存图、另存为、打包下载都按模板起名。
class _FilenameTemplateSetting extends StatefulWidget {
  const _FilenameTemplateSetting({required this.settings, required this.onChanged});

  final AppSettings settings;
  final VoidCallback onChanged;

  @override
  State<_FilenameTemplateSetting> createState() => _FilenameTemplateSettingState();
}

class _FilenameTemplateSettingState extends State<_FilenameTemplateSetting> {
  late final _text = TextEditingController(text: widget.settings.filenameTemplate);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  static final _sample = FilenameMeta(
    prompt: '1girl, solo, long hair, looking at viewer, smile, outdoors',
    seed: 1234567890,
    date: DateTime(2026, 8, 21, 9, 30, 5),
    model: 'nai-diffusion-5-full',
    modelName: 'V5 Full',
    width: 832,
    height: 1216,
    index: 0,
    id: '093005_1234567890',
    characters: const [
      (name: null, prompt: 'girl, red hair'),
      (name: null, prompt: 'boy, glasses'),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    String? preview;
    String? problem;
    try {
      preview = renderFilename(
        s.filenameTemplate.isEmpty ? defaultFilenameTemplate : s.filenameTemplate,
        _sample,
      );
    } on FilenameTemplateError catch (e) {
      problem = e.message;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SwitchRow(
          title: context.l10n.filenameTemplate,
          subtitle: s.filenameTemplateEnabled
              ? context.l10n.templateEnabledHint
              : context.l10n.templateDisabledHint,
          value: s.filenameTemplateEnabled,
          onChanged: (v) {
            s.filenameTemplateEnabled = v;
            widget.onChanged();
          },
        ),
        if (s.filenameTemplateEnabled) ...[
          const SizedBox(height: 10),
          TextField(
            controller: _text,
            decoration: InputDecoration(
              hintText: defaultFilenameTemplate,
              errorText: problem == null ? null : context.l10n.templateError(problem),
              suffixIcon: IconButton(
                tooltip: context.l10n.syntaxHelp,
                icon: const Icon(Icons.help_outline, size: 18),
                onPressed: () => _showHelp(context),
              ),
            ),
            onChanged: (v) {
              s.filenameTemplate = v;
              widget.onChanged();
            },
          ),
          if (preview != null) ...[
            const SizedBox(height: 6),
            HintText(context.l10n.filenamePreview(preview), color: Palette.faint),
          ],
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  void _showHelp(BuildContext context) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.templateHelpTitle),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(child: SelectableText(context.l10n.templateHelp)),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(context.l10n.gotIt)),
      ],
    ),
  );
}

/// 「关于」：名字、版本、设置和数据放在哪、错误日志。
class _About extends StatelessWidget {
  const _About({required this.autoCheck, required this.onAutoCheck, required this.onCheck});

  final bool autoCheck;
  final ValueChanged<bool> onAutoCheck;
  final VoidCallback? onCheck;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingRow(
          title: '$appName $appVersion',
          subtitle: context.l10n.clientDescription,
          trailing: OutlinedButton(onPressed: onCheck, child: Text(context.l10n.checkUpdates)),
        ),
        _SwitchRow(
          title: context.l10n.checkOnLaunch,
          subtitle: context.l10n.checkOnLaunchHint,
          value: autoCheck,
          onChanged: onAutoCheck,
        ),
        FutureBuilder(
          future: getApplicationSupportDirectory(),
          builder: (context, snapshot) {
            final dir = snapshot.data;
            final log = dir == null ? null : ErrorLog.fileIn(dir);
            final hasLog = log != null && log.existsSync();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _SettingRow(
                  title: context.l10n.dataFolder,
                  subtitle: dir?.path ?? '',
                  trailing: canOpenFolders
                      ? OutlinedButton(
                          onPressed: dir == null ? null : () => openFolder(dir),
                          child: Text(context.l10n.open),
                        )
                      : const SizedBox.shrink(),
                ),
                _SettingRow(
                  title: context.l10n.errorLog,
                  subtitle: hasLog ? context.l10n.attachLog : context.l10n.noErrors,
                  trailing: canShareFiles
                      ? OutlinedButton(
                          onPressed: hasLog ? () => shareFile(log.path) : null,
                          child: Text(context.l10n.share),
                        )
                      : OutlinedButton(
                          onPressed: hasLog ? () => revealInExplorer(log.path) : null,
                          child: Text(context.l10n.revealInFolder),
                        ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

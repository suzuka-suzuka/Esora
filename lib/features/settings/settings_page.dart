import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../api/nai_client.dart';
import '../../api/proxy.dart';
import '../../app/app_menu.dart';
import '../../app/palette.dart';
import '../../app/phone_layout.dart';
import '../../app/version.dart';
import '../../core/error_log.dart';
import '../../core/filename_template.dart';
import '../../core/image_store.dart';
import '../../core/settings.dart';
import '../generate/generate_controller.dart' show ClientFactory, defaultClientFactory;
import '../generate/layout/layout_editor.dart';
import '../generate/layout/page_layout.dart';
import '../generate/widgets.dart';

/// 设置页的分类。
enum SettingsSection {
  connection('连接', Icons.link),
  generate('生成', Icons.auto_awesome_outlined),
  prompt('提示词', Icons.edit_note),
  ui('界面', Icons.dashboard_outlined),
  files('图片和文件', Icons.folder_outlined),
  about('关于', Icons.info_outline);

  const SettingsSection(this.label, this.icon);

  final String label;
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
  });

  final AppSettings settings;
  final ImageStore imageStore;
  final VoidCallback onChanged;
  final VoidCallback? onCheckUpdates;

  /// 外壳把返回键先交给这一页（手机上从某一类回到分类列表）。
  final SettingsBack? back;

  /// 「测试连接」用它建客户端（带上代理设置）。
  final ClientFactory clientFactory;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final _baseUrl = TextEditingController(text: widget.settings.baseUrl);
  late final _apiKey = TextEditingController(text: widget.settings.apiKey);
  late final _proxy = TextEditingController(text: widget.settings.proxyAddress);
  var _section = SettingsSection.connection;
  bool _showKey = false;
  bool _testing = false;
  int _connectionRevision = 0;
  String? _testMessage;
  bool _testOk = false;

  AppSettings get _s => widget.settings;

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
    _baseUrl.dispose();
    _apiKey.dispose();
    _proxy.dispose();
    super.dispose();
  }

  /// 改一项设置：写进设置、刷新这一页、通知外面保存。
  void _set(VoidCallback change) {
    setState(change);
    widget.onChanged();
  }

  void _applyConnection([ProxyMode? mode]) {
    _set(() {
      _s
        ..baseUrl = _baseUrl.text.trim()
        ..apiKey = _apiKey.text.trim()
        ..proxyAddress = _proxy.text.trim();
      if (mode != null) _s.proxyMode = mode;
      if (_s.apiKey.isNotEmpty) _s.apiKeyUnreadable = false;
      // 改过连接设置后，之前的测试结果（包括还没返回的）就不再适用。
      _connectionRevision++;
      _testMessage = null;
    });
  }

  Future<void> _test() async {
    _applyConnection();
    final revision = _connectionRevision;
    setState(() => _testing = true);
    NaiClient? client;
    String message;
    var ok = false;
    try {
      client = widget.clientFactory(_s);
      final info = await client.account();
      final tier = info.active ? '订阅等级 ${info.tierName}' : info.tierName;
      message = '连接成功，$tier，剩余点数 ${info.anlas}';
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
                  tooltip: '返回',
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
              _PhoneHeader(leading: AppMenuButton.maybe(context, size: 44), title: '应用设置'),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  children: [
                    for (final section in SettingsSection.values)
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
      _s.isConnectionSet
          ? (Uri.tryParse(_s.baseUrl.trim())?.host ?? _s.baseUrl.trim())
          : '还没填服务地址和密钥',
    SettingsSection.about => '版本 $appVersion',
    _ => null,
  };

  List<Widget> _sectionBody() => switch (_section) {
    SettingsSection.connection => _connection(),
    SettingsSection.generate => [
      _SwitchRow(
        title: '生成时实时预览',
        subtitle: '服务器不支持时自动改回普通生成',
        value: _s.streamPreview,
        onChanged: (v) => _set(() => _s.streamPreview = v),
      ),
      _SwitchRow(
        title: '预览不做处理',
        subtitle: _s.streamUnprocessed ? '每一步都原样显示' : '预览模糊处理，头几步不显示',
        value: _s.streamUnprocessed,
        onChanged: _s.streamPreview ? (v) => _set(() => _s.streamUnprocessed = v) : null,
      ),
    ],
    SettingsSection.prompt => [
      _SwitchRow(
        title: '标签补全',
        subtitle: '输入时联网查标签，Tab 或回车选中',
        value: _s.tagSuggestions,
        onChanged: (v) => _set(() => _s.tagSuggestions = v),
      ),
      _SwitchRow(
        title: '权重高亮',
        subtitle: '{} [] 和 1.5:: 这样的权重用颜色标出来',
        value: _s.highlightEmphasis,
        onChanged: (v) => _set(() => _s.highlightEmphasis = v),
      ),
    ],
    SettingsSection.ui => [
      _LayoutSetting(settings: _s, onChanged: () => _set(() {})),
      _SwitchRow(
        title: '简洁输出视图',
        subtitle: _s.simpleOutputViewer ? '只显示当前这张图' : '左边钉图板，右边最近几批图（窗口宽 1200 以上时）',
        value: _s.simpleOutputViewer,
        onChanged: (v) => _set(() => _s.simpleOutputViewer = v),
      ),
      _SwitchRow(
        title: '锁定输出区镜头',
        subtitle: _s.lockViewerCamera ? '输出区不能拖动和缩放' : '输出区可以拖动和缩放',
        value: _s.lockViewerCamera,
        onChanged: (v) => _set(() => _s.lockViewerCamera = v),
      ),
      _SwitchRow(
        title: '减少动画',
        subtitle: _s.reducedMotion ? '输出区直接跳到选中的图' : '输出区移动时有动画',
        value: _s.reducedMotion,
        onChanged: (v) => _set(() => _s.reducedMotion = v),
      ),
      _SwitchRow(
        title: '显示 Opus 免费生成剩余',
        subtitle: '生成按钮上面那条额度，只有 Opus 订阅有效时才会出现',
        value: _s.showFreeUsage,
        onChanged: (v) => _set(() => _s.showFreeUsage = v),
      ),
    ],
    SettingsSection.files => [
      _SettingRow(
        title: '存图文件夹',
        subtitle: widget.imageStore.root.path,
        trailing: canOpenFolders
            ? OutlinedButton(
                onPressed: () => openFolder(widget.imageStore.root),
                child: const Text('打开'),
              )
            : const SizedBox.shrink(),
      ),
      _FilenameTemplateSetting(settings: _s, onChanged: () => _set(() {})),
      _SettingRow(
        title: '透明图片的 Alpha 模式（V5）',
        trailing: NaiDropdown<bool>(
          value: _s.straightAlpha,
          items: const [true, false],
          itemLabel: (v) => v ? '直通（Straight）' : '预乘（Premultiplied）',
          height: 32,
          onSelected: (v) => _set(() => _s.straightAlpha = v),
        ),
      ),
    ],
    SettingsSection.about => [
      _About(
        autoCheck: _s.autoCheckUpdates,
        onAutoCheck: (value) => _set(() => _s.autoCheckUpdates = value),
        onCheck: widget.onCheckUpdates,
      ),
    ],
  };

  Widget _proxyAddressField() {
    String? problem;
    if (_s.proxyAddress.isNotEmpty) {
      try {
        ProxyServer.parse(_s.proxyAddress);
      } on FormatException catch (e) {
        problem = e.message;
      }
    }
    return TextField(
      controller: _proxy,
      keyboardType: TextInputType.url,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(hintText: '127.0.0.1:7890', errorText: problem, errorMaxLines: 3),
      onChanged: (_) => _applyConnection(),
    );
  }

  List<Widget> _proxySetting() {
    final mode = _s.proxyMode;
    if (!supportsSystemProxy) {
      final manual = mode == ProxyMode.manual;
      return [
        _SwitchRow(
          title: '手动设置代理',
          subtitle: manual ? '填写 HTTP 代理地址和端口，也可以用混合端口' : '使用手机当前网络，不会自动读取 Wi-Fi 代理',
          value: manual,
          onChanged: (v) => _applyConnection(v ? ProxyMode.manual : ProxyMode.none),
        ),
        if (manual) ...[
          const SizedBox(height: 10),
          _proxyAddressField(),
          const SizedBox(height: 4),
          const HintText('需要认证时，填写 http://用户名:密码@主机:端口', color: Palette.faint),
        ],
      ];
    }
    return [
      const _FieldTitle('代理'),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          NaiDropdown<ProxyMode>(
            value: mode,
            items: ProxyMode.values,
            itemLabel: (m) => m.label,
            height: 38,
            onSelected: _applyConnection,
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
    switch (_s.proxyMode) {
      case ProxyMode.none:
        return '所有请求直接连接，不走代理';
      case ProxyMode.manual:
        return '填代理软件的 HTTP 端口或混合端口（不支持 SOCKS）；要密码时写 http://用户名:密码@主机:端口';
      case ProxyMode.system:
        Uri target;
        try {
          target = NaiClient.parseBaseUrl(_s.baseUrl.isEmpty ? 'image.novelai.net' : _s.baseUrl);
        } on NaiException {
          target = Uri.parse('https://image.novelai.net');
        }
        if (isLoopbackHost(target.host)) return '服务地址是本机，直接连接';
        final system = SystemProxy.read();
        final server = proxyFor(target, ProxyMode.system, '', system: () => system);
        if (server != null) return '连 ${target.host} 时走系统代理 ${server.label}';
        if (!system.isEmpty) return '系统代理设了不代理 ${target.host}，直接连接';
        if (system.autoConfig) {
          return '系统用的是自动配置脚本（PAC），Esora 读不了，现在直接连接；要走代理请改成手动设置';
        }
        return '系统没开代理，直接连接（Clash、v2rayN 等打开「系统代理」后这里会跟着走）';
    }
  }

  List<Widget> _connection() {
    InputDecoration field({String? hint, Widget? suffix}) =>
        InputDecoration(hintText: hint, suffixIcon: suffix);
    return [
      const _FieldTitle('服务地址'),
      TextField(
        controller: _baseUrl,
        decoration: field(hint: 'https://image.novelai.net'),
        onChanged: (_) => _applyConnection(),
      ),
      const SizedBox(height: 4),
      const HintText('官方填 https://image.novelai.net；用第三方服务就填它给的根地址', color: Palette.faint),
      const SizedBox(height: 18),
      const _FieldTitle('密钥'),
      TextField(
        controller: _apiKey,
        obscureText: !_showKey,
        decoration: field(
          suffix: IconButton(
            tooltip: _showKey ? '隐藏' : '显示',
            icon: Icon(
              _showKey ? Icons.visibility_off_outlined : Icons.visibility_outlined,
              size: 18,
            ),
            onPressed: () => setState(() => _showKey = !_showKey),
          ),
        ),
        onChanged: (_) => _applyConnection(),
      ),
      const SizedBox(height: 4),
      if (_s.apiKeyUnreadable)
        const HintText('保存的密钥是在别的电脑或 Windows 账户上加密的，这里解不开，请重新填写', color: Palette.danger)
      else
        const HintText('官方的持久令牌（pst- 开头），或第三方服务给的密钥', color: Palette.faint),
      const SizedBox(height: 18),
      ..._proxySetting(),
      const SizedBox(height: 20),
      Row(
        children: [
          OutlinedButton(
            onPressed: _testing ? null : _test,
            child: Text(_testing ? '测试中…' : '测试连接'),
          ),
          const SizedBox(width: 14),
          if (_testMessage != null)
            Expanded(
              child: SelectableText(
                _testMessage!,
                style: TextStyle(fontSize: 13, color: _testOk ? Palette.accent : Palette.danger),
              ),
            ),
        ],
      ),
    ];
  }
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
      decoration: const BoxDecoration(
        color: Palette.panel,
        border: Border(right: BorderSide(color: Palette.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final s in SettingsSection.values)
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
                        Text(
                          s.label,
                          style: TextStyle(
                            fontSize: 14,
                            color: s == selected ? Palette.text : Palette.muted,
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
      decoration: const BoxDecoration(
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
                      style: const TextStyle(fontSize: 13, color: Palette.faint),
                    ),
                  ],
                ],
              ),
            ),
            const Icon(Icons.chevron_right, size: 22, color: Palette.faint),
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
    child: Text(text, style: const TextStyle(fontSize: 13, color: Palette.muted)),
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
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Palette.border)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stack =
              trailing is! Switch &&
              (constraints.maxWidth < 450 || MediaQuery.textScalerOf(context).scale(14) > 17);
          final labels = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 14)),
              if (subtitle != null) ...[
                const SizedBox(height: 3),
                Text(subtitle!, style: const TextStyle(fontSize: 12, color: Palette.faint)),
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
      if (settings.imageCustomLayout != null) 'custom': '自定义',
    };
    final value = options.containsKey(settings.imageLayoutPresetId)
        ? settings.imageLayoutPresetId
        : defaultLayoutId;
    return _SettingRow(
      title: '页面布局',
      subtitle: '调整宽屏生成页的面板排列。手机窄屏使用固定布局',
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
          OutlinedButton(onPressed: () => _edit(context), child: const Text('编辑布局')),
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
          title: '自定义文件名模板',
          subtitle: s.filenameTemplateEnabled
              ? '存图、另存为、打包下载都按模板起名'
              : '自动存的图按「时分秒_种子」起名，另存为默认是「提示词 s-种子」',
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
              errorText: problem == null ? null : '模板无效：$problem',
              suffixIcon: IconButton(
                tooltip: '写法说明',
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
            HintText('预览：$preview.png', color: Palette.faint),
          ],
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  void _showHelp(BuildContext context) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('文件名模板的写法'),
      content: const SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: SelectableText(
            '标记写成 {标记}，可以用 | 接过滤器，例如 {prompt|first:40|pre:-}。'
            '没有值的标记什么都不输出，它的 pre / suf 也跳过。过滤器从左到右依次生效，'
            '所以 {prompt|tags:4|tags:-2} 是跳过前两个标签、取接下来两个\n\n'
            '标记\n'
            '{prompt} 提示词（没用截取类过滤器时最多 80 个字）\n'
            '{seed} 种子\n'
            '{date} 日期，例如 2026-08-21\n'
            '{time} 时间，例如 09-30-05\n'
            '{model} 模型名，例如 nai-diffusion-5-full\n'
            '{modelname} 模型简称，例如 V5 Full\n'
            '{resolution} 尺寸，例如 832x1216\n'
            '{width} {height} 宽、高\n'
            '{index} 一批里的第几张，从 1 开始\n'
            '{id} 图片编号\n'
            '{type} 生成方式（inpaint、upscale 等），普通生成为空\n'
            '{characters} 角色：取每个角色提示词的第一个标签（开头是 girl / boy 时取第二个）\n\n'
            '过滤器\n'
            'first:N、last:N 取前 / 后 N 个字\n'
            'words:N 取前 N 个词，负数取后 N 个\n'
            'tags:N 取前 N 个逗号分隔的标签，负数取后 N 个\n'
            'pre:X、suf:X 前面 / 后面加 X，值为空时不加\n'
            'pad:N 数字前面补 0 到 N 位\n'
            'lower、upper 转小写 / 大写\n\n'
            '角色过滤器（要写在文字过滤器前面）\n'
            'max:N 最多 N 个角色（默认 3）\n'
            'at:N 只取第 N 个角色\n'
            'each:N 每个角色最多 N 个字\n'
            'join:X 角色之间的分隔（默认 +）\n'
            'full 用完整的角色提示词',
          ),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('知道了'))],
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
          title: '絵空 Esora $appVersion',
          subtitle: 'NovelAI 第三方绘图客户端',
          trailing: OutlinedButton(onPressed: onCheck, child: const Text('检查更新')),
        ),
        _SwitchRow(
          title: '启动时自动检查更新',
          subtitle: '从 GitHub 检查正式版，有新版本时提醒，确认后才下载',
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
                  title: '设置和数据文件夹',
                  subtitle: dir?.path ?? '',
                  trailing: canOpenFolders
                      ? OutlinedButton(
                          onPressed: dir == null ? null : () => openFolder(dir),
                          child: const Text('打开'),
                        )
                      : const SizedBox.shrink(),
                ),
                _SettingRow(
                  title: '错误日志',
                  subtitle: hasLog ? '反馈问题时可以附上这个文件' : '还没有记录过错误',
                  trailing: canShareFiles
                      ? OutlinedButton(
                          onPressed: hasLog ? () => shareFile(log.path) : null,
                          child: const Text('分享'),
                        )
                      : OutlinedButton(
                          onPressed: hasLog ? () => revealInExplorer(log.path) : null,
                          child: const Text('在文件夹中显示'),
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

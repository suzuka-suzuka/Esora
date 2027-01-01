import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';

import '../api/generation.dart';
import '../api/proxy.dart';
import '../app/theme.dart';
import '../l10n/language.dart';
import 'prompt_chunks.dart';
import 'secret_box.dart';

export '../api/proxy.dart' show ProxyMode;
export '../l10n/language.dart' show AppLanguage;
export 'prompt_chunks.dart';

/// 蒙版的花纹（官网「蒙版显示设置」）。
enum MaskPattern {
  solid,
  stripes,
  crosshatch,
  dots,
  grid,
  checker,
  hearts;

  String get label => switch (this) {
    MaskPattern.solid => tr.solid,
    MaskPattern.stripes => tr.stripes,
    MaskPattern.crosshatch => tr.crosshatch,
    MaskPattern.dots => tr.dots,
    MaskPattern.grid => tr.grid,
    MaskPattern.checker => tr.checkerboard,
    MaskPattern.hearts => tr.hearts,
  };
}

/// 局部重绘编辑器的工具设置和蒙版显示设置，和官网一样记住上次的选择。
class MaskPrefs {
  MaskPrefs({
    this.brushSize = 4,
    this.squareBrush = false,
    this.contextArea = 96,
    this.color = 0,
    this.opacity = 50,
    this.pattern = MaskPattern.solid,
    this.border = true,
  });

  /// 笔刷大小，按蒙版格子（8 像素一格）算。官网默认 4，常用范围 4 到 50。
  double brushSize;
  bool squareBrush;

  /// 聚焦重绘的「最小上下文范围」：聚焦区域四周至少留这么多像素不涂。官网默认 96。
  int contextArea;

  /// 蒙版颜色：官网那 10 种里的第几个。
  int color;

  /// 蒙版不透明度（%）。
  int opacity;
  MaskPattern pattern;

  /// 蒙版边缘画一圈描边。
  bool border;

  Map<String, Object?> toJson() => {
    'brushSize': brushSize,
    'squareBrush': squareBrush,
    'contextArea': contextArea,
    'color': color,
    'opacity': opacity,
    'pattern': pattern.name,
    'border': border,
  };

  factory MaskPrefs.fromJson(Object? json) {
    final d = MaskPrefs();
    if (json is! Map) return d;
    num? n(String k) => json[k] is num ? json[k] as num : null;
    return MaskPrefs(
      brushSize: n('brushSize')?.toDouble().clamp(1, 200) ?? d.brushSize,
      squareBrush: json['squareBrush'] == true,
      contextArea: n('contextArea')?.toInt().clamp(0, 400) ?? d.contextArea,
      color: n('color')?.toInt().clamp(0, 9) ?? d.color,
      opacity: n('opacity')?.toInt().clamp(10, 100) ?? d.opacity,
      pattern: MaskPattern.values.asNameMap()[json['pattern']] ?? d.pattern,
      border: json['border'] != false,
    );
  }
}

/// 画布的笔尖（官网 Round / Soft Round / Square）。
enum BrushTip {
  round,
  softRound,
  square;

  String get label => switch (this) {
    BrushTip.round => tr.roundBrush,
    BrushTip.softRound => tr.softBrush,
    BrushTip.square => tr.squareBrushTip,
  };
}

/// 画布编辑器的工具设置，和官网 canvas-toolSettings 一样记住。
class CanvasPrefs {
  CanvasPrefs({
    this.drawSize = 20,
    this.eraseSize = 20,
    this.brushTip = BrushTip.round,
    this.pressure = false,
    this.fillTolerance = 15,
    this.blurIntensity = 50,
    this.layerPanelOpen = false,
  });

  /// 画笔、模糊、仿制共用的笔刷大小（像素）。
  double drawSize;

  /// 橡皮的大小。
  double eraseSize;
  BrushTip brushTip;

  /// 压感：用数位笔时按压力改变粗细。
  bool pressure;

  /// 填充的容差（0–100）。
  int fillTolerance;

  /// 模糊强度（1–100）。
  int blurIntensity;

  /// 图层面板开着没有。
  bool layerPanelOpen;

  Map<String, Object?> toJson() => {
    'drawSize': drawSize,
    'eraseSize': eraseSize,
    'brushTip': brushTip.name,
    'pressure': pressure,
    'fillTolerance': fillTolerance,
    'blurIntensity': blurIntensity,
    'layerPanelOpen': layerPanelOpen,
  };

  factory CanvasPrefs.fromJson(Object? json) {
    final d = CanvasPrefs();
    if (json is! Map) return d;
    num? n(String k) => json[k] is num ? json[k] as num : null;
    return CanvasPrefs(
      drawSize: n('drawSize')?.toDouble().clamp(1, 500) ?? d.drawSize,
      eraseSize: n('eraseSize')?.toDouble().clamp(1, 500) ?? d.eraseSize,
      brushTip: BrushTip.values.asNameMap()[json['brushTip']] ?? d.brushTip,
      pressure: json['pressure'] == true,
      fillTolerance: n('fillTolerance')?.toInt().clamp(0, 100) ?? d.fillTolerance,
      blurIntensity: n('blurIntensity')?.toInt().clamp(1, 100) ?? d.blurIntensity,
      layerPanelOpen: json['layerPanelOpen'] == true,
    );
  }
}

@visibleForTesting
bool? debugSupportsProxySettings;

/// Android 手机和平板都使用设备当前的网络，不配置应用内代理。
bool get supportsProxySettings => debugSupportsProxySettings ?? !Platform.isAndroid;

/// 需要记住的东西：连接信息、上次用的生成参数和几个开关。
class AppSettings {
  AppSettings({
    this.language = AppLanguage.system,
    this.theme = 'dark',
    this.customColors,
    this.welcomeCompleted = false,
    this.baseUrl = '',
    this.apiKey = '',
    ProxyMode proxyMode = ProxyMode.system,
    String proxyAddress = '',
    this.autoCheckUpdates = true,
    this.skippedUpdate = '',
    GenerationParams? params,
    this.streamPreview = true,
    this.tagSuggestions = true,
    this.highlightEmphasis = true,
    this.negativeDetached = true,
    List<PromptChunk>? chunks,
    List<ChunkCategory>? chunkCategories,
    this.exportVibesAsEncodings = false,
    Map<String, bool>? importOptions,
    Set<String>? seenHints,
    MaskPrefs? maskPrefs,
    CanvasPrefs? canvasPrefs,
    this.positionGrid = 'none',
    this.gridColumns = 3,
    this.gridRows = 3,
    this.imageScaleUp = true,
    this.compareMode = 'side',
    this.compareSync = true,
    this.compareDiff = true,
    this.transparencyBackground = 'checker',
    this.historyScrollLock = false,
    this.streamUnprocessed = false,
    this.msPerStepMegapixel = 300,
    this.straightAlpha = true,
    this.lockViewerCamera = false,
    this.reducedMotion = false,
    this.simpleOutputViewer = false,
    this.alwaysShowOpusUsageBar = false,
    this.showBatchCount = false,
    this.batchCount = 1,
    this.batchCooldown = 0,
    this.imageFolder,
    this.privateCopy = true,
    this.privateExport = false,
    this.showGalleryInfo = true,
    this.filenameTemplateEnabled = false,
    this.filenameTemplate = '{prompt} s-{seed}',
    this.directorTool = 'bg-removal',
    this.selectedImage,
    this.imageLayoutPresetId = 'layout-a',
    this.imageCustomLayout,
    Map<String, Object?>? layoutOverlay,
    Map<String, Map<String, Object?>>? modelParams,
    Set<String>? galleryFavorites,
    List<String>? galleryFolders,
    Set<String>? previousImageFolders,
    this.galleryThumbSize = 160,
    this.galleryNewestFirst = true,
  }) : proxyMode = supportsProxySettings ? proxyMode : ProxyMode.none,
       proxyAddress = supportsProxySettings ? proxyAddress : '',
       galleryFavorites = galleryFavorites ?? {},
       galleryFolders = galleryFolders ?? [],
       previousImageFolders = previousImageFolders ?? {},
       maskPrefs = maskPrefs ?? MaskPrefs(),
       modelParams = modelParams ?? {},
       canvasPrefs = canvasPrefs ?? CanvasPrefs(),
       layoutOverlay = layoutOverlay ?? {},
       params = params ?? GenerationParams(),
       chunks = chunks ?? [],
       chunkCategories = chunkCategories ?? [],
       importOptions = importOptions ?? {},
       seenHints = seenHints ?? {};

  AppLanguage language;
  String theme;
  ThemeColors? customColors;
  bool welcomeCompleted;
  String baseUrl;

  /// 存进设置文件时由 [SettingsStore] 加密（Windows 用 DPAPI），内存里是明文。
  String apiKey;

  /// 设置文件里有加密过的密钥但解不开（在别的电脑或 Windows 账户上存的），[apiKey] 只好是空的。
  /// 只在这次运行里有用，不存。
  bool apiKeyUnreadable = false;

  /// Android 忽略旧版本保存的代理模式和地址。
  ProxyMode proxyMode;

  /// 手动设置的 HTTP 代理，例如 `127.0.0.1:7890`。
  String proxyAddress;

  /// 只控制启动时的提醒。手动检查仍会显示跳过的版本。
  bool autoCheckUpdates;
  String skippedUpdate;

  GenerationParams params;

  /// 生成时显示中间步骤的预览（官网的实时预览）。
  bool streamPreview;

  /// 输入提示词时弹出标签建议。
  bool tagSuggestions;

  /// 提示词里的加权部分用颜色标出来。
  bool highlightEmphasis;

  /// 负面提示词单独放在提示词下面（官网默认）；false 时和提示词合成两个标签页。
  bool negativeDetached;

  /// 提示词片段（按显示顺序）。提示词里用 `!macro:名字!` 引用，输入 @ 或在片段面板里点一下插入。
  List<PromptChunk> chunks;

  /// 片段分类（按显示顺序）。
  List<ChunkCategory> chunkCategories;

  /// 片段名字 → 内容，展开提示词用。
  Map<String, String> get promptChunks => {for (final c in chunks) c.label: c.expansion};

  /// 官网 Vibe 菜单里的「导出为编码」：导出的文件只带编码、不带原图。
  bool exportVibesAsEncodings;

  /// 导入图片参数时各个勾选框上次的选择（官网也会记住）。
  Map<String, bool> importOptions;

  /// 只提示一次的说明，提示过的记在这里。
  Set<String> seenHints;

  /// 局部重绘编辑器的笔刷和蒙版显示设置。
  MaskPrefs maskPrefs;

  /// 画布编辑器的笔刷、填充、模糊设置。
  CanvasPrefs canvasPrefs;

  /// 摆角色位置时的参考线：none / thirds / golden / grid（官网也会记住）。
  String positionGrid;

  /// 参考线选「网格」时的列数、行数（2 到 12，默认 3）。
  int gridColumns;
  int gridRows;

  /// 图片比显示区域小时放大显示（官网「显示设置」里的开关，默认开）。
  bool imageScaleUp;

  /// 对比模式（官网没有）怎么看：side 左右并排，wipe 叠在一起拖分割线。
  String compareMode;

  /// 对比模式里两格的缩放、平移一起动。
  bool compareSync;

  /// 对比模式下面列出两张图参数的不同。
  bool compareDiff;

  /// 透明图片底下垫什么：checker / checkerLight / checkerDark / none / black / white / gray /
  /// red / green / blue，或者 `#RRGGBB` 自定义颜色。
  String transparencyBackground;

  /// 锁定历史栏的滚动位置（官网的「锁定滚动位置」，关着时出新图会滚到最新）。
  bool historyScrollLock;

  /// 官网「流式预览不处理」：关着时生成中的预览模糊处理、头几步不显示。
  bool streamUnprocessed;

  /// 官网估计非流式生成要多久用的：每百万像素每步多少毫秒，每次生成完按实际用时更新。
  double msPerStepMegapixel;

  /// 官网「透明图片的 Alpha 模式」：直通（默认）还是预乘。只影响 V5。
  bool straightAlpha;

  /// 官网「锁定输出区镜头」：输出区不能拖动和缩放。
  bool lockViewerCamera;

  /// 官网「减少动画」：输出区移动时不做动画。
  bool reducedMotion;

  /// 官网「简洁输出视图」：只显示当前这张，不显示最近几批。
  bool simpleOutputViewer;

  /// V5 模型始终显示 Opus 额度条。关闭时只在两种额度都不足 5% 时显示。
  bool alwaysShowOpusUsageBar;

  /// 「生成张数」那一栏现在显示的是生成批次（点标题切换）。只管显示，张数和批次都一直有效。
  bool showBatchCount;

  /// 点一次生成连着跑几批，每批按「生成张数」出图（官网没有）。
  int batchCount;

  /// 每批之间等几秒（中转限并发、怕 429 时用）。
  double batchCooldown;

  /// 批次数和冷却的范围。
  static const maxBatchCount = 50;
  static const maxBatchCooldown = 3600.0;

  /// 官网「自定义文件名模板」：存图时按模板起名。
  bool filenameTemplateEnabled;
  String filenameTemplate;

  /// 为空时使用系统默认存图目录。
  String? imageFolder;

  /// 复制和分享默认清理，另存和历史打包保留原有行为。
  bool privateCopy;
  bool privateExport;
  bool showGalleryInfo;

  /// 导演工具页上次选的工具（官网存在 image-tool 里）。
  String directorTool;

  /// 上次关掉时选中（输出区正在看）的那张图的文件路径，重开后还选它。
  String? selectedImage;

  /// 生图页用哪套布局：layout-a 到 layout-e，或 custom（官网的 imageLayoutPresetId）。
  String imageLayoutPresetId;

  /// 自己编辑的布局（官网格式的 JSON）。
  Map<String, Object?>? imageCustomLayout;

  /// 每套布局的界面状态：面板宽度、收起的面板和分组、分组高度、选中的标签页
  /// （官网存在 imagegen-layout-overlay 里）。
  Map<String, Object?> layoutOverlay;

  /// 不是当前模型的那些模型上次用的设置（官网 imagegen-params-模型名），换模型时换回来。
  Map<String, Map<String, Object?>> modelParams;

  /// 图库里收藏的图（文件路径）。
  Set<String> galleryFavorites;

  /// 图库除了存图文件夹，还读这些文件夹（比如从官网下载的图）。
  List<String> galleryFolders;

  /// 旧存图目录仍在图库时，保留其中收藏副本的标记。
  Set<String> previousImageFolders;

  /// 图库缩略图的大小（像素）。
  int galleryThumbSize;

  /// 图库最新的排在前面。
  bool galleryNewestFirst;

  bool get isConnectionSet => baseUrl.trim().isNotEmpty && apiKey.trim().isNotEmpty;

  bool get needsWelcome => !welcomeCompleted && !isConnectionSet && !apiKeyUnreadable;

  Map<String, Object?> toJson() => {
    'language': language.tag,
    'theme': theme,
    'customColors': ?customColors?.toJson(),
    'welcomeCompleted': welcomeCompleted,
    'baseUrl': baseUrl,
    'apiKey': apiKey,
    if (supportsProxySettings) ...{'proxyMode': proxyMode.name, 'proxyAddress': proxyAddress},
    'autoCheckUpdates': autoCheckUpdates,
    'skippedUpdate': skippedUpdate,
    'params': params.toJson(),
    'streamPreview': streamPreview,
    'tagSuggestions': tagSuggestions,
    'highlightEmphasis': highlightEmphasis,
    'negativeDetached': negativeDetached,
    'chunks': [for (final c in chunks) c.toJson()],
    'chunkCategories': [for (final c in chunkCategories) c.toJson()],
    'exportVibesAsEncodings': exportVibesAsEncodings,
    'importOptions': importOptions,
    'seenHints': seenHints.toList(),
    'maskPrefs': maskPrefs.toJson(),
    'canvasPrefs': canvasPrefs.toJson(),
    'positionGrid': positionGrid,
    'gridColumns': gridColumns,
    'gridRows': gridRows,
    'imageScaleUp': imageScaleUp,
    'compareMode': compareMode,
    'compareSync': compareSync,
    'compareDiff': compareDiff,
    'transparencyBackground': transparencyBackground,
    'historyScrollLock': historyScrollLock,
    'streamUnprocessed': streamUnprocessed,
    'msPerStepMegapixel': msPerStepMegapixel,
    'straightAlpha': straightAlpha,
    'lockViewerCamera': lockViewerCamera,
    'reducedMotion': reducedMotion,
    'simpleOutputViewer': simpleOutputViewer,
    'alwaysShowOpusUsageBar': alwaysShowOpusUsageBar,
    'showBatchCount': showBatchCount,
    'batchCount': batchCount,
    'batchCooldown': batchCooldown,
    'imageFolder': ?imageFolder,
    'privateCopy': privateCopy,
    'privateExport': privateExport,
    'showGalleryInfo': showGalleryInfo,
    'filenameTemplateEnabled': filenameTemplateEnabled,
    'filenameTemplate': filenameTemplate,
    'directorTool': directorTool,
    'selectedImage': ?selectedImage,
    'imageLayoutPresetId': imageLayoutPresetId,
    'imageCustomLayout': ?imageCustomLayout,
    'layoutOverlay': layoutOverlay,
    'modelParams': modelParams,
    'galleryFavorites': galleryFavorites.toList(),
    'galleryFolders': galleryFolders,
    'previousImageFolders': previousImageFolders.toList(),
    'galleryThumbSize': galleryThumbSize,
    'galleryNewestFirst': galleryNewestFirst,
  };

  factory AppSettings.fromJson(Map<String, Object?> json) {
    final params = json['params'];
    // 旧版只存了「名字 → 内容」。
    final oldChunks = json['promptChunks'];
    final chunks = json['chunks'];
    final categories = json['chunkCategories'];
    final options = json['importOptions'];
    final hints = json['seenHints'];
    final colors = ThemeColors.fromJson(json['customColors']);
    final theme = json['theme'];
    return AppSettings(
      language: AppLanguage.fromTag(json['language']),
      theme: theme is String && (themes.containsKey(theme) || (theme == 'custom' && colors != null))
          ? theme
          : 'dark',
      customColors: colors,
      welcomeCompleted: json['welcomeCompleted'] == true,
      baseUrl: json['baseUrl'] is String ? json['baseUrl'] as String : '',
      apiKey: json['apiKey'] is String ? json['apiKey'] as String : '',
      proxyMode: ProxyMode.values.asNameMap()[json['proxyMode']] ?? ProxyMode.system,
      proxyAddress: json['proxyAddress'] is String ? json['proxyAddress'] as String : '',
      autoCheckUpdates: json['autoCheckUpdates'] != false,
      skippedUpdate: json['skippedUpdate'] is String ? json['skippedUpdate'] as String : '',
      params: params is Map<String, Object?> ? GenerationParams.fromJson(params) : null,
      streamPreview: json['streamPreview'] != false,
      tagSuggestions: json['tagSuggestions'] != false,
      highlightEmphasis: json['highlightEmphasis'] != false,
      negativeDetached: json['negativeDetached'] != false,
      chunks: chunks is List
          ? [for (final c in chunks.map(PromptChunk.fromJson)) ?c]
          : oldChunks is Map
          ? [
              for (final e in oldChunks.entries)
                if (e.key is String && e.value is String)
                  PromptChunk(label: e.key as String, expansion: e.value as String),
            ]
          : null,
      chunkCategories: categories is List
          ? [for (final c in categories.map(ChunkCategory.fromJson)) ?c]
          : null,
      exportVibesAsEncodings: json['exportVibesAsEncodings'] == true,
      importOptions: options is Map
          ? {
              for (final e in options.entries)
                if (e.key is String && e.value is bool) e.key as String: e.value as bool,
            }
          : null,
      seenHints: hints is List
          ? {
              for (final h in hints)
                if (h is String) h,
            }
          : null,
      maskPrefs: MaskPrefs.fromJson(json['maskPrefs']),
      canvasPrefs: CanvasPrefs.fromJson(json['canvasPrefs']),
      positionGrid: const ['none', 'thirds', 'golden', 'grid'].contains(json['positionGrid'])
          ? json['positionGrid'] as String
          : 'none',
      gridColumns: json['gridColumns'] is int ? (json['gridColumns'] as int).clamp(2, 12) : 3,
      gridRows: json['gridRows'] is int ? (json['gridRows'] as int).clamp(2, 12) : 3,
      imageScaleUp: json['imageScaleUp'] != false,
      compareMode: json['compareMode'] == 'wipe' ? 'wipe' : 'side',
      compareSync: json['compareSync'] != false,
      compareDiff: json['compareDiff'] != false,
      transparencyBackground: json['transparencyBackground'] is String
          ? json['transparencyBackground'] as String
          : 'checker',
      historyScrollLock: json['historyScrollLock'] == true,
      streamUnprocessed: json['streamUnprocessed'] == true,
      msPerStepMegapixel:
          json['msPerStepMegapixel'] is num && (json['msPerStepMegapixel'] as num) > 0
          ? (json['msPerStepMegapixel'] as num).toDouble()
          : 300,
      straightAlpha: json['straightAlpha'] != false,
      lockViewerCamera: json['lockViewerCamera'] == true,
      reducedMotion: json['reducedMotion'] == true,
      simpleOutputViewer: json['simpleOutputViewer'] == true,
      // 旧版 showFreeUsage 默认开启，不能据此判断用户主动选择了始终显示。
      alwaysShowOpusUsageBar: json['alwaysShowOpusUsageBar'] == true,
      showBatchCount: json['showBatchCount'] == true,
      batchCount: json['batchCount'] is num
          ? (json['batchCount'] as num).clamp(1, maxBatchCount).floor()
          : 1,
      batchCooldown: json['batchCooldown'] is num
          ? (json['batchCooldown'] as num).toDouble().clamp(0, maxBatchCooldown)
          : 0,
      imageFolder: json['imageFolder'] is String ? json['imageFolder'] as String : null,
      privateCopy: json['privateCopy'] != false,
      privateExport: json['privateExport'] == true,
      showGalleryInfo: json['showGalleryInfo'] != false,
      filenameTemplateEnabled: json['filenameTemplateEnabled'] == true,
      filenameTemplate: json['filenameTemplate'] is String
          ? json['filenameTemplate'] as String
          : '{prompt} s-{seed}',
      directorTool: json['directorTool'] is String ? json['directorTool'] as String : 'bg-removal',
      selectedImage: json['selectedImage'] is String ? json['selectedImage'] as String : null,
      imageLayoutPresetId: json['imageLayoutPresetId'] is String
          ? json['imageLayoutPresetId'] as String
          : 'layout-a',
      imageCustomLayout: (json['imageCustomLayout'] as Map?)?.cast<String, Object?>(),
      layoutOverlay: (json['layoutOverlay'] as Map?)?.cast<String, Object?>(),
      modelParams: {
        if (json['modelParams'] case final Map m)
          for (final e in m.entries)
            if (e.key is String && e.value is Map)
              e.key as String: (e.value as Map).cast<String, Object?>(),
      },
      previousImageFolders: {
        if (json['previousImageFolders'] case final List list) ...list.whereType<String>(),
      },
      galleryFavorites: {
        if (json['galleryFavorites'] case final List list)
          for (final f in list)
            if (f is String) f,
      },
      galleryFolders: [
        if (json['galleryFolders'] case final List list)
          for (final f in list)
            if (f is String) f,
      ],
      galleryThumbSize: json['galleryThumbSize'] is int
          ? (json['galleryThumbSize'] as int).clamp(96, 320)
          : 160,
      galleryNewestFirst: json['galleryNewestFirst'] != false,
    );
  }
}

/// 把设置存成一个 JSON 文件。
///
/// 有 [secrets] 时，密钥和带用户名密码的代理地址加密后再写：文件里没有 `apiKey`，
/// 换成 `apiKeyEncrypted`（代理是 `proxyAddressEncrypted`）。旧版明文存的读进来后马上加密存回去。
class SettingsStore {
  SettingsStore(this.file, {this.secrets});

  final File file;

  /// null 时明文保存（还没有加密办法的平台、单元测试）。
  final SecretBox? secrets;

  /// 要加密的项。
  static List<String> get _secretFields =>
      supportsProxySettings ? const ['apiKey', 'proxyAddress'] : const ['apiKey'];

  /// 上次加密的结果。DPAPI 每次加密出来都不一样，设置又存得很勤，记一下省得每次重算。
  final _sealed = <String, (String, String)>{};

  /// Windows 上是 `%APPDATA%\Esora\Esora\settings.json`。
  static Future<SettingsStore> open() async {
    final dir = await getApplicationSupportDirectory();
    return SettingsStore(
      File('${dir.path}${Platform.pathSeparator}settings.json'),
      secrets: SecretBox.platform(),
    );
  }

  /// 这一项的值需不需要加密：密钥都要；代理地址只有带了用户名密码（有 `@`）才要。
  static bool _isSecret(String field, String value) =>
      value.isNotEmpty && (field != 'proxyAddress' || value.contains('@'));

  Future<AppSettings> load() async {
    if (!await file.exists()) return AppSettings();
    try {
      final data = jsonDecode(await file.readAsString());
      if (data is Map<String, Object?>) return await _decode(data);
    } on FormatException {
      // 文件坏了，下面挪开后用默认值。
    }
    await file.rename('${file.path}.broken');
    return AppSettings();
  }

  Future<AppSettings> _decode(Map<String, Object?> data) async {
    final box = secrets;
    final unreadable = <String>{};
    var plaintext = false;
    for (final field in _secretFields) {
      final sealed = data.remove('${field}Encrypted');
      if (sealed is String) {
        final plain = await box?.open(sealed);
        if (plain == null) {
          unreadable.add(field);
        } else {
          data[field] = plain;
          _sealed[field] = (plain, sealed);
        }
      } else if (box != null) {
        if (data[field] case final String value when _isSecret(field, value)) plaintext = true;
      }
    }
    final settings = AppSettings.fromJson(data)..apiKeyUnreadable = unreadable.contains('apiKey');
    // 已经配置过的用户即使以后手动清空密钥，也不用再走首次引导。
    if (settings.isConnectionSet || settings.apiKeyUnreadable) settings.welcomeCompleted = true;
    if (plaintext) {
      try {
        await save(settings);
      } on FileSystemException {
        // 存不回去就下次再说，设置照样能用。
      }
    }
    return settings;
  }

  Future<Map<String, Object?>> _encode(AppSettings settings) async {
    final json = settings.toJson();
    final box = secrets;
    if (box == null) return json;
    Future<String?> seal(String field, Object? value) async {
      if (value is! String || !_isSecret(field, value)) return null;
      final cached = _sealed[field];
      if (cached != null && cached.$1 == value) return cached.$2;
      final sealed = await box.seal(value);
      if (sealed != null) _sealed[field] = (value, sealed);
      return sealed;
    }

    final sealed = {for (final field in _secretFields) field: ?await seal(field, json[field])};
    // 加密失败的项照旧明文写，免得密钥丢了。
    return {
      for (final MapEntry(:key, :value) in json.entries)
        if (sealed[key] case final s?) '${key}Encrypted': s else key: value,
    };
  }

  /// 上一次还没写完的保存：一次只写一个，免得两次保存同时写临时文件。
  Future<void> _saving = Future.value();

  /// 先写临时文件再替换，避免写一半断电把设置弄坏。
  Future<void> save(AppSettings settings) {
    final next = _saving.catchError((_) {}).then((_) => _write(settings));
    _saving = next;
    return next;
  }

  Future<void> _write(AppSettings settings) async {
    final content = const JsonEncoder.withIndent('  ').convert(await _encode(settings));
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(content, flush: true);
    await temp.rename(file.path);
  }
}

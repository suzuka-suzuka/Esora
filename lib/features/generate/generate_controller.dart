import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart' show Archive, ArchiveFile, ZipDecoder, ZipEncoder;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import '../../api/cost.dart';
import '../../api/generation.dart';
import '../../api/metadata_import.dart';
import '../../api/nai_client.dart';
import '../../api/proxy.dart';
import '../../api/references.dart';
import '../../core/favorites.dart';
import '../../core/image_ops.dart';
import '../../core/filename_template.dart';
import '../../core/image_store.dart';
import '../../core/inpaint.dart';
import '../../core/local_image.dart';
import '../../core/mask_grid.dart';
import '../../core/pixel_snap.dart';
import '../../core/png_metadata.dart';
import '../../core/private_image.dart';
import '../../core/settings.dart';
import '../../core/token_counter.dart';
import '../../core/vibe_cache.dart';
import '../../core/vibe_store.dart';

import '../../l10n/language.dart';
import 'generation_progress.dart';
import 'history_store.dart';
import 'token_usage.dart';

export 'history_store.dart' show HistoryStore;
export 'token_usage.dart' show TokenMeter, TokenUsage;

part 'director_state.dart';
part 'pin_state.dart';

typedef ClientFactory = NaiClient Function(AppSettings settings);

/// 按设置里的地址、密钥和代理连网；空闲的连接留 10 分钟。
NaiClient defaultClientFactory(AppSettings s) => NaiClient(
  baseUrl: s.baseUrl,
  apiKey: s.apiKey,
  httpClient: ProxyHttpClient(mode: s.proxyMode, address: s.proxyAddress),
);

/// 历史栏里的一张图。
class HistoryEntry {
  HistoryEntry({
    required this.params,
    required this.seed,
    required this.batchSize,
    this.action = GenerateAction.generate,
    String? tool,
    this.file,
    this.bytes,
    int? width,
    int? height,
    this.original,
    String? variant,
    this.toolParams,
    this.index = 0,
    this.variationOriginal = false,
    bool? hasParams,
    DateTime? time,
    Object? batch,
  }) : toolId = imageToolId(tool),
       hasParams = switch (imageToolId(tool)) {
         'upscale' => hasParams ?? original?.hasParams ?? true,
         final id => !isDirectorResult(id),
       },
       variantId = switch (variant) {
         '蒙版' => 'mask',
         '生成' => 'generated',
         '混合' => 'blend',
         _ => variant,
       },
       width = width ?? params.width,
       height = height ?? params.height,
       time = time ?? DateTime.now(),
       batch = batch ?? Object();

  /// 同一次生成出来的几张共用一个（官网输出画布按批次排）。
  final Object batch;

  /// 这一批里的第几张（从 0 开始）。
  final int index;

  /// 生成的时间。
  final DateTime time;

  /// 生成这张图时的参数。
  final GenerationParams params;

  /// 这张图实际的种子（批量生成时每张不同）。
  final int seed;

  /// 同一批生成了几张。
  final int batchSize;

  /// 文生图、图生图还是局部重绘，历史栏里用小图标标出来。
  final GenerateAction action;

  /// 工具和结果类型只存 ID，显示时才翻译，切换语言不改变文件名模板。
  final String? toolId;
  String? get tool => imageToolLabel(toolId);

  /// 用 [params] 和 [seed] 能不能再出这张图，不能的不给复用，也不比参数。
  /// 导演工具的结果是重新画的，不能；放大不改画面，跟着原来那张图。
  /// 不能的也照样记着参数，变体要用。
  final bool hasParams;

  /// 存下来的文件；没存上时为空，图片留在内存里。
  final File? file;
  final Uint8List? bytes;

  /// 图片实际的像素尺寸（放大、导演工具的结果和参数里的不一样）。
  final int width;
  final int height;

  /// 增强、放大、导演工具处理前的历史图。
  final HistoryEntry? original;

  /// 一次返回几张时这张是哪一种（移除背景的「蒙版 / 生成 / 混合」）。
  final String? variantId;
  String? get variant => switch (variantId) {
    'mask' => tr.mask,
    'generated' => tr.generatedVariant,
    'blend' => tr.blend,
    _ => variantId,
  };

  /// 同一次返回的几种（包括自己）；只有一张时为空。
  List<HistoryEntry> variants = const [];

  /// 导演工具的结果：当时的工具设置（官网 Ctrl+点击历史里的结果可以复用）。
  final Map<String, Object?>? toolParams;
  DirectorTool? get reusableTool =>
      DirectorTool.values.where((tool) => tool.id == toolParams?['tool']).firstOrNull;

  /// 变体那一批最前面放的原图（官网标着 ORIGINAL）：和原来那张共用文件，不另存，
  /// 打包下载时跳过。
  final bool variationOriginal;

  ImageProvider get image {
    if (file == null) return MemoryImage(bytes!);
    return Platform.isWindows ? LocalImageProvider(path: file!.path) : FileImage(file!);
  }

  Future<Uint8List> readBytes() async => bytes ?? await file!.readAsBytes();
}

/// 图生图的基础图，可以带局部重绘的蒙版。只在这次打开程序时有效，不保存。
class BaseImage {
  BaseImage({required this.bytes, required this.width, required this.height, this.source});

  /// 原始文件内容，生成时再缩放成画布尺寸。
  final Uint8List bytes;

  /// 原图的像素尺寸，蒙版的笔画坐标也按这个算。
  final int width;
  final int height;

  /// 从历史栏哪张图来的；上传的图为空。
  final HistoryEntry? source;

  /// 局部重绘蒙版：按画布 8 像素一格（和官网一样）；没涂过就是图生图。
  MaskGrid? mask;

  /// 官网的「聚焦重绘」：在编辑器里框出的区域（和 [mask] 同一套格子坐标），
  /// 生成时只把这块放大到约 1MP 重画，再贴回。没框时为空。
  CellRect? focusArea;

  late final ImageProvider image = Platform.isWindows
      ? LocalImageProvider(bytes: bytes)
      : MemoryImage(bytes);

  bool get hasMask => mask?.isNotEmpty ?? false;
  bool get focused => hasMask && focusArea != null;
}

/// 顶栏「重置」清掉的东西，撤销时原样放回去。
class ClearedInputs {
  ClearedInputs._({
    required this.prompt,
    required this.negativePrompt,
    required this.characters,
    required this.baseImage,
    required this.vibeGroup,
    required this.vibes,
    required this.preciseRefs,
  });

  final String prompt;
  final String negativePrompt;
  final List<CharacterPrompt> characters;
  final BaseImage? baseImage;

  /// 清的是哪个模型那一组 Vibe（撤销前换了模型也放回原来那组）。
  final String vibeGroup;
  final List<VibeReference> vibes;
  final List<PreciseReference> preciseRefs;

  bool get isEmpty =>
      prompt.isEmpty &&
      negativePrompt.isEmpty &&
      characters.isEmpty &&
      baseImage == null &&
      vibes.isEmpty &&
      preciseRefs.isEmpty;
}

class LiveBacking {
  const LiveBacking(this.source, this.coverage, this.area);

  final ImageProvider source;
  final Uint8List coverage;
  final PixelRect area;
}

class LiveFrame {
  Uint8List? step;
  Uint8List? result;

  bool get hasImage => step != null || result != null;
}

class LiveBatch {
  LiveBatch(this.width, this.height, int count, {this.backing, this.variationOf})
    : frames = List.generate(count, (_) => LiveFrame());

  final Object id = Object();
  final int width, height;
  final LiveBacking? backing;
  final HistoryEntry? variationOf;
  final List<LiveFrame> frames;
  int shown = 0;

  LiveFrame get current => frames[shown];

  /// 变体原图在历史中占第一格，不占服务器返回的样本编号。
  int get firstIndex => variationOf == null ? 0 : 1;
}

/// 生成前准备好的基础图：发给服务器的图和蒙版，以及把结果贴回原图的办法。
class _PreparedBase {
  const _PreparedBase(
    this.image, {
    this.mask,
    this.backing,
    this.compose,
    this.requestWidth,
    this.requestHeight,
  });

  final Uint8List image;
  final Uint8List? mask;
  final LiveBacking? backing;
  final Future<Uint8List> Function(Uint8List generated)? compose;

  /// 聚焦重绘时请求用的尺寸（框出的区域放大到约 1MP）；为空时就是画布尺寸。
  final int? requestWidth;
  final int? requestHeight;
}

/// 官网导入图片参数时的勾选项（每项的选择会记住）。
class ImportOptions {
  ImportOptions({
    this.prompt = true,
    this.uc = true,
    this.characters = true,
    this.appendCharacters = false,
    this.vibes = false,
    this.appendVibes = false,
    this.settings = false,
    this.seed = false,
    this.clean = false,
    this.actual = false,
  });

  bool prompt;
  bool uc;
  bool characters;
  bool appendCharacters;
  bool vibes;
  bool appendVibes;
  bool settings;
  bool seed;

  /// 「清理导入」：去掉 [] {}，逗号后补空格。
  bool clean;

  /// 「实际抽到的提示词」：提示词里的随机段用图里记的抽选结果。
  bool actual;

  Map<String, bool> toJson() => {
    'prompt': prompt,
    'uc': uc,
    'characters': characters,
    'appendCharacters': appendCharacters,
    'vibes': vibes,
    'appendVibes': appendVibes,
    'settings': settings,
    'seed': seed,
    'clean': clean,
    'actual': actual,
  };

  factory ImportOptions.fromJson(Map<String, bool> json) {
    final d = ImportOptions();
    return ImportOptions(
      prompt: json['prompt'] ?? d.prompt,
      uc: json['uc'] ?? d.uc,
      characters: json['characters'] ?? d.characters,
      appendCharacters: json['appendCharacters'] ?? d.appendCharacters,
      vibes: json['vibes'] ?? d.vibes,
      appendVibes: json['appendVibes'] ?? d.appendVibes,
      settings: json['settings'] ?? d.settings,
      seed: json['seed'] ?? d.seed,
      clean: json['clean'] ?? d.clean,
      actual: json['actual'] ?? d.actual,
    );
  }
}

/// 任务判断只看类型，用户切换显示语言不会影响进度、预览或批量生成。
enum GenerationTask { generate, encodeVibe, enhance, variations, upscale, director, pixelSnap }

/// 生成页的状态：参数、参考图、账户、历史和生成过程。
class GenerateController extends ChangeNotifier {
  GenerateController({
    required this.settings,
    required this.settingsStore,
    required this.imageStore,
    this.clientFactory = defaultClientFactory,
    this.vibeCache,
    this.vibeStore,
    this.historyStore,
  }) {
    final saved = vibeStore?.initial;
    if (saved != null) {
      for (final e in saved.entries) {
        _vibeGroups[e.key] = e.value;
      }
    }
    // 历史栏和上次选中的图：上次那张不在了就选最新的。
    final restored = historyStore?.initial ?? const [];
    if (restored.isNotEmpty) {
      history.addAll(restored);
      final path = settings.selectedImage;
      selected = history.where((e) => e.file?.path == path).firstOrNull ?? history.first;
    }
    // 钉图板：钉上的图要对回历史，所以在历史之后读。
    _restoreBoards(this, historyStore?.initialBoards);
  }

  final AppSettings settings;
  final SettingsStore settingsStore;
  final ImageStore imageStore;
  final ClientFactory clientFactory;

  /// Vibe 编码的本地缓存；为空时每次都重新编码。
  final VibeCache? vibeCache;

  /// Vibe 列表存在这里，重开程序后还在；为空时只在这次打开时有效。
  final VibeStore? vibeStore;

  /// 历史栏存在这里，重开程序后还在；为空时只在这次打开时有效。
  final HistoryStore? historyStore;

  /// 图片工具条上的收藏按钮用（图库那边做）；为空时不显示收藏按钮。
  ImageFavorites? favorites;

  /// 历史栏变了（加了新图、拿掉了几张）：马上存，免得刚生成完就关掉时丢了。
  void _saveHistory() => historyStore?.save(history);

  /// 钉图板变了：刷新界面，稍后存（拖动、打字时改得很勤，停一下再存）。
  void _boardsChanged() {
    // 当前钉图板上没图了（拿掉、撤销、换板）：没有参照图，退出对比。
    if (activeBoard.pins.isEmpty) _comparing = false;
    notifyListeners();
    _scheduleBoardSave();
  }

  Timer? _boardSaveTimer;

  void _scheduleBoardSave() {
    if (historyStore == null || _disposed) return;
    _boardSaveTimer?.cancel();
    _boardSaveTimer = Timer(const Duration(milliseconds: 800), _saveBoards);
  }

  Future<void> _saveBoards() async {
    _boardSaveTimer?.cancel();
    await historyStore?.saveBoards(_encodeBoards(this));
  }

  GenerationParams get params => settings.params;

  /// 参数被整体替换（复用历史图、导入元数据）时加一，输入框据此重建。
  int paramsVersion = 0;

  AccountInfo? account;
  bool keyRejected = false;
  int _accountRevision = 0;
  int _backgroundRevision = 0;
  bool _background = false;

  bool get hasTransfers => busy || runningBatches || encodingVibes.isNotEmpty;

  void enterBackground() {
    _background = true;
    _backgroundRevision++;
    _accountRevision++;
    unawaited(flush());
  }

  /// Android 切网或休眠后重建补全连接。绘图和编码请求独立，新建连接不会中断它们。
  Future<void> resumeConnections() async {
    if (!_background || _disposed) return;
    _background = false;
    _tagClient?.close();
    _tagClient = null;
    _lastTagRequest = null;
    if (!busy && encodingVibes.isEmpty) await refreshAccount(recover: true);
  }

  String _taskError(NaiException e, int revision) =>
      e.interrupted && (_background || revision != _backgroundRevision)
      ? tr.backgroundInterrupted
      : e.message;

  /// 官网根据当前模型决定是否显示额度条。自动显示时分别比较两种余额，不取整、不相加。
  double? get freeUsagePercent {
    final a = account;
    if (!params.model.isV5 || a == null || !a.active || a.tier < 3) return null;
    final regular = a.usagePercent;
    if (regular == null || !regular.isFinite) return null;
    if (!settings.alwaysShowOpusUsageBar && (regular >= 5 || a.purchasedPercent >= 5)) {
      return null;
    }
    return max(0.0, regular);
  }

  GenerationTask? task;
  bool get busy => task != null;

  /// 正在做什么（生成中、放大中……），显示在生成按钮和图片区。
  String? get busyLabel => switch (task) {
    GenerationTask.generate => tr.generating,
    GenerationTask.encodeVibe => tr.encodingVibe,
    GenerationTask.enhance => tr.enhancing,
    GenerationTask.variations => tr.generatingVariations,
    GenerationTask.upscale => tr.upscaling,
    GenerationTask.director => tr.runningTool(directorTool.label),
    GenerationTask.pixelSnap => tr.runningTool(DirectorTool.pixelSnap.label),
    null => null,
  };

  LiveBatch? live;

  /// 这次的图已经回来了（进度条不再算「生成中」）。
  bool _imagesArrived = false;

  /// 官网的「生成中」：从开始到图回来，图片区顶部的进度条显示着（没有进度时来回滑）。
  bool get awaitingImages => busy && !_imagesArrived;

  /// 进度条走到哪了；生成中为空时进度条来回滑动（还没有进度）。
  GenerationProgress? generationProgress;
  Timer? _progressDoneTimer;

  /// 历史栏最前面有一格生成中那批的占位（官网生成一开始就把这批放进历史）。
  bool get pendingBatch => live != null;
  int get pendingWidth => live?.width ?? 1;
  int get pendingHeight => live?.height ?? 1;
  int get pendingCount => live?.frames.length ?? 1;

  /// 正在看生成中的那批（照官网）：流式一开始就切过去；非流式停在原来那张，出完才切。
  /// 生成中点了别的图、去看钉图板就不看了，流式出完也不再跳过去。
  bool followingGeneration = false;

  /// 这次生成一开始就切过去了；没切过去的（非流式）出完图再切。
  bool _focusedAtStart = false;

  /// 图片区显示生成中的那批（有预览显示预览，没有就空着）。
  bool get showingGeneration => busy && followingGeneration;

  String? error;

  /// 要弹一下的提示（不是错误），页面收到后显示在底部。
  final _messages = StreamController<String>.broadcast();
  Stream<String> get messages => _messages.stream;

  void _tell(String text) {
    if (!_disposed) _messages.add(text);
  }

  /// 只提示一次的说明：提示过就记在设置里。
  void _tellOnce(String key, String text) {
    if (settings.seenHints.contains(key)) return;
    settings.seenHints.add(key);
    _scheduleSave();
    _tell(text);
  }

  final List<HistoryEntry> history = [];
  HistoryEntry? _selected;
  HistoryEntry? get selected => _selected;
  set selected(HistoryEntry? entry) {
    if (entry != _selected) showingOriginal = false;
    _selected = entry;
  }

  /// 钉图板（官网的 Pins）：可以有好几块，只在这次打开时有效（官网也不保存）。
  final List<PinBoard> pinBoards = [PinBoard('board-1', '')];
  String activeBoardId = 'board-1';

  /// 钉图板的撤销 / 重做（官网没有）：每块板各一份，每一步记的是改之前板上所有东西的拷贝。
  /// 只在这次打开时有效。
  final _boardUndo = <String, List<_BoardStep>>{};
  final _boardRedo = <String, List<_BoardStep>>{};

  /// 图片区现在显示的是钉图板（官网从生成的图旁边平移过去）。
  bool viewingPins = false;

  /// 对比模式开没开（官网没有），见 [PinActions.comparing]。
  bool _comparing = false;

  /// 对比的参照图：当前钉图板上一张钉图的 id。为空或不在板上了就用最新钉的那张。
  String? compareRefId;
  int _pinSeq = 0;

  /// 显示钉图板的画布的宽 / 高（官网板子的长宽比跟着它变，见 [pinBoardBox]）。
  /// 画布自己量了填进来；还没显示过时为空，按 1680:920。
  double? pinCanvasAspect;

  /// 按住查看原图时，大图换成处理前的那张。
  bool showingOriginal = false;

  void setShowingOriginal(bool on) {
    if (_disposed || showingOriginal == on) return;
    showingOriginal = on;
    notifyListeners();
  }

  // ------------------------------------------------------------ 导演工具页

  /// 导演工具页里的输入图（官网左边那一列，只在这次打开时有效）。
  final List<DirectorInput> directorInputs = [];

  /// 选中的输入图。
  int directorIndex = 0;

  /// 各工具的设置（官网不保存，只记当前选的是哪个工具）。
  final directorParams = DirectorParams();

  /// 图生图的基础图；为空是文生图。
  BaseImage? baseImage;

  /// Vibe 参考：和官网一样 V3 和 V4 / V4.5 各有一组（编码不通用），换模型时跟着换，存在本地。
  /// 精准参考只有一组，只在这次打开时有效（官网也不保存）。
  final Map<String, List<VibeReference>> _vibeGroups = {};
  final List<PreciseReference> preciseRefs = [];

  List<VibeReference> get vibes => _vibeGroupFor(params.model);

  List<VibeReference> _vibeGroupFor(ImageModel m) =>
      _vibeGroups.putIfAbsent(_vibeGroup(m), () => []);

  /// 打开着的 Vibe（官网每张能单独关掉，关掉的不发送也不算钱）。
  List<VibeReference> get enabledVibes => [
    for (final v in vibes)
      if (v.enabled) v,
  ];

  /// 打开着的精准参考。
  List<PreciseReference> get enabledPrecise => [
    for (final r in preciseRefs)
      if (r.enabled) r,
  ];

  static String _vibeGroup(ImageModel m) => switch (m.family) {
    ModelFamily.v3 => 'v3',
    ModelFamily.v5 => 'v5',
    _ => 'v4',
  };

  /// 和官网一样：当前模型不能用这种参考图时，先换成 V4.5（V5 Full 换 V4.5 Full，其他换 V4.5 Curated）。
  void _ensureModel(bool Function(ImageModel m) supports) {
    if (supports(params.model)) return;
    params.switchModel(params.model.referenceFallback, store: settings.modelParams);
    paramsVersion++;
    _scheduleSave();
  }

  final _hashes = Expando<String>();
  Timer? _saveTimer;
  // 防抖计时器触发后就不再 active，但文件可能还在写。flush 也要等这些写入。
  final _pendingSaves = <Future<void>>{};
  bool _disposed = false;

  GenerateAction get action =>
      actionFor(hasImage: baseImage != null, hasMask: baseImage?.hasMask ?? false);

  CostEstimate? get cost {
    var p = params;
    final action = this.action;
    // 聚焦重绘按实际发送的尺寸（区域放大到约 1MP）算，和官网一样。
    final base = baseImage;
    final cells = base == null || action != GenerateAction.infill
        ? null
        : _focusCells(base, p.width, p.height);
    if (cells != null) {
      final (w, h) = focusTargetSize(cells.width * 8, cells.height * 8);
      p = p.copy()
        ..width = w
        ..height = h;
    }
    return _estimate(p, action);
  }

  /// 按当前的参考图（会发送的那些）估算 [p] 的点数。
  CostEstimate? _estimate(GenerationParams p, GenerateAction action) {
    final vibes = _sendVibes(p.model, action);
    return estimateCost(
      p,
      account,
      action: action,
      preciseRefs: _sendPrecise(p.model, action) ? _preciseSent(p.model).length : 0,
      vibes: vibes ? enabledVibes.length : 0,
      uncachedVibes: vibes ? _uncachedVibes(p.wireModel) : 0,
    );
  }

  /// [model] 会发送的精准参考：打开着的，去掉这个模型不支持的服装参考（官网也跳过、不收费）。
  List<PreciseReference> _preciseSent(ImageModel model) =>
      enabledPrecise.where((r) => r.type.availableFor(model)).toList();

  // ---------------------------------------------------------------- 参数

  /// 改参数：刷新界面，稍后保存。
  void update(void Function(GenerationParams p) change) {
    change(params);
    final max = maxImagesFor(params.width, params.height);
    if (params.nSamples > max) params.nSamples = max;
    // 换到没有角色提示词的 V3 时收起位置编辑。
    if (!params.model.hasCharacters) editingPositions = false;
    _changed();
  }

  /// 换模型：照官网换成那个模型上次用的设置（尺寸、步数、引导、采样器、预设这些）。
  void switchModel(ImageModel to) => update((p) => p.switchModel(to, store: settings.modelParams));

  /// 各采样器上次用的噪声调度（官网只记在内存里）。
  final _samplerNoise = <Sampler, NoiseSchedule>{};

  /// 换采样器：照官网换成这个采样器上次用的噪声调度，没用过就用它的默认值。
  void setSampler(Sampler s) => update((p) {
    if (s == p.sampler) return;
    _samplerNoise[p.sampler] = p.noiseSchedule;
    p
      ..sampler = s
      ..noiseSchedule = _samplerNoise[s] ?? s.defaultNoise;
  });

  /// 输入框里打字：只保存，不重建界面。
  void edited() {
    _scheduleSave();
    _scheduleTokenCheck();
  }

  /// 种子改回每次随机（种子框跟着清空）。
  void clearSeed() {
    paramsVersion++;
    update((p) => p.seed = null);
  }

  // ---------------------------------------------------------------- 词元

  /// 改了提示词 50 毫秒后加一：词元条跟着重画（共用上限时别的框的数也会变）。
  final tokenTick = ValueNotifier<int>(0);
  Timer? _tokenTimer;
  String? _tokenKey;
  TokenUsage? _tokenUsage;
  final _tooLong = <String>{};

  /// 各提示词框用了多少词元（照官网，用当前模型的分词器；词表没读好时是粗估）。
  TokenUsage get tokenUsage {
    final p = params;
    final tokenizer = TokenCounter.instance.tokenizer(p.model.tokenizer);
    final chunks = settings.promptChunks;
    final key = jsonEncode([
      p.model.id,
      p.isMedium,
      p.effectiveQuality.name,
      p.effectiveTransparentBackground,
      p.effectiveUcPreset.id,
      p.prompt,
      p.negativePrompt,
      for (final c in p.characters) [c.enabled, c.prompt, c.uc],
      chunks,
      identityHashCode(tokenizer),
    ]);
    if (key != _tokenKey || _tokenUsage == null) {
      _tokenKey = key;
      _tokenUsage = computeTokenUsage(p, chunks, tokenizer: tokenizer);
    }
    return _tokenUsage!;
  }

  void _scheduleTokenCheck() {
    _tokenTimer?.cancel();
    _tokenTimer = Timer(const Duration(milliseconds: 50), _checkTokens);
  }

  /// 官网的两个提示：某个框自己超了上限（会被截掉），V3 的提示词混合超过 6 段。
  void _checkTokens() {
    if (_disposed) return;
    tokenTick.value++;
    final usage = tokenUsage;
    final p = params;
    void check(String key, String name, TokenMeter meter) {
      if (!meter.overflows) {
        _tooLong.remove(key);
      } else if (!usage.estimated && _tooLong.add(key)) {
        _tell(tr.promptTruncated(name, meter.counts.join(' + '), meter.limit));
      }
    }

    check('prompt', p.characters.isEmpty ? tr.prompt : tr.basePrompt, usage.promptMeter);
    if (!p.isMedium) check('negative', tr.negativePrompt, usage.negativeMeter);
    for (var i = 0; i < p.characters.length; i++) {
      check('char$i', tr.characterPrompt(i + 1), usage.characterMeter(i, negative: false));
      check('charUc$i', tr.characterNegativePrompt(i + 1), usage.characterMeter(i, negative: true));
    }
    if (!p.model.hasCharacters) {
      for (final (key, text) in [('prompt', p.prompt), ('negative', p.negativePrompt)]) {
        if (longestRandomOptions(text).split('|').length > 5) {
          _tellOnce('promptMixTooMany-$key', tr.blendLimit);
        }
      }
    }
  }

  /// 改了设置页之外的设置（提示词片段、开关）：刷新并保存。
  void settingsChanged() => _changed();

  /// AI 设置面板的「恢复默认」：步数、引导、采样器这些改回默认值，种子改回随机。
  void resetAiSettings() {
    final d = GenerationParams(model: params.model);
    update(
      (p) => p
        ..steps = d.steps
        ..scale = d.scale
        ..cfgRescale = d.cfgRescale
        ..sampler = d.sampler
        ..noiseSchedule = d.noiseSchedule
        ..varietyPlus = d.varietyPlus
        ..autoSmea = d.autoSmea
        ..smea = d.smea
        ..smeaDyn = d.smeaDyn
        ..decrisper = d.decrisper
        ..legacyUc = d.legacyUc
        ..seed = null,
    );
    paramsVersion++;
  }

  /// 顶栏的「重置」：清空正面和负面提示词、全部角色、图生图的基础图（连同蒙版）、
  /// 当前模型那组 Vibe 和精准参考。返回清掉的东西，撤销时交给 [restoreInputs]；本来就全空时返回空。
  ClearedInputs? clearInputs() {
    final p = params;
    final group = vibes;
    final cleared = ClearedInputs._(
      prompt: p.prompt,
      negativePrompt: p.negativePrompt,
      characters: [...p.characters],
      baseImage: baseImage,
      vibeGroup: _vibeGroup(p.model),
      vibes: [...group],
      preciseRefs: [...preciseRefs],
    );
    if (cleared.isEmpty) return null;
    baseImage = null;
    group.clear();
    preciseRefs.clear();
    editingPositions = false;
    paramsVersion++;
    update((p) {
      p
        ..prompt = ''
        ..negativePrompt = '';
      p.characters.clear();
    });
    _vibesChanged();
    return cleared;
  }

  /// 撤销「重置」：清掉的东西原样放回去。
  void restoreInputs(ClearedInputs c) {
    baseImage = c.baseImage;
    _vibeGroups.putIfAbsent(c.vibeGroup, () => [])
      ..clear()
      ..addAll(c.vibes);
    preciseRefs
      ..clear()
      ..addAll(c.preciseRefs);
    paramsVersion++;
    update((p) {
      p
        ..prompt = c.prompt
        ..negativePrompt = c.negativePrompt;
      p.characters
        ..clear()
        ..addAll(c.characters);
    });
    _vibesChanged();
  }

  /// 官网在大图上摆角色位置：打开时图片区换成位置编辑。
  bool editingPositions = false;

  void setEditingPositions(bool on) {
    if (on && !params.customPositions) params.customPositions = true;
    editingPositions = on && params.characters.isNotEmpty;
    _changed();
  }

  /// 加一个角色。官网在 V4 上会给新角色的负面提示词预填 `lowres, aliasing, `，
  /// 位置按官网的顺序找一个还没人占的地方。
  void addCharacter(CharacterGender gender) => update((p) {
    if (p.characters.length < p.model.maxCharacters) {
      final uc = p.model.family == ModelFamily.v4 ? 'lowres, aliasing, ' : '';
      final (x, y) = freeCharacterSpot(p.characters, freeform: !p.model.snapsPositionsToGrid);
      p.characters.add(CharacterPrompt(gender: gender, uc: uc, x: x, y: y));
    }
  });

  /// 官网的提醒：自定义位置时有角色叠在一起（V5 是离得太近，V4.5 是在同一格），而且没在摆位置。
  bool get charactersOverlap {
    final p = params;
    if (!p.customPositions || editingPositions || !p.model.hasCharacters) return false;
    return overlappingCharacters(p.characters, freeform: !p.model.snapsPositionsToGrid).isNotEmpty;
  }

  void removeCharacter(CharacterPrompt c) => update((p) {
    p.characters.remove(c);
    if (p.characters.isEmpty) editingPositions = false;
  });

  void moveCharacter(CharacterPrompt c, int delta) => update((p) {
    final from = p.characters.indexOf(c);
    final to = from + delta;
    if (from < 0 || to < 0 || to >= p.characters.length) return;
    p.characters
      ..removeAt(from)
      ..insert(to, c);
  });

  /// 复用历史图：参数（不含种子）和/或种子。对应官网的 Ctrl 点击、Shift 点击。
  void reuse(HistoryEntry entry, {bool reuseParams = true, bool reuseSeed = false}) {
    if (reuseParams) {
      final copy = entry.params.copy()..seed = params.seed;
      // 换了模型时先把当前模型的设置存起来，以后换回来还在。
      if (copy.model != params.model) {
        settings.modelParams[params.model.id] = params.modelSettings();
      }
      settings.params = copy;
    }
    if (reuseSeed) params.seed = entry.seed;
    paramsVersion++;
    _changed();
  }

  /// 从图里的字段读 NovelAI 生成参数，没有时返回 null。[switchModel] 见 [readNaiMetadata]。
  ImportedMetadata? readMetadata(
    Map<String, String> fields, {
    bool actual = false,
    bool switchModel = true,
  }) => readNaiMetadata(fields, params, actual: actual, switchModel: switchModel);

  /// 上次导入图片参数时的勾选。
  ImportOptions get importOptions => ImportOptions.fromJson(settings.importOptions);

  /// 官网的「导入元数据」：按勾选的项把图里的参数填进来。返回要提示的话（模式切换了、角色太多）。
  ///
  /// 照官网：勾了「设置」或「Vibe」才换模型；勾了「设置」不改张数；模式（Anime / Furry）
  /// 只要图里认得出就跟着换。官网已经下架的老模型画的图不导入设置和种子。
  List<String> applyImport(ImportedMetadata data, ImportOptions o) {
    settings.importOptions = o.toJson();
    final notices = <String>[];
    final src = data.params;
    final p = params;
    final settingsOn = o.settings && !data.deprecated;
    final vibesOn = o.vibes && data.vibes.isNotEmpty;
    if ((settingsOn || vibesOn) && p.model != src.model) {
      p.switchModel(src.model, store: settings.modelParams);
    }
    final model = p.model;
    // 照官网：清理后，和片段内容一样的部分换回片段引用。
    final chunks = settings.promptChunks;
    String clean(String text) =>
        collapseToChunks(o.clean ? cleanImportedPrompt(text) : text, chunks);

    if (model.hasModeToggle && src.mode != p.mode) {
      p.mode = src.mode;
      notices.add(tr.modeChanged(src.mode.label));
    }
    if (o.prompt) p.prompt = clean(src.prompt);
    if (o.uc) {
      p
        ..negativePrompt = clean(src.negativePrompt)
        ..ucPreset = src.ucPreset;
    }
    if (o.characters && model.hasCharacters) {
      final imported = [
        for (final c in src.characters)
          CharacterPrompt.fromJson(c.toJson())
            ..prompt = clean(c.prompt)
            ..uc = clean(c.uc),
      ];
      final before = o.appendCharacters ? p.characters.length : 0;
      var list = o.appendCharacters ? [...p.characters, ...imported] : imported;
      if (list.length > model.maxCharacters) {
        notices.add(
          tr.importedCharacters(model.maxCharacters, (model.maxCharacters - before).clamp(0, 99)),
        );
        list = list.take(model.maxCharacters).toList();
      }
      p.characters = list;
      editingPositions = false;
    }
    if (o.seed && !data.deprecated && data.seed != null) p.seed = data.seed;
    if (settingsOn) {
      p
        ..width = src.width
        ..height = src.height
        ..steps = src.steps
        ..scale = src.scale
        ..cfgRescale = src.cfgRescale
        ..sampler = src.sampler
        ..noiseSchedule = src.noiseSchedule
        ..varietyPlus = src.varietyPlus
        ..autoSmea = src.autoSmea
        ..smea = src.smea
        ..smeaDyn = src.smeaDyn
        ..decrisper = src.decrisper
        ..quality = src.quality
        ..transparentBackground = src.transparentBackground
        ..customPositions = src.customPositions
        ..strength = src.strength
        ..noise = src.noise;
      if (model.hasEffort) p.effort = src.effort;
    }
    if (vibesOn && model.encodesVibes) {
      final list = _vibeGroupFor(model);
      if (!o.appendVibes) {
        list.clear();
        final normalized = data.vibesNormalized;
        if (normalized != null) p.normalizeReferenceStrength = normalized;
      }
      list.addAll(data.vibes);
      _vibesChanged();
    }
    final max = maxImagesFor(p.width, p.height);
    if (p.nSamples > max) p.nSamples = max;
    paramsVersion++;
    update((_) {});
    return notices;
  }

  // ---------------------------------------------------------------- 基础图

  /// 设基础图，画布尺寸照官网的规则跟着改（[keepCanvasSize] 为 true 时保持原画布尺寸）。读不出来的图返回 false。
  Future<bool> setBaseImage(
    Uint8List bytes, {
    HistoryEntry? source,
    bool keepCanvasSize = false,
  }) async {
    final int width, height;
    try {
      (width, height) = await readImageSize(bytes);
    } catch (_) {
      // 不是图片或者格式不认识。
      error = tr.tryAnotherImage;
      notifyListeners();
      return false;
    }
    if (width <= 0 || height <= 0) return false;
    baseImage = BaseImage(bytes: bytes, width: width, height: height, source: source);
    error = null;
    if (keepCanvasSize) {
      notifyListeners();
      return true;
    }
    // 和官网一样按图的尺寸定画布（比例一样又装得下时不变）。
    final (w, h) = baseImageCanvasSize(width, height, params.width, params.height);
    update((p) {
      p.width = w;
      p.height = h;
    });
    return true;
  }

  /// 官网的「用作基础图」。已经是这张图时什么都不改，蒙版保留。
  Future<bool> useAsBaseImage(HistoryEntry entry) async {
    if (baseImage?.source == entry) return true;
    final Uint8List bytes;
    try {
      bytes = await entry.readBytes();
    } on FileSystemException catch (e) {
      error = tr.readImagePathFailed(e.message, e.path ?? '');
      notifyListeners();
      return false;
    }
    return setBaseImage(bytes, source: entry);
  }

  /// 手机共用一个预览区。明确选用基础图后退出历史、对比和钉图板预览。
  void previewBaseImage() {
    if (baseImage == null) return;
    if (comparing) toggleCompare();
    deselect();
  }

  void removeBaseImage() {
    baseImage = null;
    notifyListeners();
  }

  /// 局部重绘编辑器保存回来的蒙版和聚焦区域。
  void setMask(MaskGrid? mask, {CellRect? focusArea}) {
    final base = baseImage;
    if (base == null) return;
    base
      ..mask = mask == null || mask.isEmpty ? null : mask
      ..focusArea = base.mask == null ? null : focusArea;
    notifyListeners();
  }

  void clearMask() => setMask(null);

  // ---------------------------------------------------------------- 参考图

  /// 加一张 Vibe 参考图。读不出来时返回 false。官网新加的默认强度 0.6，
  /// 信息提取 V4.5 Full 是 0.7、其他是 1。
  Future<bool> addVibeImage(Uint8List bytes) async {
    final v = await vibeFromImage(bytes);
    if (v == null) return false;
    addVibes([v]);
    return true;
  }

  /// 用一张图做一张新 Vibe（还没加进列表）。读不出来时设好错误、返回空。
  Future<VibeReference?> vibeFromImage(Uint8List bytes) async {
    final Uint8List thumb;
    try {
      thumb = await thumbnailPng(bytes);
    } catch (_) {
      error = tr.tryAnotherImage;
      notifyListeners();
      return null;
    }
    error = null;
    return VibeReference(
      image: bytes,
      thumbnail: thumb,
      informationExtracted: params.model == ImageModel.v45Full ? 0.7 : 1,
    );
  }

  /// 加 Vibe。和官网一样，[model]（Vibe 文件里记的模型）不为空时换到那个模型；
  /// 要换到的模型不能用 Vibe 时换成对应的 V4.5。加进那个模型的那一组。
  void addVibes(Iterable<VibeReference> list, {String? model}) {
    final items = list.toList();
    if (items.isEmpty) return;
    final from = ImageModel.byId(model) ?? params.model;
    final target = from.hasVibes ? from : from.referenceFallback;
    if (target != params.model) {
      params.switchModel(target, store: settings.modelParams);
      paramsVersion++;
      _scheduleSave();
    }
    vibes.addAll(items);
    _vibesChanged();
  }

  void removeVibe(VibeReference v) {
    vibes.remove(v);
    _vibesChanged();
  }

  /// 正在单独编码的 Vibe（官网卡片上的「编码」按钮）。
  final Set<VibeReference> encodingVibes = {};

  /// 官网的「编码」按钮：不等生成，现在就把这张 Vibe 按当前模型和信息提取编码（2 点）。
  Future<void> encodeVibeNow(VibeReference v) async {
    if (encodingVibes.contains(v) || v.image == null || !params.model.encodesVibes) return;
    if (!settings.isConnectionSet) {
      error = tr.setConnectionFirst;
      notifyListeners();
      return;
    }
    final model = params.wireModel;
    final revision = _backgroundRevision;
    encodingVibes.add(v);
    notifyListeners();
    final client = clientFactory(settings);
    try {
      await _encodingFor(client, v, model);
      error = null;
    } on NaiException catch (e) {
      error = _taskError(e, revision);
    } finally {
      client.close();
      encodingVibes.remove(v);
      _vibesChanged();
    }
    await refreshAccount();
  }

  /// 这张 Vibe 当前模型和信息提取下的编码：自己身上有就用，其次本地缓存，都没有再找服务器编码。
  Future<String> _encodingFor(NaiClient client, VibeReference v, String model) async {
    final existing = v.encodingFor(model);
    if (existing != null) return existing;
    final image = v.image;
    if (image == null) throw NaiException(tr.missingVibeEncoding(v.name));
    final hash = _hashOf(v);
    var data = await vibeCache?.read(hash, model, v.informationExtracted);
    if (data == null) {
      final Uint8List png;
      try {
        png = await toPng(image);
      } catch (e) {
        throw NaiException(tr.unreadableVibe(v.name, e));
      }
      data = await client.encodeVibe(
        image: png,
        model: model,
        informationExtracted: v.informationExtracted,
      );
      await vibeCache?.write(hash, model, v.informationExtracted, data);
    }
    final encoding = base64Encode(data);
    v.encodings[VibeReference.keyFor(model, v.informationExtracted)] = encoding;
    return encoding;
  }

  /// 官网「导出为编码」：导出的文件只带编码、不带原图。记在设置里。
  bool get exportVibesAsEncodings => settings.exportVibesAsEncodings;

  void setExportVibesAsEncodings(bool on) {
    settings.exportVibesAsEncodings = on;
    _changed();
  }

  /// 导出一张 Vibe（官网卡片上的下载按钮，编码过才能导出）。返回 .naiv4vibe 的内容；没有编码时为空。
  Future<String?> exportVibe(VibeReference v) async {
    final json = await _vibeJson(v);
    return json == null ? null : const JsonEncoder.withIndent('  ').convert(json);
  }

  /// 官网的「导出合集」：打开着的 Vibe 都编码过才能导出。
  Future<String?> exportVibeBundle() async {
    final list = <Map<String, Object?>>[];
    for (final v in enabledVibes) {
      final json = await _vibeJson(v);
      if (json == null) return null;
      list.add(json);
    }
    if (list.isEmpty) return null;
    return const JsonEncoder.withIndent('  ').convert(vibeBundleJson(list));
  }

  Future<Map<String, Object?>?> _vibeJson(VibeReference v) async {
    final model = params.wireModel;
    if (!params.model.encodesVibes || !vibeEncoded(v)) return null;
    // 编码可能只在本地缓存里，先取到身上。
    if (v.encodingFor(model) == null && v.image != null) {
      final data = await vibeCache?.read(_hashOf(v), model, v.informationExtracted);
      if (data == null) return null;
      v.encodings[VibeReference.keyFor(model, v.informationExtracted)] = base64Encode(data);
    }
    return vibeToJson(
      v,
      importInfo: vibeImportInfo(v, model),
      asEncodingFor: exportVibesAsEncodings ? model : null,
    );
  }

  /// 能不能导出合集：打开着的 Vibe 至少一张，而且都编码过。
  bool get canExportVibeBundle =>
      params.model.encodesVibes && enabledVibes.isNotEmpty && enabledVibes.every(vibeEncoded);

  Timer? _vibeSaveTimer;

  /// Vibe 列表或某张的设置变了：刷新界面，稍后存到本地。
  void _vibesChanged() {
    if (_disposed) return;
    notifyListeners();
    if (vibeStore == null) return;
    _vibeSaveTimer?.cancel();
    _vibeSaveTimer = Timer(const Duration(milliseconds: 800), saveVibes);
  }

  Future<void> saveVibes() => _trackSave(_writeVibes());

  Future<void> _writeVibes() async {
    _vibeSaveTimer?.cancel();
    await vibeStore?.save(_vibeGroups);
  }

  /// 加一张精准参考图。读不出来时返回 false。
  Future<bool> addPreciseImage(Uint8List bytes, {String filename = ''}) async {
    try {
      await readImageSize(bytes);
    } catch (_) {
      error = tr.tryAnotherImage;
      notifyListeners();
      return false;
    }
    _ensureModel((m) => m.hasPreciseReference);
    preciseRefs.add(PreciseReference(image: bytes, filename: filename));
    error = null;
    notifyListeners();
    return true;
  }

  /// 官网的「全部打包下载」：精准参考图和 metadata.json 打成 reference_images.zip。
  Uint8List exportPreciseZip() {
    final archive = Archive();
    final used = <String>{};
    final meta = <Map<String, Object?>>[];
    for (final (i, r) in preciseRefs.indexed) {
      var name = r.filename.isEmpty ? 'reference_${i + 1}.png' : r.filename;
      if (used.contains(name)) {
        final dot = name.lastIndexOf('.');
        final stem = dot < 0 ? name : name.substring(0, dot);
        final ext = dot < 0 ? '' : name.substring(dot);
        var n = 1;
        while (used.contains('${stem}_$n$ext')) {
          n++;
        }
        name = '${stem}_$n$ext';
      }
      used.add(name);
      archive.addFile(ArchiveFile.bytes(name, r.image));
      meta.add({
        'filename': name,
        'description': r.type.wireName(sameOutfit: r.sameOutfit),
        'fidelity': r.fidelity,
        'strength': r.strength,
        'information_extracted': 1,
        'enabled': r.enabled,
      });
    }
    archive.addFile(
      ArchiveFile.string('metadata.json', const JsonEncoder.withIndent('  ').convert(meta)),
    );
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  /// 读官网打包下载的精准参考 zip，加到列表后面。出错时返回说明。
  Future<String?> importPreciseZip(Uint8List bytes) async {
    try {
      final archive = ZipDecoder().decodeBytes(bytes);
      final metaFile = archive.findFile('metadata.json');
      if (metaFile == null) return tr.noReferenceMetadata;
      final meta = jsonDecode(utf8.decode(metaFile.content));
      if (meta is! List) return tr.invalidReferenceMetadata;
      final added = <PreciseReference>[];
      for (final item in meta) {
        if (item is! Map || item['filename'] is! String) continue;
        final file = archive.findFile(item['filename'] as String);
        if (file == null) continue;
        final image = Uint8List.fromList(file.content);
        final (type, sameOutfit) = ReferenceType.fromWire(item['description']);
        double number(Object? v, double d) => v is num ? v.toDouble() : d;
        added.add(
          PreciseReference(
            image: image,
            type: type,
            sameOutfit: sameOutfit,
            strength: number(item['strength'], 1),
            fidelity: number(item['fidelity'], 1),
            enabled: item['enabled'] != false,
            filename: item['filename'] as String,
          ),
        );
      }
      if (added.isEmpty) return tr.noReferenceImages;
      _ensureModel((m) => m.hasPreciseReference);
      preciseRefs.addAll(added);
      error = null;
      notifyListeners();
      return null;
    } on Exception catch (e) {
      return tr.referenceImportFailed(e);
    }
  }

  void removePrecise(PreciseReference r) {
    preciseRefs.remove(r);
    notifyListeners();
  }

  /// 直接改了参考图的字段（强度、类型、开关、名字等）之后调用。
  void referencesChanged() => _vibesChanged();

  /// Vibe 这次为什么不会发送；会发送时为空。
  String? get vibeNotice => enabledVibes.isEmpty ? null : _vibeProblem(params.model, action);

  /// 精准参考这次为什么不会发送；会发送时为空。
  String? get preciseNotice =>
      enabledPrecise.isEmpty ? null : _preciseProblem(params.model, action);

  String? _preciseProblem(ImageModel model, GenerateAction action) {
    if (!model.hasPreciseReference) {
      return tr.modelNoPrecise(model.label);
    }
    if (action == GenerateAction.infill && !model.hasPreciseInInpaint) {
      return tr.noPreciseInpaint(model.label);
    }
    return null;
  }

  String? _vibeProblem(ImageModel model, GenerateAction action) {
    if (!model.hasVibes) return tr.v5NoVibe;
    if (action == GenerateAction.infill && model.encodesVibes) {
      return tr.noVibeInpaint(model.label);
    }
    if (_sendPrecise(model, action)) return tr.vibeConflict;
    return null;
  }

  bool _sendVibes(ImageModel model, GenerateAction action) =>
      enabledVibes.isNotEmpty && _vibeProblem(model, action) == null;

  bool _sendPrecise(ImageModel model, GenerateAction action) =>
      enabledPrecise.isNotEmpty && _preciseProblem(model, action) == null;

  String _hashOf(VibeReference v) => _hashes[v] ??= VibeCache.fingerprint(v.image!);

  /// 当前模型和「信息提取」下这张 Vibe 有没有现成的编码（不用再花点数）。
  bool vibeEncoded(VibeReference v) {
    final model = params.wireModel;
    if (v.encodingFor(model) != null) return true;
    if (v.image == null) return false;
    return vibeCache?.hasSync(_hashOf(v), model, v.informationExtracted) ?? false;
  }

  /// 要现编码（收编码费）的 Vibe 张数。
  int _uncachedVibes(String model) {
    var count = 0;
    for (final v in enabledVibes) {
      if (v.encodingFor(model) != null || v.image == null) continue;
      final cache = vibeCache;
      if (cache != null && cache.hasSync(_hashOf(v), model, v.informationExtracted)) continue;
      count++;
    }
    return count;
  }

  // ---------------------------------------------------------------- 历史

  /// 官网输出画布上显示的最近几批（最新的在前），选中的那批不在里面时也加上。
  List<List<HistoryEntry>> recentBatches([int count = 8]) {
    final batches = <List<HistoryEntry>>[];
    final index = <Object, List<HistoryEntry>>{};
    for (final e in history) {
      final list = index[e.batch];
      if (list != null) {
        list.add(e);
      } else if (batches.length < count || (selected != null && selected!.batch == e.batch)) {
        final l = [e];
        index[e.batch] = l;
        batches.add(l);
      }
    }
    return batches;
  }

  /// 选中一张图（在看钉图板时也切回生成的图）。生成中也能点（官网不锁），点了就不再看生成中的那批。
  void select(HistoryEntry entry) {
    selected = entry;
    viewingPins = false;
    followingGeneration = false;
    notifyListeners();
  }

  /// 点历史栏或输出画布上生成中的那批：回去看它。
  void followGeneration() {
    if (!pendingBatch) return;
    followingGeneration = true;
    viewingPins = false;
    notifyListeners();
  }

  /// 官网左上角的返回按钮（我们放程序图标）：取消选中当前的图，在看钉图板时也切回来。
  void deselect() {
    if (selected == null && !viewingPins && !followingGeneration) return;
    selected = null;
    viewingPins = false;
    followingGeneration = false;
    notifyListeners();
  }

  /// 从历史栏拿掉，文件保留。
  void removeFromHistory(HistoryEntry entry) => removeEntries([entry]);

  /// 从历史栏拿掉几张（文件保留）。和官网一样，选中的那张被拿掉时改选它后面的一张。
  void removeEntries(Iterable<HistoryEntry> entries) {
    final gone = entries.toSet();
    if (gone.isEmpty) return;
    final current = selected;
    if (current != null && gone.contains(current)) {
      final i = history.indexOf(current);
      selected =
          history.skip(i + 1).where((e) => !gone.contains(e)).firstOrNull ??
          history.where((e) => !gone.contains(e)).lastOrNull;
    }
    history.removeWhere(gone.contains);
    historySelection.removeAll(gone);
    _unpinGone(gone);
    _saveHistory();
    notifyListeners();
  }

  /// 清空历史栏，文件都保留。
  void clearHistory() {
    _unpinGone(history.toSet());
    history.clear();
    historySelection.clear();
    selected = null;
    _saveHistory();
    notifyListeners();
  }

  /// 历史栏里多选的图（官网 Ctrl+Alt+点击 加减一张，Shift+Alt+点击 选一段）。
  final Set<HistoryEntry> historySelection = {};
  HistoryEntry? _selectionAnchor;

  void toggleHistorySelection(HistoryEntry entry, {bool range = false}) {
    final anchor = _selectionAnchor;
    if (range && anchor != null && history.contains(anchor)) {
      final a = history.indexOf(anchor), b = history.indexOf(entry);
      historySelection.addAll(history.sublist(min(a, b), max(a, b) + 1));
    } else if (!historySelection.remove(entry)) {
      historySelection.add(entry);
    }
    _selectionAnchor = entry;
    notifyListeners();
  }

  void clearHistorySelection() {
    historySelection.clear();
    notifyListeners();
  }

  /// 每加一批新图就加一（历史栏据此滚到最新，锁定滚动时不滚）。
  int historyAdded = 0;

  /// 把几张图打成 zip，和官网一样每个包最多 250 张。返回每个包的内容。
  Future<List<Uint8List>> zipEntries(List<HistoryEntry> entries) async {
    final out = <Uint8List>[];
    final clean = settings.privateExport;
    for (var start = 0; start < entries.length; start += 250) {
      final archive = Archive();
      final names = <String, int>{};
      for (final e in entries.skip(start).take(250)) {
        final Uint8List bytes;
        try {
          final original = await e.readBytes();
          bytes = clean ? await privateImage(original) : original;
        } on FileSystemException {
          continue;
        }
        final ext = imageExtension(bytes);
        var name = clean
            ? 'Esora-image-${start + archive.length + 1}.png'
            : settings.filenameTemplateEnabled
            ? '${downloadName(e)}.$ext'
            : e.file?.uri.pathSegments.last ?? '${downloadName(e)}.$ext';
        final n = names[name] = (names[name] ?? 0) + 1;
        if (n > 1) {
          final dot = name.lastIndexOf('.');
          name = '${name.substring(0, dot)}_$n${name.substring(dot)}';
        }
        archive.addFile(ArchiveFile.bytes(name, bytes));
      }
      out.add(Uint8List.fromList(ZipEncoder().encode(archive)));
    }
    return out;
  }

  void clearError() {
    error = null;
    notifyListeners();
  }

  // ---------------------------------------------------------------- 文件名

  /// 另存为、打包下载时的文件名（不含扩展名）：开了文件名模板时按模板，否则和自动存的图一样。
  String downloadName(HistoryEntry e) =>
      (settings.filenameTemplateEnabled ? _templateName(filenameMeta(e)) : null) ??
      defaultImageName(e.time, isDirectorResult(e.toolId) ? null : e.seed);

  FilenameMeta filenameMeta(HistoryEntry e) => FilenameMeta(
    prompt: e.params.prompt,
    seed: isDirectorResult(e.toolId) ? null : e.seed,
    date: e.time,
    model: e.params.wireModel,
    modelName: _modelName(e.params),
    width: e.width,
    height: e.height,
    index: e.index,
    id: e.file?.uri.pathSegments.last.split('.').first,
    type: _generationType(e.action, e.toolId),
    characters: _metaCharacters(e.params),
  );

  String? _templateName(FilenameMeta meta) {
    final template = settings.filenameTemplate.trim().isEmpty
        ? defaultFilenameTemplate
        : settings.filenameTemplate;
    try {
      final name = renderFilename(template, meta);
      return name.isEmpty ? null : name;
    } on FilenameTemplateError {
      return null;
    }
  }

  static String _modelName(GenerationParams p) =>
      p.isMedium ? '${p.model.label} Medium' : p.model.label;

  static List<({String? name, String prompt})> _metaCharacters(GenerationParams p) => [
    for (final c in p.characters)
      if (c.enabled) (name: null, prompt: c.prompt),
  ];

  /// 官网文件名里的 {type}：局部重绘、增强、变体、放大、图生图、导演工具名；普通生成是空的。
  static String _generationType(GenerateAction action, String? tool) {
    if (tool != null) {
      if (const {'enhanced', 'variations', 'upscale'}.contains(tool) ||
          DirectorTool.values.any((d) => d.id == tool)) {
        return tool;
      }
      return '';
    }
    return switch (action) {
      GenerateAction.infill => 'inpaint',
      GenerateAction.img2img => 'image2image',
      GenerateAction.generate => '',
    };
  }

  // ---------------------------------------------------------------- 生成

  /// 生成前检查，有问题返回说明。
  String? validate() {
    final p = params;
    if (p.width % 64 != 0 || p.height % 64 != 0) return tr.dimensionMultiple;
    if (p.width * p.height > maxPixels) return tr.imagePixelLimit(maxPixels);
    final seed = p.seed;
    if (seed != null && !isValidSeed(seed)) return tr.seedRange(maxSeed);
    if (p.effectiveSampler == Sampler.ddim && ddimBadSteps.contains(p.effectiveSteps)) {
      return tr.ddimBadSteps(p.effectiveSteps);
    }
    if (cost?.tooLong ?? false) return tooLongMessage;
    return _referenceProblem(p, action);
  }

  String? _referenceProblem(GenerationParams p, GenerateAction action) {
    if (_sendVibes(p.model, action)) {
      if (enabledVibes.length > maxVibes) {
        return tr.vibeLimit(maxVibes);
      }
      for (final v in enabledVibes) {
        if (v.image == null && !p.model.encodesVibes) {
          return tr.vibeRequiresSource(v.name, p.model.label);
        }
        if (v.image == null && v.encodingFor(p.wireModel) == null) {
          return tr.vibeEncodingMismatch(
            v.name,
            p.model.label,
            v.informationExtracted.toStringAsFixed(2),
          );
        }
      }
    }
    return null;
  }

  /// 能不能开始一个要连服务器的操作，不能时设好错误。
  bool _ready() {
    if (busy) return false;
    if (!settings.isConnectionSet) {
      error = tr.setConnectionFirst;
      notifyListeners();
      return false;
    }
    return true;
  }

  void _fail(String message) {
    error = message;
    notifyListeners();
  }

  Future<void> generate() async {
    if (!_ready()) return;
    final problem = validate();
    if (problem != null) return _fail(problem);
    final request = _resolvePrompts(_requestParams());
    final seed = request.seed ?? randomSeed();
    // 官网：固定种子、参数和上一次完全一样时不再生成（结果会一模一样）。上一次是随机种子
    // 也算，不然接着复用它的种子，出来的还是同一张。
    final key = _generationKey(request.copy()..seed = seed);
    if (!_isRandom(params) && key == _lastGenerationKey) return _fail(tr.duplicateGeneration);

    final base = baseImage;
    await _run(GenerationTask.generate, (client) async {
      final _PreparedBase? prepared;
      try {
        prepared = base == null ? null : await _prepareBase(base, request.width, request.height);
      } on NaiException {
        rethrow;
      } on MaskTooSmall {
        throw NaiException(tr.paintLargerMask);
      } catch (e) {
        throw NaiException(tr.baseImageFailed(e));
      }
      await _generateImages(
        client,
        request,
        seed: seed,
        prepared: prepared,
        tool: prepared?.requestWidth == null ? null : 'focused-inpaint',
      );
      _lastGenerationKey = key;
    });
  }

  // ---------------------------------------------------------------- 生成批次

  /// 连着跑批次时是第几批（从 1 开始）；不在跑批次时为空。
  int? batchIndex;

  /// 这一轮一共几批。
  int batchTotal = 0;

  /// 只有出图并保存成功才算完成。停止或失败后保留本轮的实际数量。
  int completedBatches = 0;

  /// 批次之间冷却还剩几秒（向上取整，按钮上倒数）；不在冷却时为空。
  int? cooldownLeft;

  /// 点了停止：这一批生成完就不再往下跑。
  bool batchStopping = false;

  bool get runningBatches => batchIndex != null;

  Completer<void>? _batchWake;

  /// 生成按钮：按设置里的批次数连着生成，每批之间冷却（官网没有）。只有一批时就是普通的生成。
  /// 出错（点数不够、并发满了、参数和上次完全一样……）就停下，不再往下跑。
  Future<void> generateBatches() async {
    final total = settings.batchCount;
    if (total <= 1) return generate();
    if (runningBatches || !_ready()) return;
    final cooldown = Duration(milliseconds: (settings.batchCooldown * 1000).round());
    batchTotal = total;
    batchStopping = false;
    completedBatches = 0;
    try {
      for (var i = 1; i <= total; i++) {
        batchIndex = i;
        // 冷却时别的操作（放大、导演工具）照样能用；轮到下一批时它们还没完就等着。
        while (busy && !batchStopping && !_disposed) {
          await _batchSleep(const Duration(milliseconds: 200));
        }
        if (batchStopping || _disposed) break;
        await generate();
        if (error != null || _disposed) break;
        completedBatches = i;
        if (batchStopping || i == total) break;
        await _batchCooldown(cooldown);
      }
    } finally {
      batchIndex = null;
      cooldownLeft = null;
      if (!_disposed) {
        if (batchStopping) _tell(tr.batchesStopped(completedBatches, total));
        batchStopping = false;
        notifyListeners();
      }
    }
  }

  /// 停掉后面的批次：正在生成的这批照常做完，冷却中就马上停。
  void stopBatches() {
    if (!runningBatches || batchStopping) return;
    batchStopping = true;
    _wakeBatches();
    notifyListeners();
  }

  void _wakeBatches() {
    final wake = _batchWake;
    _batchWake = null;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  /// 等一会儿；点了停止或者控制器释放时提前醒。
  Future<void> _batchSleep(Duration d) async {
    final wake = _batchWake = Completer<void>();
    final timer = Timer(d, () {
      if (!wake.isCompleted) wake.complete();
    });
    await wake.future;
    timer.cancel();
  }

  /// 批次之间冷却，按钮上按秒倒数。
  Future<void> _batchCooldown(Duration total) async {
    var left = total;
    while (left > Duration.zero && !batchStopping && !_disposed) {
      cooldownLeft = (left.inMilliseconds / 1000).ceil();
      notifyListeners();
      // 先睡到下一个整秒，倒数的数字跟着变。
      final rest = left.inMilliseconds % 1000;
      final step = rest == 0 ? const Duration(seconds: 1) : Duration(milliseconds: rest);
      await _batchSleep(step);
      left -= step;
    }
    cooldownLeft = null;
  }

  String? _lastGenerationKey;

  /// 种子随机，或者提示词里（连同片段的内容）有随机段，每次生成都会不同。
  bool _isRandom(GenerationParams p) =>
      p.seed == null ||
      [
        p.prompt,
        p.negativePrompt,
        for (final c in p.characters) ...[c.prompt, c.uc],
      ].any((s) => hasRandomizer(expandMacros(s, settings.promptChunks)));

  /// 判断「和上一次完全一样」用的指纹，[p] 里是实际发出的提示词和种子。
  String _generationKey(GenerationParams p) {
    final base = baseImage;
    return jsonEncode({
      'params': p.toJson(),
      'base': base == null
          ? null
          : [identityHashCode(base.bytes), base.mask?.cells.join(), base.focusArea?.toString()],
      'vibes': [
        for (final v in enabledVibes) [identityHashCode(v), v.strength, v.informationExtracted],
      ],
      'precise': [
        for (final r in enabledPrecise)
          [identityHashCode(r), r.type.name, r.strength, r.fidelity, r.sameOutfit],
      ],
    });
  }

  /// 把基础图（和蒙版）处理成 [w] × [h] 画布的请求，照官网的局部重绘做法。
  Future<_PreparedBase> _prepareBase(BaseImage base, int w, int h) async {
    final grid = base.mask;
    if (grid == null || grid.isEmpty) return _PreparedBase(await fitToPng(base.bytes, w, h));
    // 画布尺寸改过的话，蒙版按新尺寸重新分格。
    final mask = grid.resized(w ~/ 8, h ~/ 8);
    final cells = _focusCells(base, w, h);
    if (cells != null) return _prepareFocused(base, mask, cells, w, h);
    final prepared = await prepareInpaintImage(base.bytes, w, h);
    final baseRgba = prepared.canvas;
    final masks = await Isolate.run(() {
      final request = mask.toRgba();
      if (!request.contains(255)) throw MaskTooSmall();
      return (
        request: encodePng(request, w, h),
        coverage: compositeCoverage(request, w, h, base: baseRgba),
      );
    });
    return _PreparedBase(
      prepared.png,
      mask: masks.request,
      backing: LiveBacking(base.image, masks.coverage, (x: 0, y: 0, width: w, height: h)),
      compose: (generated) async {
        final result = await decodeRgba(generated, w, h);
        final chunks = pngTextChunks(generated);
        final coverage = masks.coverage;
        return Isolate.run(
          () => encodeInpaintResult(compositeInpainting(baseRgba, result, coverage), w, h, chunks),
        );
      },
    );
  }

  /// 聚焦重绘的区域，换算成 [w] × [h] 画布的格子（画布尺寸改过时按比例换算）并裁到画布里。
  /// 没涂蒙版、没框区域，或区域和画布不相交（这时按整张重绘）时为空。
  CellRect? _focusCells(BaseImage base, int w, int h) {
    final grid = base.mask, area = base.focusArea;
    if (grid == null || grid.isEmpty || area == null) return null;
    final mw = w ~/ 8, mh = h ~/ 8;
    final sx = mw / grid.width, sy = mh / grid.height;
    final x = (area.x * sx).round(), y = (area.y * sy).round();
    final x0 = max(0, x), y0 = max(0, y);
    final x1 = min(mw, x + max<int>(1, (area.width * sx).round()));
    final y1 = min(mh, y + max<int>(1, (area.height * sy).round()));
    if (x1 <= x0 || y1 <= y0) return null;
    return (x: x0, y: y0, width: x1 - x0, height: y1 - y0);
  }

  /// 聚焦重绘，照官网：画布上框出的区域 [cells]（格子 × 8 像素）按原比例放大到约 1MP 重画，
  /// 结果缩回区域大小，用柔化蒙版贴回画布。
  Future<_PreparedBase> _prepareFocused(
    BaseImage base,
    MaskGrid mask,
    CellRect cells,
    int w,
    int h,
  ) async {
    final crop = (x: cells.x * 8, y: cells.y * 8, width: cells.width * 8, height: cells.height * 8);
    final (tw, th) = focusTargetSize(crop.width, crop.height);
    // 画布坐标换算到原图坐标，直接从原图裁，放大时不多损失一次清晰度。
    final kx = base.width / w, ky = base.height / h;
    final source = Rect.fromLTWH(crop.x * kx, crop.y * ky, crop.width * kx, crop.height * ky);
    final regionMask = mask.crop(cells);
    final prepared = await prepareInpaintImage(
      base.bytes,
      w,
      h,
      focus: (source: source, width: tw, height: th),
    );
    final inputBase = prepared.input, canvasBase = prepared.canvas;
    final masks = await Isolate.run(() {
      final request = regionMask.resized(tw ~/ 8, th ~/ 8).toRgba();
      if (!request.contains(255)) throw MaskTooSmall();
      return (
        request: encodePng(request, tw, th),
        coverage: resizeChannel(
          compositeCoverage(request, tw, th, base: inputBase),
          tw,
          th,
          crop.width,
          crop.height,
        ),
        cropMask: regionMask.toRgba(),
      );
    });
    return _PreparedBase(
      prepared.png,
      mask: masks.request,
      backing: LiveBacking(base.image, masks.coverage, crop),
      requestWidth: tw,
      requestHeight: th,
      compose: (generated) async {
        final patch = await decodeRgba(generated, crop.width, crop.height);
        final chunks = pngTextChunks(generated);
        final coverage = masks.coverage;
        final cropMask = masks.cropMask;
        return Isolate.run(
          () => encodeInpaintResult(
            compositeFocused(
              base: canvasBase,
              width: w,
              crop: crop,
              patch: patch,
              coverage: coverage,
              cropMask: cropMask,
            ),
            w,
            h,
            chunks,
          ),
        );
      },
    );
  }

  /// 生成前展开提示词片段和随机段。历史里存展开后的，和图里的元数据一致。
  /// 和官网一样，引用了不存在的片段、片段互相引用时去掉这些引用并提示。
  GenerationParams _resolvePrompts(GenerationParams p) {
    final chunks = settings.promptChunks;
    final missing = <String>{}, circular = <String>{};
    String resolve(String s) {
      final e = expandMacrosDetailed(s, chunks);
      missing.addAll(e.missing);
      circular.addAll(e.circular);
      return resolveRandomizer(e.text);
    }

    p
      ..prompt = resolve(p.prompt)
      ..negativePrompt = resolve(p.negativePrompt);
    for (final c in p.characters) {
      c
        ..prompt = resolve(c.prompt)
        ..uc = resolve(c.uc);
    }
    _tellChunkProblems(missing, circular);
    return p;
  }

  void _tellChunkProblems(Set<String> missing, Set<String> circular) {
    if (circular.isNotEmpty) _tell(tr.circularChunks(circular.join(tr.listSeparator)));
    if (missing.isNotEmpty) _tell(tr.missingChunks(missing.join(tr.listSeparator)));
  }

  // ---------------------------------------------------------------- 提示词片段

  /// 提示词框里双击的那个引用展开成内容，里面引用的别的片段也一起展开（官网这样）。
  String expandChunkReference(String reference) {
    final e = expandMacrosDetailed(reference, settings.promptChunks);
    _tellChunkProblems(e.missing, e.circular);
    return e.text;
  }

  /// 新建或保存片段。改了名字时，当前提示词和别的片段里对它的引用一起改。
  void saveChunk(PromptChunk chunk, {String? oldLabel}) {
    final list = settings.chunks;
    final i = list.indexWhere((c) => c.id == chunk.id);
    if (i < 0) {
      list.add(chunk);
    } else {
      list[i] = chunk;
    }
    if (oldLabel != null && oldLabel != chunk.label) {
      _rewritePrompts((t) => renameChunkReferences(t, oldLabel, chunk.label));
      for (final c in list) {
        c.expansion = renameChunkReferences(c.expansion, oldLabel, chunk.label);
      }
    }
    settingsChanged();
  }

  /// 删片段。和官网一样，当前提示词里引用它的地方直接换成它的内容。
  void deleteChunk(PromptChunk chunk) {
    settings.chunks.removeWhere((c) => c.id == chunk.id);
    _rewritePrompts((t) => inlineChunkReferences(t, chunk.label, chunk.expansion));
    settingsChanged();
  }

  /// 全部删掉（引用都换成内容）。
  void deleteAllChunks() {
    final chunks = settings.promptChunks;
    _rewritePrompts((t) => expandMacros(t, chunks));
    settings
      ..chunks.clear()
      ..chunkCategories.clear();
    settingsChanged();
  }

  void saveChunkCategory(ChunkCategory category) {
    final list = settings.chunkCategories;
    final i = list.indexWhere((c) => c.id == category.id);
    if (i < 0) {
      list.add(category);
    } else {
      list[i] = category;
    }
    settingsChanged();
  }

  /// 删分类：里面的片段挪到「未分类」（官网也是这样）。
  void deleteChunkCategory(ChunkCategory category) {
    settings.chunkCategories.removeWhere((c) => c.id == category.id);
    for (final c in settings.chunks) {
      if (c.categoryId == category.id) c.categoryId = null;
    }
    settingsChanged();
  }

  /// 把片段挪到 [categoryId]（为空是未分类）里，排在 [before] 前面；[before] 为空时排到最后。
  void moveChunk(PromptChunk chunk, String? categoryId, {PromptChunk? before}) {
    final list = settings.chunks;
    if (identical(chunk, before)) return;
    list.remove(chunk);
    chunk.categoryId = categoryId;
    final at = before == null ? -1 : list.indexOf(before);
    if (at < 0) {
      // 排到这个分类的最后一个后面。
      final last = list.lastIndexWhere((c) => c.categoryId == categoryId);
      list.insert(last + 1, chunk);
    } else {
      list.insert(at, chunk);
    }
    settingsChanged();
  }

  /// 把分类挪到 [before] 前面；[before] 为空时排到最后。
  void moveChunkCategory(ChunkCategory category, ChunkCategory? before) {
    final list = settings.chunkCategories;
    if (identical(category, before)) return;
    list.remove(category);
    final at = before == null ? -1 : list.indexOf(before);
    list.insert(at < 0 ? list.length : at, category);
    settingsChanged();
  }

  void _rewritePrompts(String Function(String text) f) {
    final p = params;
    p
      ..prompt = f(p.prompt)
      ..negativePrompt = f(p.negativePrompt);
    for (final c in p.characters) {
      c
        ..prompt = f(c.prompt)
        ..uc = f(c.uc);
    }
    paramsVersion++;
  }

  /// 预览和保存都按完整画布排版，聚焦重绘只改变发给服务器的尺寸。
  Future<void> _generateImages(
    NaiClient client,
    GenerationParams params, {
    required int seed,
    Uint8List? image,
    _PreparedBase? prepared,
    bool upscaledEnhance = false,
    String? tool,
    HistoryEntry? original,
    HistoryEntry? variationOf,
  }) async {
    final request = prepared?.requestWidth == null
        ? params
        : (params.copy()
            ..width = prepared!.requestWidth!
            ..height = prepared.requestHeight!);
    image ??= prepared?.image;
    final mask = prepared?.mask;
    final action = actionFor(hasImage: image != null, hasMask: mask != null);
    var vibeInputs = const <VibeInput>[];
    var preciseInputs = const <PreciseInput>[];
    final problem = _referenceProblem(request, action);
    if (problem != null) throw NaiException(problem);
    if (_sendPrecise(request.model, action)) {
      // V5 Curated 的重绘借用 V4.5 Curated，参考图也按 V4.5 处理。
      final refModel = action == GenerateAction.infill && request.model == ImageModel.v5Curated
          ? ImageModel.v45Curated
          : request.model;
      preciseInputs = await _preparePrecise(refModel);
    } else if (_sendVibes(request.model, action)) {
      vibeInputs = request.model.encodesVibes
          ? await _prepareVibes(client, request.wireModel)
          : await _rawVibes();
    }
    final stream = settings.streamPreview && request.model.hasStreaming;
    final body = buildGenerateRequest(
      request,
      seed: seed,
      image: image,
      mask: mask,
      vibes: vibeInputs,
      precise: preciseInputs,
      upscaledEnhance: upscaledEnhance,
      enhance: original != null,
      stream: stream,
      straightAlpha: settings.straightAlpha,
    );
    final parameters = body['parameters'] as Map;
    final watch = Stopwatch()..start();
    final (w, h) = upscaledEnhance
        ? maxEnhanceSize(params.width, params.height)
        : (params.width, params.height);
    final batch = LiveBatch(
      w,
      h,
      max(1, (parameters['n_samples'] as num?)?.toInt() ?? 1),
      backing: prepared?.backing,
      variationOf: variationOf,
    );
    if (!_disposed) _beginProgress(batch, stream: stream);
    final finals = <int, Future<Uint8List?>>{};
    NaiException? failed;

    // 每张一到就贴回原图，下一张的步骤不用等合成。
    Future<Uint8List?> finish(int sample, Uint8List bytes) async {
      final compose = prepared?.compose;
      final Uint8List result;
      try {
        result = compose == null ? bytes : await compose(bytes);
      } catch (e) {
        failed ??= NaiException(tr.mergeInpaintFailed(e));
        return null;
      }
      if (!_disposed && sample < batch.frames.length) {
        batch.frames[sample].result = result;
        notifyListeners();
      }
      return result;
    }

    try {
      var fallback = !stream;
      if (stream) {
        final tracker = StreamProgressTracker.fromRequest(body, raw: settings.streamUnprocessed);
        var current = 0;
        try {
          await for (final event in client.generateImageStream(body)) {
            final i = event.sample;
            if (i < 0 || i >= batch.frames.length || finals.containsKey(i)) continue;
            if (event.isFinal) {
              tracker.finished(i);
              finals[i] = finish(i, event.image);
              while (finals.containsKey(current)) {
                current++;
              }
            } else {
              if (!tracker.intermediate(i, event.step)) continue;
              batch.frames[i].step = event.image;
              if (i == current) batch.shown = i;
            }
            if (_disposed) continue;
            final value = tracker.value;
            final shown = generationProgress;
            if (value != null && !(shown is StreamingProgress && shown.value == value)) {
              generationProgress = StreamingProgress(value);
            }
            notifyListeners();
          }
        } on NaiException catch (e) {
          if (finals.isNotEmpty) {
            failed ??= e;
          } else if (const {404, 405, 415, 501}.contains(e.statusCode)) {
            parameters.remove('stream');
            fallback = true;
          } else {
            rethrow;
          }
        }
      }
      if (fallback) {
        _estimateProgress(parameters);
        final images = await client.generateImage(body);
        for (final (i, image) in images.indexed) {
          finals[i] = finish(i, image);
        }
      }
      if (finals.isEmpty) throw NaiException(tr.noImageReturned);
      if (failed == null && !_disposed) {
        _learnGenerationRate(parameters, watch.elapsedMilliseconds);
        _endProgress(done: true);
      }
      final samples = finals.keys.toList()..sort();
      final images = <Uint8List>[];
      final indices = <int>[];
      for (final i in samples) {
        final bytes = await finals[i]!;
        if (bytes == null) continue;
        indices.add(i);
        images.add(bytes);
      }
      if (images.isNotEmpty) {
        await _addResults(
          images,
          params: params,
          seed: seed,
          action: action,
          tool: tool,
          sizeFromImage: upscaledEnhance,
          original: original,
          variationOf: variationOf,
          samples: indices,
        );
      }
      if (failed != null) throw failed!;
    } catch (_) {
      _endProgress(done: false);
      rethrow;
    }
  }

  void _beginProgress(LiveBatch batch, {required bool stream}) {
    live = batch;
    _focusedAtStart = stream || (selected == null && !viewingPins);
    followingGeneration = _focusedAtStart;
    if (_focusedAtStart) viewingPins = false;
    if (!_disposed) notifyListeners();
  }

  /// 非流式：照官网按估计时间走。
  void _estimateProgress(Map parameters) {
    final (steps, width, height) = _progressSize(parameters);
    generationProgress = EstimatingProgress(
      estimateGenerationMs(steps, width, height, settings.msPerStepMegapixel),
    );
    if (!_disposed) notifyListeners();
  }

  /// 出图了就走满，停 400 毫秒再收起来；出错直接收起来。
  void _endProgress({required bool done}) {
    _progressDoneTimer?.cancel();
    _imagesArrived = done;
    if (!done) _clearPending();
    generationProgress = done ? const DoneProgress() : null;
    if (done && !_disposed) {
      _progressDoneTimer = Timer(const Duration(milliseconds: 400), () {
        if (generationProgress is! DoneProgress) return;
        generationProgress = null;
        if (!_disposed) notifyListeners();
      });
    }
    if (!_disposed) notifyListeners();
  }

  /// 照官网记下这次生成用了多久，下次非流式生成估时用。
  void _learnGenerationRate(Map parameters, int elapsedMs) {
    final (steps, width, height) = _progressSize(parameters);
    settings.msPerStepMegapixel = learnGenerationRate(
      steps,
      width,
      height,
      elapsedMs,
      settings.msPerStepMegapixel,
    );
    if (!_disposed) _scheduleSave();
  }

  void _clearPending() {
    live = null;
    followingGeneration = false;
    _focusedAtStart = false;
  }

  static (int, int, int) _progressSize(Map parameters) => (
    (parameters['steps'] as num?)?.toInt() ?? 28,
    (parameters['width'] as num?)?.toInt() ?? 0,
    (parameters['height'] as num?)?.toInt() ?? 0,
  );

  Future<List<PreciseInput>> _preparePrecise(ImageModel model) async {
    final v5 = model.isV5;
    final inputs = <PreciseInput>[];
    for (final r in _preciseSent(model)) {
      final Uint8List png;
      try {
        final (w, h) = await readImageSize(r.image);
        final (tw, th) = preciseReferenceSize(w, h, v5: v5);
        png = await fitReference(r.image, tw, th, cover: v5);
      } catch (e) {
        throw NaiException(tr.preciseProcessingFailed(e));
      }
      inputs.add(
        PreciseInput(
          image: base64Encode(png),
          caption: preciseCaption(r.type, v5: v5, sameOutfit: r.sameOutfit),
          strength: r.strength,
          secondaryStrength: v5 ? 0 : 1 - r.fidelity,
        ),
      );
    }
    return inputs;
  }

  /// V3 的 Vibe 不用编码：和官网一样把原图缩进 448×448（黑边）直接发。
  Future<List<VibeInput>> _rawVibes() async {
    final inputs = <VibeInput>[];
    for (final v in enabledVibes) {
      final Uint8List png;
      try {
        png = await fitReference(v.image!, 448, 448, cover: false);
      } catch (e) {
        throw NaiException(tr.unreadableVibe(v.name, e));
      }
      inputs.add(
        VibeInput(
          encoding: base64Encode(png),
          strength: v.strength,
          informationExtracted: v.informationExtracted,
        ),
      );
    }
    return inputs;
  }

  /// 每张 Vibe 取编码：身上有就用，其次本地缓存，都没有再找服务器编码（2 点一张）。
  Future<List<VibeInput>> _prepareVibes(NaiClient client, String model) async {
    final inputs = <VibeInput>[];
    var encoded = false;
    for (final v in enabledVibes) {
      if (!vibeEncoded(v)) {
        task = GenerationTask.encodeVibe;
        if (!_disposed) notifyListeners();
      }
      final had = v.encodings.length;
      final encoding = await _encodingFor(client, v, model);
      encoded |= v.encodings.length != had;
      inputs.add(
        VibeInput(
          encoding: encoding,
          strength: v.strength,
          informationExtracted: v.informationExtracted,
        ),
      );
    }
    if (task == GenerationTask.encodeVibe) {
      task = GenerationTask.generate;
      if (!_disposed) notifyListeners();
    }
    if (encoded) _vibesChanged();
    return inputs;
  }

  // ---------------------------------------------------------------- 图片工具

  /// 增强能选的倍数（不含 Max，从小到大），照官网：832×1216 和 1216×832 只有 1× 和 1.5×；
  /// 其他尺寸从 1×、1.5×、2× 里挑放大后不超过像素上限、宽高又都是 64 倍数的。
  /// 宽高不是 64 倍数的图一个都没有（只能 Max）。
  List<double> enhanceFactors(HistoryEntry entry) {
    final w = entry.width, h = entry.height;
    if ((w == 832 && h == 1216) || (w == 1216 && h == 832)) return const [1, 1.5];
    return [
      for (final f in const [1.0, 1.5, 2.0])
        if (w * f * h * f <= maxPixels && (w * f) % 64 == 0 && (h * f) % 64 == 0) f,
    ];
  }

  /// 能不能 Max 增强：官网要当前模型是 V5，原图又小于像素上限的八成。
  bool canMaxEnhance(HistoryEntry entry) {
    final area = entry.width * entry.height;
    return params.model.isV5 && area > 0 && area < 0.8 * maxPixels;
  }

  /// 增强的目标尺寸：按 [scale] 放大（向下取整，和官网一样）后对齐 64，不超过上限。
  /// 官网所有生成请求发出前都把宽高取到最近的 64 倍数，所以 832×1216 的 1.5×
  /// 算出 1248×1824、实际发 1280×1856，和这里一样。
  (int, int) enhanceSize(HistoryEntry entry, double scale) =>
      generationSizeFor((entry.width * scale).floor(), (entry.height * scale).floor());

  GenerationParams _enhanceParams(
    HistoryEntry entry, {
    required double strength,
    required double noise,
    required double scale,
  }) {
    final (w, h) = enhanceSize(entry, scale);
    return _requestParams()
      ..width = w
      ..height = h
      ..nSamples = 1
      ..strength = strength
      ..noise = noise;
  }

  CostEstimate? enhanceCost(
    HistoryEntry entry, {
    required double strength,
    double scale = 1,
    bool max = false,
  }) {
    final p = _enhanceParams(entry, strength: strength, noise: 0, scale: max ? 1 : scale);
    // Max 发的是原图尺寸，服务器放大到约 3MP；官网按原图算出的放大尺寸收费。
    if (max && p.model.isV5) {
      final (w, h) = maxEnhanceSize(entry.width, entry.height);
      p
        ..width = w
        ..height = h;
    }
    return _estimate(p, GenerateAction.img2img);
  }

  /// 官网的「增强」：用当前的提示词和设置，把这张图低强度重画一遍。
  /// [scale] 是 1 或 1.5；V5 还能选 [max]（服务器放大到约 3MP）。
  Future<void> enhance(
    HistoryEntry entry, {
    required double strength,
    required double noise,
    double scale = 1,
    bool max = false,
  }) async {
    if (!_ready()) return;
    final useMax = max && params.model.isV5;
    final request = _resolvePrompts(
      _enhanceParams(entry, strength: strength, noise: noise, scale: useMax ? 1 : scale),
    );
    final seed = request.seed ?? randomSeed();
    await _run(GenerationTask.enhance, (client) async {
      final image = await _fitEntry(entry, request.width, request.height);
      await _generateImages(
        client,
        request,
        seed: seed,
        image: image,
        upscaledEnhance: useMax,
        tool: 'enhanced',
        original: entry,
      );
    });
  }

  /// 变体一次出几张：官网是 3 张（小图上限更低时取上限）。
  static int variationCount(int width, int height) => min(3, maxImagesFor(width, height));

  GenerationParams _variationParams(HistoryEntry entry) {
    final (w, h) = generationSizeFor(entry.width, entry.height);
    final p = entry.params.copy()
      ..width = w
      ..height = h
      ..nSamples = variationCount(w, h)
      ..strength = 0.8
      ..noise = 0.1;
    // 官网：原图是 V5 Full 节省档、现在又有精准参考时改用标准档（节省档不能带精准参考）。
    p.highEffortOnly = _sendPrecise(p.model, GenerateAction.img2img);
    return p;
  }

  CostEstimate? variationsCost(HistoryEntry entry) =>
      _estimate(_variationParams(entry), GenerateAction.img2img);

  /// 官网的「变体」：用这张图自己的参数，以它为基础图一次出 3 张相近的，
  /// 带上现在的 Vibe 和精准参考（按这张图的模型能不能用来定）。结果那一批最前面放原图。
  Future<void> variations(HistoryEntry entry) async {
    if (!_ready()) return;
    final request = _variationParams(entry);
    final seed = randomSeed();
    await _run(GenerationTask.variations, (client) async {
      final image = await _fitEntry(entry, request.width, request.height);
      await _generateImages(
        client,
        request,
        seed: seed,
        image: image,
        tool: 'variations',
        variationOf: entry,
      );
    });
  }

  int? upscaleCostFor(HistoryEntry entry) => upscaleCost(entry.width, entry.height);

  /// 官网的「放大」：放大 4 倍，不改画面内容。
  Future<void> upscale(HistoryEntry entry) async {
    if (!_ready()) return;
    if (upscaleCostFor(entry) == null) return _fail(tr.tooLargeToUpscale);
    await _run(GenerationTask.upscale, (client) async {
      final png = await _entryPng(entry);
      final images = await client.upscale(png);
      if (images.isEmpty) throw NaiException(tr.noImageReturned);
      await _addResults(
        images,
        params: entry.params,
        seed: entry.seed,
        action: entry.action,
        tool: 'upscale',
        sizeFromImage: true,
        original: entry,
      );
    });
  }

  Future<Uint8List> _readEntry(HistoryEntry entry) async {
    try {
      return await entry.readBytes();
    } on FileSystemException catch (e) {
      throw NaiException(tr.readImagePathFailed(e.message, e.path ?? ''));
    }
  }

  Future<Uint8List> _entryPng(HistoryEntry entry) async {
    final bytes = await _readEntry(entry);
    try {
      return await toPng(bytes);
    } catch (e) {
      throw NaiException(tr.imageLoadError(e));
    }
  }

  Future<Uint8List> _fitEntry(HistoryEntry entry, int width, int height) async {
    final bytes = await _readEntry(entry);
    try {
      return await fitToPng(bytes, width, height);
    } catch (e) {
      throw NaiException(tr.imageLoadError(e));
    }
  }

  // ---------------------------------------------------------------- 公共流程

  /// 本机修整和联网出图共用画布、批次和历史。开始时就占用任务，清掉上一批的完成进度。
  void _beginTask(GenerationTask current) {
    assert(!busy);
    task = current;
    error = null;
    _progressDoneTimer?.cancel();
    generationProgress = null;
    _imagesArrived = false;
    _clearPending();
    notifyListeners();
  }

  void _finishTask() {
    task = null;
    _clearPending();
    if (!_disposed) notifyListeners();
  }

  /// 联网操作另管连接和余额。
  Future<void> _run(GenerationTask current, Future<void> Function(NaiClient client) body) async {
    final revision = _backgroundRevision;
    _beginTask(current);
    unawaited(save());

    NaiClient? client;
    try {
      client = clientFactory(settings);
      await body(client);
    } on NaiException catch (e) {
      error = _taskError(e, revision);
    } finally {
      client?.close();
      _finishTask();
    }
    unawaited(refreshAccount(recover: revision != _backgroundRevision));
  }

  /// 存图、放进历史栏最前面并选中第一张。
  Future<void> _addResults(
    List<Uint8List> images, {
    required GenerationParams params,
    required int seed,
    GenerateAction action = GenerateAction.generate,
    String? tool,
    bool sizeFromImage = false,
    HistoryEntry? original,
    List<String>? variantIds,
    Map<String, Object?>? toolParams,
    bool? hasParams,
    HistoryEntry? variationOf,
    List<int>? samples,
  }) async {
    final entries = <HistoryEntry>[];
    final batch = live?.id ?? Object();
    // 变体：和官网一样把原图放在这一批最前面。
    if (variationOf != null) {
      entries.add(
        HistoryEntry(
          params: variationOf.params,
          seed: variationOf.seed,
          batchSize: 1,
          action: variationOf.action,
          tool: variationOf.toolId,
          file: variationOf.file,
          bytes: variationOf.bytes,
          width: variationOf.width,
          height: variationOf.height,
          toolParams: variationOf.toolParams,
          hasParams: variationOf.hasParams,
          variationOriginal: true,
          time: variationOf.time,
          batch: batch,
        ),
      );
    }
    final first = entries.length;
    String? saveError;
    for (final (position, bytes) in images.indexed) {
      final i = samples?[position] ?? position;
      final actualSeed = seedFromPng(bytes) ?? seed + i;
      int? w, h;
      if (sizeFromImage) {
        try {
          (w, h) = await readImageSize(bytes);
        } catch (_) {
          // 读不出尺寸就按参数里的算。
        }
      }
      final time = DateTime.now();
      final fileSeed = isDirectorResult(tool) ? null : actualSeed;
      String? name;
      if (settings.filenameTemplateEnabled) {
        name = _templateName(
          FilenameMeta(
            prompt: params.prompt,
            seed: fileSeed,
            date: time,
            model: params.wireModel,
            modelName: _modelName(params),
            width: w ?? params.width,
            height: h ?? params.height,
            index: i,
            type: _generationType(action, tool),
            characters: _metaCharacters(params),
          ),
        );
      }
      File? file;
      try {
        file = await imageStore.save(bytes, seed: fileSeed, time: time, name: name);
      } on FileSystemException catch (e) {
        saveError ??= tr.saveGeneratedFailed(e.message, e.path ?? '');
      }
      entries.add(
        HistoryEntry(
          params: params,
          seed: actualSeed,
          batchSize: images.length,
          action: action,
          tool: tool,
          file: file,
          bytes: file == null ? bytes : null,
          width: w,
          height: h,
          original: original,
          variant: variantIds != null && i < variantIds.length ? variantIds[i] : null,
          toolParams: toolParams,
          hasParams: hasParams,
          index: first + i,
          time: time,
          batch: batch,
        ),
      );
    }
    if (variantIds != null && entries.length > 1) {
      for (final e in entries) {
        e.variants = entries;
      }
    }
    history.insertAll(0, entries);
    historyAdded++;
    _imagesArrived = true;
    // 官网：一开始就切过去的（流式）出完不再抢焦点，生成中点了别的图就停在那张；
    // 没切过去的（非流式、放大、导演工具）出完切到新图，在看钉图板时也切回来。
    if (!_focusedAtStart || followingGeneration) {
      selected = entries[first];
      viewingPins = false;
    }
    _clearPending();
    _saveHistory();
    if (saveError != null) error = saveError;
  }

  final _tagCache = <String, List<TagSuggestion>>{};
  final _tagPending = <String, Future<List<TagSuggestion>>>{};

  /// 查标签建议一直用同一个连接：新建连接要重新握手，经过中转常常要五六秒，
  /// 连接还在时一次只要零点几秒到一两秒。
  NaiClient? _tagClient;
  String? _tagClientKey;

  /// 正在路上的那个请求，和它回来之后要接着查的最新一次输入（中间打的字直接跳过）。
  bool _tagBusy = false;
  Completer<List<TagSuggestion>>? _tagWaiting;
  (String, String)? _tagWaitingQuery;
  DateTime? _lastTagRequest;

  NaiClient _suggestClient() {
    final key =
        '${settings.baseUrl}|${settings.apiKey}|${settings.proxyMode.name}|${settings.proxyAddress}';
    if (_tagClient == null || _tagClientKey != key) {
      _tagClient?.close();
      _tagClient = clientFactory(settings);
      _tagClientKey = key;
    }
    return _tagClient!;
  }

  /// 输入提示词时的标签建议。查不到（没连接、网络问题）时返回空列表。
  /// 同一时间只发一个请求；前一个还没回来时只留最新的输入，被顶掉的那次直接返回空列表。
  Future<List<TagSuggestion>> suggestTags(String query) => _tags(params.model.id, query);

  Future<List<TagSuggestion>> _tags(String model, String query) {
    final key = '$model|$query';
    final cached = _tagCache[key];
    if (cached != null) return Future.value(cached);
    if (_disposed || !settings.isConnectionSet) return Future.value(const []);
    final pending = _tagPending[key];
    if (pending != null) return pending;
    if (_tagBusy) {
      _tagWaiting?.complete(const []);
      final waiting = Completer<List<TagSuggestion>>();
      _tagWaiting = waiting;
      _tagWaitingQuery = (model, query);
      return waiting.future;
    }
    _tagBusy = true;
    _lastTagRequest = DateTime.now();
    return _tagPending[key] = () async {
      try {
        final tags = await _suggestClient().suggestTags(model: model, prompt: query);
        if (_tagCache.length > 500) _tagCache.clear();
        return _tagCache[key] = tags;
      } on Object {
        return const <TagSuggestion>[];
      } finally {
        _tagPending.remove(key);
        _tagBusy = false;
        final next = _tagWaiting;
        final nextQuery = _tagWaitingQuery;
        _tagWaiting = null;
        _tagWaitingQuery = null;
        if (next != null && nextQuery != null) next.complete(_tags(nextQuery.$1, nextQuery.$2));
      }
    }();
  }

  /// 预先把查标签的连接建好（顺便查一个常用词），打字时第一次补全就不用等握手。
  /// 最近刚查过就不再发。
  void warmUpTags() {
    if (!settings.tagSuggestions || !settings.isConnectionSet || _tagBusy) return;
    final last = _lastTagRequest;
    if (last != null && DateTime.now().difference(last) < const Duration(seconds: 90)) return;
    final model = params.model.id;
    for (final word in const ['girl', 'hair', 'eyes', 'dress', 'smile', 'outdoors']) {
      if (!_tagCache.containsKey('$model|$word')) {
        unawaited(_tags(model, word));
        return;
      }
    }
  }

  /// 不联网，先从查过的结果里挑：找最长的、是 [query] 开头一段的那次查询，留下还对得上的标签。
  List<TagSuggestion> cachedTags(String query) {
    final model = params.model.id;
    final q = query.toLowerCase();
    for (var n = q.length; n >= 2; n--) {
      final hit = _tagCache['$model|${query.substring(0, n)}'];
      if (hit == null) continue;
      final matches = filterTags(hit, q);
      if (matches.isNotEmpty) return matches;
    }
    return const [];
  }

  /// 查余额。查不到不影响生成，只是不显示点数。
  Future<void> refreshAccount({bool recover = false}) async {
    final revision = ++_accountRevision;
    AccountInfo? info;
    var rejected = false;
    if ((_background && !runningBatches) || _disposed) return;
    if (settings.isConnectionSet) {
      NaiClient? client;
      try {
        client = clientFactory(settings);
        info = await client.account();
      } on NaiException catch (e) {
        rejected = e.statusCode == 401 || e.statusCode == 403;
        // 回到前台时网络可能还在恢复，只重试一次只读的账户查询。
        if (recover && e.interrupted) {
          await Future<void>.delayed(const Duration(seconds: 1));
          if (!_disposed && revision == _accountRevision) await refreshAccount();
          return;
        }
      } finally {
        client?.close();
      }
    }
    if (_disposed || revision != _accountRevision) return;
    account = info;
    keyRejected = rejected;
    notifyListeners();
  }

  Future<void> _trackSave(Future<void> write) {
    _pendingSaves.add(write);
    return write.whenComplete(() {
      _pendingSaves.remove(write);
    });
  }

  Future<void> save() => _trackSave(_writeSettings());

  Future<void> _writeSettings() async {
    _saveTimer?.cancel();
    try {
      await settingsStore.save(settings);
    } on FileSystemException {
      // 存不上只影响下次打开时的默认值。
    }
  }

  void _changed() {
    if (_disposed) return;
    notifyListeners();
    _scheduleSave();
    _scheduleTokenCheck();
  }

  /// 每次刷新界面前同步档位锁：有精准参考图时只能用标准档。
  /// 官网第一次因此从节省档换成标准档时会提示一次。
  /// 选中的图换了也在这里记下来，重开程序后还选它。
  @override
  void notifyListeners() {
    final path = selected?.file?.path;
    if (path != settings.selectedImage && !_disposed) {
      settings.selectedImage = path;
      _scheduleSave();
    }
    params.highEffortOnly = preciseRefs.isNotEmpty;
    if (params.model.hasEffort && params.effort == Effort.medium && params.highEffortOnly) {
      _tellOnce('preciseHighEffort', tr.preciseRequiresStandard);
    }
    super.notifyListeners();
  }

  /// 发请求用的参数：有精准参考图时档位换成标准（官网也是这样），历史里记的也是标准。
  GenerationParams _requestParams() {
    final p = params.copy();
    if (preciseRefs.isNotEmpty) p.effort = Effort.high;
    return p;
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), save);
  }

  /// 关程序前：还没存的设置、Vibe、钉图板马上存，正在写的文件等它写完。
  Future<void> flush() async {
    await Future.wait([
      ..._pendingSaves,
      if (_saveTimer?.isActive ?? false) save(),
      if (_vibeSaveTimer?.isActive ?? false) saveVibes(),
      if (_boardSaveTimer?.isActive ?? false) _saveBoards(),
    ]);
    await historyStore?.flush();
  }

  @override
  void dispose() {
    _disposed = true;
    _clearPending();
    if (_saveTimer?.isActive ?? false) save();
    _saveTimer?.cancel();
    _tokenTimer?.cancel();
    _progressDoneTimer?.cancel();
    tokenTick.dispose();
    if (_vibeSaveTimer?.isActive ?? false) saveVibes();
    if (_boardSaveTimer?.isActive ?? false) _saveBoards();
    _messages.close();
    _tagWaiting?.complete(const []);
    _tagWaiting = null;
    _tagClient?.close();
    _wakeBatches();
    super.dispose();
  }
}

/// 留下和正在输入的 [query] 对得上的标签：标签本身或其中某个词以它开头。
List<TagSuggestion> filterTags(List<TagSuggestion> tags, String query) {
  final q = query.trim().toLowerCase().replaceAll('_', ' ');
  if (q.isEmpty) return tags;
  return [
    for (final t in tags)
      if (_tagMatches(t.tag.toLowerCase().replaceAll('_', ' '), q)) t,
  ];
}

bool _tagMatches(String tag, String q) => tag.startsWith(q) || tag.contains(' $q');

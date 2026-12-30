part of 'generate_controller.dart';

/// 导演工具页左边的一张输入图。
class DirectorInput {
  DirectorInput({
    required this.bytes,
    required this.width,
    required this.height,
    required this.name,
    this.source,
  });

  final Uint8List bytes;
  final int width;
  final int height;

  /// 文件名（不带扩展名），结果的文件名跟着它。
  final String name;

  /// 从历史栏哪张图来的；上传、粘贴的为空。
  final HistoryEntry? source;

  late final ImageProvider image = MemoryImage(bytes);
}

/// 各工具的设置，默认值照官网。
class DirectorParams {
  String colorizePrompt = '';
  int colorizeDefry = 0;
  Emotion emotion = Emotion.neutral;
  String emotionPrompt = '';
  int emotionDefry = 0;
  PixelSnapPalette palette = PixelSnapPalette.auto;
  int colors = 64;
  bool avoidOverRefining = false;
  bool upscale = false;

  Map<String, Object?> toJson(DirectorTool tool) => switch (tool) {
    DirectorTool.colorize => {'prompt': colorizePrompt, 'defry': colorizeDefry},
    DirectorTool.emotion => {
      'emotion': emotion.name,
      'prompt': emotionPrompt,
      'defry': emotionDefry,
    },
    DirectorTool.pixelSnap => {
      'paletteMode': palette.name,
      'colors': colors,
      'avoidOverRefining': avoidOverRefining,
      'upscale': upscale,
    },
    _ => const {},
  };

  /// 官网 Ctrl+点击历史里的工具结果：把当时的设置填回来。
  void apply(DirectorTool tool, Map<String, Object?> json) {
    int level(Object? v) => v is int ? v.clamp(0, 5) : 0;
    switch (tool) {
      case DirectorTool.colorize:
        colorizePrompt = json['prompt'] as String? ?? '';
        colorizeDefry = level(json['defry']);
      case DirectorTool.emotion:
        emotion = Emotion.values.firstWhere(
          (e) => e.name == json['emotion'],
          orElse: () => Emotion.neutral,
        );
        emotionPrompt = json['prompt'] as String? ?? '';
        emotionDefry = level(json['defry']);
      case DirectorTool.pixelSnap:
        palette = PixelSnapPalette.values.firstWhere(
          (p) => p.name == json['paletteMode'],
          orElse: () => PixelSnapPalette.auto,
        );
        final n = json['colors'];
        colors = n is int ? (n ~/ 16 * 16).clamp(16, 256) : 64;
        avoidOverRefining = json['avoidOverRefining'] == true;
        upscale = json['upscale'] == true;
      default:
    }
  }
}

/// 导演工具页的操作。
extension DirectorActions on GenerateController {
  DirectorTool get directorTool => DirectorTool.values.firstWhere(
    (t) => t.id == settings.directorTool,
    orElse: () => DirectorTool.removeBackground,
  );

  void setDirectorTool(DirectorTool tool) {
    if (settings.directorTool == tool.id) return;
    settings.directorTool = tool.id;
    _scheduleSave();
    notifyListeners();
  }

  /// 改了工具设置后刷新界面。
  void directorParamsChanged() => notifyListeners();

  DirectorInput? get directorInput => directorInputs.isEmpty
      ? null
      : directorInputs[directorIndex.clamp(0, directorInputs.length - 1)];

  /// 加一张输入图到最前面并选中它（官网上传、粘贴、从生成页送过来都是这样）。
  Future<bool> addDirectorInput(
    Uint8List bytes, {
    required String name,
    HistoryEntry? source,
  }) async {
    final int w, h;
    try {
      (w, h) = await readImageSize(bytes);
    } catch (_) {
      _tell(tr.cannotReadImage);
      return false;
    }
    final dot = name.lastIndexOf('.');
    directorInputs.insert(
      0,
      DirectorInput(
        bytes: bytes,
        width: w,
        height: h,
        name: dot > 0 ? name.substring(0, dot) : name,
        source: source,
      ),
    );
    directorIndex = 0;
    notifyListeners();
    return true;
  }

  /// 生成页图片工具栏的「导演工具」：把这张图放进输入列表（打开页面由界面负责）。
  Future<bool> sendToDirector(HistoryEntry entry) async {
    final Uint8List bytes;
    try {
      bytes = await _readEntry(entry);
    } on NaiException catch (e) {
      _fail(e.message);
      return false;
    }
    final name = entry.file?.uri.pathSegments.last ?? 'esora_${entry.seed}';
    return addDirectorInput(bytes, name: name, source: entry);
  }

  /// 图库送来的图。输入列表里已经有一样的（从图库或历史栏送过），选中那张，不再加一份。
  Future<bool> sendFileToDirector(Uint8List bytes, {required String path}) async {
    final index = directorInputs.indexWhere((input) => listEquals(input.bytes, bytes));
    if (index >= 0) {
      selectDirectorInput(index);
      return true;
    }
    final file = File(path);
    HistoryEntry? source;
    for (final e in history) {
      if (e.file?.path == path) source = e;
    }
    return addDirectorInput(bytes, name: file.uri.pathSegments.last, source: source);
  }

  void selectDirectorInput(int index) {
    if (index < 0 || index >= directorInputs.length || index == directorIndex) return;
    directorIndex = index;
    notifyListeners();
  }

  /// 删掉一张输入图；删的是选中的那张时改选前一张（和官网一样）。
  void removeDirectorInput(int index) {
    if (index < 0 || index >= directorInputs.length) return;
    directorInputs.removeAt(index);
    if (index < directorIndex || (index == directorIndex && directorIndex > 0)) directorIndex--;
    directorIndex = directorInputs.isEmpty ? 0 : directorIndex.clamp(0, directorInputs.length - 1);
    notifyListeners();
  }

  /// 「转换」按钮上的点数；没有输入图时为空。像素修整在本机算，不花点数。
  int? directorCost(DirectorTool tool) {
    final input = directorInput;
    if (input == null) return null;
    if (!tool.remote) return 0;
    return augmentCost(
      input.width,
      input.height,
      backgroundRemoval: tool == DirectorTool.removeBackground,
      account: account,
    );
  }

  /// 输入图旁边「放大」按钮的点数；太大不能放大时为空。官网导演工具里只能放大 1MP 以内的图
  /// （大了显示「无效」），生成页的放大是 3MP 以内。
  int? get directorUpscaleCost {
    final input = directorInput;
    if (input == null || input.width * input.height > 1048576) return null;
    return upscaleCost(input.width, input.height);
  }

  bool get directorRunning => hasTransfers || pixelSnapping;

  /// 用当前工具处理选中的输入图，结果放进历史栏最前面并选中（官网也是）。
  Future<void> runDirectorTool() async {
    final input = directorInput;
    if (input == null || directorRunning) return;
    final tool = directorTool;
    if (tool == DirectorTool.pixelSnap) return _runPixelSnap(input);
    if (!_ready()) return;
    final p = directorParams;
    await _run(GenerationTask.director, (client) async {
      final (w, h) = augmentRequestSize(input.width, input.height);
      final Uint8List png;
      try {
        png = await fitToPng(input.bytes, w, h);
      } catch (e) {
        throw NaiException(tr.imageLoadError(e));
      }
      final images = await client.augmentImage(
        image: png,
        width: w,
        height: h,
        reqType: tool.id,
        prompt: switch (tool) {
          DirectorTool.colorize => p.colorizePrompt.trim(),
          DirectorTool.emotion => '${p.emotion.name};;${p.emotionPrompt.trim()}',
          _ => null,
        },
        defry: switch (tool) {
          DirectorTool.colorize => p.colorizeDefry,
          DirectorTool.emotion => p.emotionDefry,
          _ => null,
        },
      );
      if (images.isEmpty) throw NaiException(tr.noImageReturned);
      await _addDirectorResults(images, input, tool);
    });
  }

  /// 输入图左下角的「放大」：放大 4 倍，结果进历史栏。
  Future<void> upscaleDirectorInput() async {
    final input = directorInput;
    if (input == null || directorRunning || !_ready()) return;
    if (directorUpscaleCost == null) return _fail(tr.directorUpscaleLimit);
    await _run(GenerationTask.upscale, (client) async {
      final Uint8List png;
      try {
        png = await toPng(input.bytes);
      } catch (e) {
        throw NaiException(tr.imageLoadError(e));
      }
      final images = await client.upscale(png);
      if (images.isEmpty) throw NaiException(tr.noImageReturned);
      await _addDirectorResults(images, input, null);
    });
  }

  Future<void> _addDirectorResults(
    List<Uint8List> images,
    DirectorInput input,
    DirectorTool? tool, {
    Map<String, Object?>? toolParams,
  }) {
    final source = input.source;
    return _addResults(
      images,
      params: source?.params ?? params.copy(),
      seed: source?.seed ?? 0,
      action: source?.action ?? GenerateAction.generate,
      tool: tool?.id ?? 'upscale',
      original: source,
      sizeFromImage: true,
      variantIds: tool?.variantIds,
      // 放大外面拖进来的图时，上面的参数只是编辑框里现有的，和图没关系。
      hasParams: source?.hasParams ?? false,
      toolParams:
          toolParams ?? (tool == null ? null : {'tool': tool.id, ...directorParams.toJson(tool)}),
    );
  }

  /// 像素修整：在后台算，不连服务器。
  Future<void> _runPixelSnap(DirectorInput input) async {
    final p = directorParams;
    final options = PixelSnapOptions(
      palette: p.palette,
      colors: p.colors,
      avoidOverRefining: p.avoidOverRefining,
    );
    final upscale = p.upscale;
    final toolParams = {'tool': DirectorTool.pixelSnap.id, ...p.toJson(DirectorTool.pixelSnap)};
    pixelSnapping = true;
    error = null;
    notifyListeners();
    try {
      final rgba = await decodeStraightRgba(input.bytes);
      final result = await Isolate.run(() => pixelSnap(rgba.$1, rgba.$2, rgba.$3, options));
      final factor = upscale ? pixelSnapUpscaleFactor(input.width, input.height, result) : 1;
      final png = await encodePixelArt(result, factor);
      await _addDirectorResults([png], input, DirectorTool.pixelSnap, toolParams: toolParams);
    } on PixelSnapException catch (e) {
      error = e.message;
    } catch (e) {
      error = tr.pixelSnapFailed(e);
    } finally {
      pixelSnapping = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// 输出图右下角的「←」：把结果当成新的输入图。
  Future<void> useResultAsInput(HistoryEntry entry) async {
    final Uint8List bytes;
    try {
      bytes = await _readEntry(entry);
    } on NaiException catch (e) {
      _fail(e.message);
      return;
    }
    await addDirectorInput(
      bytes,
      name: entry.file?.uri.pathSegments.last ?? 'esora_${entry.seed}',
      source: entry,
    );
  }

  /// 导演工具页里 Ctrl+点击历史：是工具结果就把当时的工具和设置填回来；不是就提示。
  bool copyToolSettings(HistoryEntry entry) {
    final json = entry.toolParams;
    final tool = entry.reusableTool;
    if (json == null || tool == null) {
      _tell(tr.noDirectorSettings);
      return false;
    }
    directorParams.apply(tool, json);
    settings.directorTool = tool.id;
    _scheduleSave();
    notifyListeners();
    _tell(tr.directorSettingsReused(tool.label));
    return true;
  }
}

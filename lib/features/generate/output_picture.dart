import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../../core/local_image.dart';
import '../../core/settings.dart';
import 'generate_controller.dart';

/// 每个位置从预览到入库共用一个组件。中间步骤不进图片缓存。
class OutputPicture extends StatefulWidget {
  const OutputPicture({
    super.key,
    required this.settings,
    required this.entry,
    this.live,
    this.sample,
    this.placeholder,
    this.thumbnail,
    this.quality = FilterQuality.medium,
    required this.errorBuilder,
  });

  final AppSettings settings;
  final HistoryEntry? entry;
  final LiveBatch? live;
  final int? sample;
  final Widget Function()? placeholder;

  /// 快速翻页时只解缩略图，轮到这页时换回原图。
  final ImageProvider? thumbnail;
  final FilterQuality quality;
  final ImageErrorWidgetBuilder errorBuilder;

  LiveFrame? get frame => live?.frames[sample ?? live!.shown];

  @override
  State<OutputPicture> createState() => _OutputPictureState();
}

class _OutputPictureState extends State<OutputPicture> with SingleTickerProviderStateMixin {
  AnimationController? _animation;
  AnimationController get _fade => _animation ??= AnimationController(
    vsync: this,
    animationBehavior: AnimationBehavior.preserve,
  );
  ui.Image? _step, _mask, _still;
  LiveBacking? _backing;
  Uint8List? _requested;
  bool _decoding = false, _ready = false;
  Uint8List? _temporary;
  bool _saved = false, _stillReady = false;
  bool _thumbReady = false;
  int? _sample;

  @override
  void initState() {
    super.initState();
    _update();
  }

  @override
  void didUpdateWidget(OutputPicture oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update(oldWidget.live);
  }

  void _update([LiveBatch? previous]) {
    final batch = widget.live;
    final sample = batch == null ? null : widget.sample ?? batch.shown;
    if (sample != null && _sample != sample) {
      if (_ready) {
        _release(_step);
        _step = null;
        _animation?.reset();
      }
      _sample = sample;
      _ready = false;
      if (batch?.backing case final backing? when _backing == null) {
        _backing = backing;
        _loadMask(backing);
      }
    }
    final frame = widget.frame;
    // 一帧内保存完，甚至下一批也开始了，上一批仍能拿到刚返回的成图。
    final saved = widget.entry;
    final completed = previous != null && previous.id == saved?.batch
        ? previous.frames[saved!.index - previous.firstIndex].result
        : null;
    final bytes =
        frame?.result ??
        completed ??
        (batch != null && widget.sample == null && batch.backing == null && batch.shown > 0
            ? batch.frames[batch.shown - 1].result
            : null);
    if (!_saved && bytes != null && _temporary != bytes) {
      _temporary = bytes;
      _stillReady = false;
      _loadStill(bytes);
    }
    final next = frame?.step;
    if (!_ready && next != null && _requested != next && frame?.result == null) {
      _requested = next;
      if (!_decoding) _decode();
    }
  }

  Future<ui.Image> _decodeBytes(Uint8List bytes) => Platform.isWindows
      ? LocalImageProvider(bytes: bytes).decodeImage()
      : decodeImageFromList(bytes);

  Future<void> _loadStill(Uint8List bytes) async {
    final ui.Image image;
    try {
      image = await _decodeBytes(bytes);
    } catch (_) {
      // 文件加载时再由历史图的错误提示处理。
      return;
    }
    if (!mounted || _temporary != bytes) {
      image.dispose();
      return;
    }
    _release(_still);
    _stillReady = true;
    setState(() => _still = image);
  }

  // 同时只解一张，排队的只留最新一步。旧图一直画到替换它的图可用。
  Future<void> _decode() async {
    _decoding = true;
    while (mounted && !_ready && _requested != null) {
      final bytes = _requested!;
      ui.Image? image;
      try {
        image = await _decodeBytes(bytes);
      } catch (_) {
        // 坏掉的预览不影响后续步骤和成图。
      }
      if (!mounted || _ready) {
        image?.dispose();
        break;
      }
      if (image != null) {
        _release(_step);
        setState(() => _step = image);
      }
      if (bytes == _requested) break;
    }
    _decoding = false;
  }

  void _loadMask(LiveBacking backing) {
    final area = backing.area;
    final pixels = Uint8List(backing.coverage.length * 4);
    for (var i = 0; i < backing.coverage.length; i++) {
      pixels[i * 4 + 3] = backing.coverage[i];
    }
    ui.decodeImageFromPixels(pixels, area.width, area.height, ui.PixelFormat.rgba8888, (mask) {
      if (mounted && _backing == backing) {
        setState(() => _mask = mask);
      } else {
        mask.dispose();
      }
    });
  }

  Future<void> _reveal(bool reduced) async {
    if (!mounted || _ready) return;
    _ready = true;
    _requested = null;
    if (_step != null) {
      _fade.duration = Duration(milliseconds: reduced ? 200 : 700);
      await _fade.forward();
    }
    if (!mounted) return;
    _release(_step);
    _release(_mask);
    if (_step != null) setState(() => _step = null);
    _mask = null;
    _backing = null;
  }

  void _release(ui.Image? image) {
    if (image != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => image.dispose());
    }
  }

  @override
  void dispose() {
    _animation?.dispose();
    _step?.dispose();
    _mask?.dispose();
    _still?.dispose();
    super.dispose();
  }

  Widget _overlay(ui.Image step) {
    Widget body = RawImage(image: step, fit: BoxFit.fill, filterQuality: widget.quality);
    if (!widget.settings.streamUnprocessed) {
      body = ClipRect(
        child: ImageFiltered(
          imageFilter: ui.ImageFilter.blur(sigmaX: 5, sigmaY: 5, tileMode: TileMode.clamp),
          child: body,
        ),
      );
    }
    final backing = _backing;
    if (backing != null) {
      final mask = _mask;
      if (mask == null) return const SizedBox.shrink();
      final area = backing.area;
      final width = widget.live?.width ?? widget.entry!.width;
      final height = widget.live?.height ?? widget.entry!.height;
      body = FractionallySizedBox(
        widthFactor: area.width / width,
        heightFactor: area.height / height,
        alignment: FractionalOffset(
          width == area.width ? 0 : area.x / (width - area.width),
          height == area.height ? 0 : area.y / (height - area.height),
        ),
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => ui.ImageShader(
            mask,
            TileMode.clamp,
            TileMode.clamp,
            Matrix4.diagonal3Values(rect.width / mask.width, rect.height / mask.height, 1).storage,
          ),
          child: body,
        ),
      );
    }
    return AnimatedBuilder(
      animation: _fade,
      builder: (_, child) => Opacity(
        opacity: _fade.duration?.inMilliseconds == 200
            ? (_fade.isCompleted ? 0 : 1)
            : 1 - const Interval(2 / 7, 1).transform(_fade.value),
        child: child,
      ),
      child: body,
    );
  }

  Widget _under(bool reduced) {
    final entry = widget.entry;
    final still = _still;
    final source = _backing?.source;
    Widget? fallback() => _still != null
        ? RawImage(image: _still, fit: BoxFit.fill, filterQuality: widget.quality)
        : source == null
        ? null
        : Image(image: source, fit: BoxFit.fill, errorBuilder: widget.errorBuilder);
    if (_stillReady &&
        still != null &&
        (widget.frame?.result == _temporary || (entry != null && _temporary != null))) {
      _reveal(reduced);
    }
    if (entry == null) {
      return fallback() ??
          (_step == null ? widget.placeholder?.call() : null) ??
          const SizedBox.expand();
    }

    return Image(
      image: widget.thumbnail ?? entry.image,
      fit: BoxFit.fill,
      filterQuality: widget.quality,
      gaplessPlayback: true,
      errorBuilder: widget.errorBuilder,
      frameBuilder: (_, child, frame, _) {
        if (widget.thumbnail != null) {
          _thumbReady = frame != null;
          return child;
        }
        // 同一个 Image 用 gaplessPlayback 留住缩略图，即使它已不在缓存里。
        if (frame == null && _thumbReady) return child;
        if (frame == null) return fallback() ?? widget.placeholder?.call() ?? child;
        if (!_saved && _sample != null) {
          _saved = true;
          _temporary = null;
          _release(_still);
          _still = null;
          _reveal(reduced);
        }
        return child;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final reduced = widget.settings.reducedMotion || MediaQuery.disableAnimationsOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [_under(reduced), if (_step case final step?) _overlay(step)],
    );
  }
}

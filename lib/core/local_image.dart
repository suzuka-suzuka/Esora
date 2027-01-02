import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:image/image.dart' as img;

import '../l10n/language.dart';
import 'cpu_image.dart';

/// Windows Skia 直接按目标尺寸解码并上传纹理。历史原图保持原尺寸。
class LocalImageProvider extends ImageProvider<LocalImageProvider> {
  const LocalImageProvider({this.path, this.bytes, this.modified, this.width, this.height})
    : assert((path == null) != (bytes == null));

  final String? path;
  final Uint8List? bytes;
  final int? modified;
  final int? width;
  final int? height;

  @override
  Future<LocalImageProvider> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  bool operator ==(Object other) =>
      other is LocalImageProvider &&
      path == other.path &&
      bytes == other.bytes &&
      modified == other.modified &&
      width == other.width &&
      height == other.height;

  @override
  int get hashCode => Object.hash(path, bytes, modified, width, height);

  @override
  ImageStreamCompleter loadImage(LocalImageProvider key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(key._load());

  Future<ImageInfo> _load() async {
    try {
      return ImageInfo(image: await decodeImage());
    } catch (_) {
      // 失败的流不能留在缓存里，否则点重试仍会拿到上次的错误。
      PaintingBinding.instance.imageCache.evict(this);
      rethrow;
    }
  }

  // 历史、图库和详情共用上限，限制快速滚动时同时解码的原图数量。
  static final _waiting = Queue<Completer<void>>();
  static int _running = 0;

  /// 图库网格自己管缓存和取消排队，直接用这里解码。调用方负责释放图片。
  Future<ui.Image> decodeImage() async {
    if (_running < 3) {
      _running++;
    } else {
      final ready = Completer<void>();
      _waiting.add(ready);
      await ready.future;
    }
    try {
      if (Platform.isWindows && !ui.ImageFilter.isShaderFilterSupported) {
        try {
          return await _decodeNative();
        } on Exception {
          // 引擎读不了的文件交给后台解码器再试一次。
        }
      }
      final pixels = await Isolate.run(_decodePixels);
      if (pixels == null) throw FormatException(tr.imageUnreadable);
      return await pixels.toImage();
    } finally {
      if (_waiting.isEmpty) {
        _running--;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }

  ui.TargetImageSize _targetSize(int w, int h) {
    final scale = math.min((width ?? w) / w, (height ?? h) / h);
    if (scale >= 1) return const ui.TargetImageSize();
    return ui.TargetImageSize(
      width: math.max(1, (w * scale).round()),
      height: math.max(1, (h * scale).round()),
    );
  }

  Future<ui.Image> _decodeNative() async {
    final buffer = bytes == null
        ? await ui.ImmutableBuffer.fromFilePath(path!)
        : await ui.ImmutableBuffer.fromUint8List(bytes!);
    final codec = await ui.instantiateImageCodecWithSize(buffer, getTargetSize: _targetSize);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  _DecodedPixels? _decodePixels() {
    final data = bytes ?? File(path!).readAsBytesSync();
    var source = decodeCpuImage(data);
    if (source == null) return null;
    // 先预乘再取区域平均，防止透明背景的颜色渗到轮廓里。
    if (source.numChannels == 4) {
      final rgba = source.toUint8List();
      for (var i = 0; i < rgba.length; i += 4) {
        final a = rgba[i + 3];
        if (a == 255) continue;
        for (var j = i; j < i + 3; j++) {
          rgba[j] = (rgba[j] * a + 127) ~/ 255;
        }
      }
    }
    final size = _targetSize(source.width, source.height);
    if (size.width != null) {
      source = img.copyResize(
        source,
        width: size.width,
        height: size.height,
        interpolation: img.Interpolation.average,
      );
    }
    return _DecodedPixels(
      source.getBytes(order: img.ChannelOrder.rgba),
      source.width,
      source.height,
    );
  }
}

class _DecodedPixels {
  const _DecodedPixels(this.rgba, this.width, this.height);

  final Uint8List rgba;
  final int width;
  final int height;

  // Windows Impeller 的异步解码会在 IO 线程提交贴图。直接把已解码的
  // 像素交给光栅线程，上传和绘制按同一线程的顺序执行，无需 GPU 回读。
  Future<ui.Image> toImage() async {
    // 这个同步入口只在 Impeller 上可用，Skia（包括 flutter test）走下面的原始像素入口。
    if (Platform.isWindows && ui.ImageFilter.isShaderFilterSupported) {
      return ui.decodeImageFromPixelsSync(rgba, width, height, ui.PixelFormat.rgba8888);
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: width,
      height: height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    try {
      final codec = await descriptor.instantiateCodec();
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }
}

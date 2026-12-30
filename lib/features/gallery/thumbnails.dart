import 'dart:collection';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../app/palette.dart';
import '../../core/local_image.dart';

/// 图库的缩略图。
///
/// 不用 Flutter 自带的图片加载：那边每张图一出现就开始解码，解到一半滚走了也停不下来，
/// 拖缩略图大小时每动一下所有图又按新尺寸重解一遍，几百张原图一起解，内存会涨爆闪退。
/// 这里同时只解几张，排着队还没轮到就滚走了的直接不解；
/// 解出来的高度分几档，拖大小时同一档不重解，要小档时有大档的就直接用。
class ThumbnailCache {
  ThumbnailCache({this.parallel = 3, this.maxBytes = 160 << 20});

  static final instance = ThumbnailCache();

  /// 同时解几张。
  final int parallel;

  /// 内存里最多留多少像素数据，超了先丢最久没用的（正显示着的不受影响，它们自己拿着一份）。
  final int maxBytes;

  /// 解码高度的档（物理像素）。
  static const buckets = [256, 384, 512, 768, 1024];

  static int bucketFor(double pixels) =>
      buckets.firstWhere((b) => b >= pixels, orElse: () => buckets.last);

  final _images = <String, ui.Image>{};
  int _bytes = 0;
  final _queue = ListQueue<_Job>();
  final _jobs = <String, _Job>{};
  int _running = 0;

  static String _key(String path, int modified, int bucket) => '$path|$modified|$bucket';

  /// 已经解好的：这一档或更大的档。给的是副本，用完要 dispose。
  ui.Image? lookup(String path, int modified, int bucket) {
    for (final b in buckets) {
      if (b < bucket) continue;
      final key = _key(path, modified, b);
      final image = _images.remove(key);
      if (image != null) {
        _images[key] = image; // 挪到最新
        return image.clone();
      }
    }
    return null;
  }

  /// 这张图已经解好的最大一档；一档都没有时是空的。
  int? largest(String path, int modified) {
    for (final b in buckets.reversed) {
      if (_images.containsKey(_key(path, modified, b))) return b;
    }
    return null;
  }

  /// 排队解码，解好后调 [onReady]（给的是副本，用完要 dispose），读不了调 [onError]。
  /// 不要了就 [ThumbRequest.cancel]，还没轮到的就不解了。
  ThumbRequest load(
    String path,
    int modified,
    int bucket, {
    required void Function(ui.Image image) onReady,
    required VoidCallback onError,
  }) {
    final key = _key(path, modified, bucket);
    var job = _jobs[key];
    if (job == null) {
      job = _jobs[key] = _Job(path, bucket, key);
      _queue.add(job);
    }
    final request = ThumbRequest._(this, job, onReady, onError);
    job.waiters.add(request);
    _pump();
    return request;
  }

  void _cancel(ThumbRequest request) {
    final job = request._job;
    job.waiters.remove(request);
    if (job.waiters.isEmpty && !job.started) {
      _queue.remove(job);
      _jobs.remove(job.key);
    }
  }

  void _pump() {
    while (_running < parallel && _queue.isNotEmpty) {
      final job = _queue.removeFirst()..started = true;
      _running++;
      _decode(job.path, job.bucket).then((image) {
        _running--;
        _jobs.remove(job.key);
        final waiters = [...job.waiters];
        job.waiters.clear();
        if (image == null) {
          for (final w in waiters) {
            w._error();
          }
        } else {
          for (final w in waiters) {
            w._ready(image.clone());
          }
          _put(job.key, image);
        }
        _pump();
      });
    }
  }

  void _put(String key, ui.Image image) {
    final replaced = _images.remove(key);
    if (replaced != null) {
      _bytes -= _size(replaced);
      replaced.dispose();
    }
    _images[key] = image;
    _bytes += _size(image);
    while (_bytes > maxBytes && _images.length > 1) {
      final oldest = _images.keys.first;
      final dropped = _images.remove(oldest)!;
      _bytes -= _size(dropped);
      dropped.dispose();
    }
  }

  static int _size(ui.Image image) => image.width * image.height * 4;

  /// 读文件、按 [bucket] 的高度解码（比它矮的图不放大）。读不了返回 null。
  static Future<ui.Image?> _decode(String path, int bucket) async {
    try {
      return await LocalImageProvider(path: path, height: bucket).decodeImage();
    } catch (_) {
      return null;
    }
  }

  /// 测试用：还有几张在排队或正在解。
  @visibleForTesting
  int get pending => _jobs.length;
}

class _Job {
  _Job(this.path, this.bucket, this.key);

  final String path;
  final int bucket;
  final String key;
  final waiters = <ThumbRequest>[];
  bool started = false;
}

class ThumbRequest {
  ThumbRequest._(this._cache, this._job, this._onReady, this._onError);

  final ThumbnailCache _cache;
  final _Job _job;
  final void Function(ui.Image image) _onReady;
  final VoidCallback _onError;
  bool _done = false;

  void cancel() {
    if (_done) return;
    _done = true;
    _cache._cancel(this);
  }

  void _ready(ui.Image image) {
    if (_done) {
      image.dispose();
      return;
    }
    _done = true;
    _onReady(image);
  }

  void _error() {
    if (_done) return;
    _done = true;
    _onError();
  }
}

/// 一张缩略图：填满给它的框（比例不对时裁掉多的），还没解好时是一块底色。
class ThumbImage extends StatefulWidget {
  const ThumbImage({
    super.key,
    required this.path,
    required this.modified,
    required this.bucket,
    this.cache,
  });

  final String path;
  final int modified;

  /// 解码高度档，见 [ThumbnailCache.bucketFor]。
  final int bucket;

  final ThumbnailCache? cache;

  @override
  State<ThumbImage> createState() => _ThumbImageState();
}

class _ThumbImageState extends State<ThumbImage> {
  ui.Image? _image;
  ThumbRequest? _request;
  bool _failed = false;

  ThumbnailCache get _cache => widget.cache ?? ThumbnailCache.instance;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ThumbImage old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path || old.modified != widget.modified) {
      _set(null);
      _failed = false;
      _load();
    } else if (old.bucket != widget.bucket) {
      // 换档时先留着旧图，新的解好再换。
      _load();
    }
  }

  void _load() {
    _request?.cancel();
    _request = null;
    final cached = _cache.lookup(widget.path, widget.modified, widget.bucket);
    if (cached != null) {
      _set(cached);
      return;
    }
    _request = _cache.load(
      widget.path,
      widget.modified,
      widget.bucket,
      onReady: (image) {
        _request = null;
        if (!mounted) {
          image.dispose();
          return;
        }
        setState(() => _set(image));
      },
      onError: () {
        _request = null;
        if (mounted) setState(() => _failed = true);
      },
    );
  }

  void _set(ui.Image? image) {
    final old = _image;
    _image = image;
    old?.dispose();
  }

  @override
  void dispose() {
    _request?.cancel();
    _set(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image != null) {
      return RawImage(image: image, fit: BoxFit.cover, filterQuality: FilterQuality.medium);
    }
    return ColoredBox(
      color: Palette.inset,
      child: _failed
          ? Center(child: Icon(Icons.broken_image_outlined, color: Palette.faint))
          : null,
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;

import '../l10n/language.dart';
import 'msgpack.dart';

/// 直接显示给用户的错误消息。
class NaiException implements Exception {
  NaiException(this.message, {this.statusCode, this.interrupted = false});

  /// 传输中断，没有可靠的任务结果。计费操作不能据此自动重发。
  final bool interrupted;

  final String message;

  /// 服务器返回的 HTTP 状态码；连不上之类的错误为空。
  final int? statusCode;

  @override
  String toString() => message;
}

/// 账户余额和订阅情况。
class AccountInfo {
  const AccountInfo({
    required this.anlas,
    this.tier = 0,
    this.active = false,
    bool v5Allowance = false,
    this.usagePercent,
    this.purchasedPercent = 0,
    this.v5MediumOnly = false,
  }) : _regularAllowance = v5Allowance;

  /// 剩余点数。
  final int anlas;

  /// 订阅等级，3 是 Opus（中转的会员 Key 也报 3）。
  final int tier;
  final bool active;

  /// 订阅等级的名字，和官网一样：Paper / Tablet / Scroll / Opus；订阅过期或没订阅时是「未订阅」。
  String get tierName => !active
      ? tr.noSubscription
      : switch (tier) {
          0 => 'Paper',
          1 => 'Tablet',
          2 => 'Scroll',
          3 => 'Opus',
          _ => tr.tierNumber(tier),
        };

  final bool _regularAllowance;

  /// 常规体力耗尽后，仍可用储备电池的额外体力抵扣。
  bool get v5Allowance => _regularAllowance || purchasedPercent > 0;

  /// 独立于常规体力的额外额度，可叠加到 400%。
  final double purchasedPercent;

  /// 中继可用体力只够最后一次 Medium 抵扣。
  final bool v5MediumOnly;

  /// Opus 免费生成额度还剩百分之几（官网生成按钮上面那条）；接口没给时为空。
  final double? usagePercent;
}

/// 流式生成的一个事件：中间步骤的预览，或某张图的最终结果。
class StreamEvent {
  const StreamEvent({
    required this.isFinal,
    required this.sample,
    required this.step,
    required this.image,
  });

  final bool isFinal;

  /// 第几张（从 0 开始）。
  final int sample;
  final int step;
  final Uint8List image;
}

/// 标签建议。
class TagSuggestion {
  const TagSuggestion(this.tag, {this.count = 0, this.confidence = 0});

  final String tag;

  /// 这个标签在训练数据里出现的次数。
  final int count;
  final double confidence;
}

/// NovelAI（或兼容中转）的接口客户端。
class NaiClient {
  NaiClient({required String baseUrl, required this.apiKey, http.Client? httpClient})
    : baseUri = parseBaseUrl(baseUrl),
      _http = httpClient ?? http.Client();

  final Uri baseUri;
  final String apiKey;
  final http.Client _http;

  static const generateTimeout = Duration(minutes: 5);
  static const accountTimeout = Duration(seconds: 30);
  static const officialUrl = 'https://image.novelai.net';

  /// 把用户填的地址整理成根地址；格式不对时抛 [NaiException]。
  static Uri parseBaseUrl(String text) {
    var value = text.trim();
    if (value.isEmpty) throw NaiException(tr.missingServer);
    if (!value.contains('://')) value = 'https://$value';
    final uri = Uri.tryParse(value);
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https')) || uri.host.isEmpty) {
      throw NaiException(tr.invalidServer(text));
    }
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path.replaceFirst(RegExp(r'/+$'), ''),
    );
  }

  /// 官方把生成和账户分在两个域名；中转用同一个地址。
  Uri _accountBase() =>
      baseUri.host == 'image.novelai.net' ? baseUri.replace(host: 'api.novelai.net') : baseUri;

  Uri _resolve(Uri base, String path) => base.replace(path: '${base.path}$path');

  Map<String, String> get _auth => {'Authorization': 'Bearer ${apiKey.trim()}'};

  /// 文生图，返回服务器给的原始图片字节（通常是 PNG）。
  Future<List<Uint8List>> generateImage(Map<String, Object?> body) async {
    if (apiKey.trim().isEmpty) throw NaiException(tr.missingKey);
    final response = await _send(
      () => _http.post(
        _resolve(baseUri, '/ai/generate-image'),
        headers: {
          ..._auth,
          'Content-Type': 'application/json',
          'Accept': 'application/zip, application/json',
        },
        body: jsonEncode(body),
      ),
      generateTimeout,
    );
    return decodeImages(response);
  }

  /// 流式生成：先陆续给出中间预览，最后给出每张图的结果。
  Stream<StreamEvent> generateImageStream(Map<String, Object?> body) async* {
    _requireKey();
    final request = http.Request('POST', _resolve(baseUri, '/ai/generate-image-stream'))
      ..headers.addAll({
        ..._auth,
        'Content-Type': 'application/json',
        'Accept': 'application/x-msgpack, text/event-stream',
      })
      ..body = jsonEncode(body);
    final response = await _sendStreamed(request, generateTimeout);
    final parameters = body['parameters'];
    final count = parameters is Map ? (parameters['n_samples'] as num?)?.toInt() ?? 1 : 1;
    final finals = <int>{};
    final type = response.headers['content-type'] ?? '';
    final sse = type.contains('text/event-stream');

    // 有的服务器不管 stream 参数，直接回 zip 或图片：当成普通结果。
    if (type.contains('zip') || type.startsWith('image/') || type.contains('application/json')) {
      final images = decodeImages(await http.Response.fromStream(response));
      for (final (i, image) in images.indexed) {
        yield StreamEvent(isFinal: true, sample: i, step: 0, image: image);
      }
      return;
    }

    StreamEvent? check(Object? value) {
      final event = _streamEvent(value);
      if (event == null || event.sample < 0 || event.sample >= count) return null;
      if (finals.contains(event.sample)) return null;
      if (event.isFinal) finals.add(event.sample);
      return event;
    }

    final chunks = response.stream.timeout(
      const Duration(minutes: 2),
      onTimeout: (sink) => sink.addError(NaiException(tr.streamStalled, interrupted: true)),
    );
    try {
      if (sse) {
        final buffer = StringBuffer();
        await for (final text in chunks.transform(utf8.decoder)) {
          buffer.write(text);
          var all = buffer.toString().replaceAll('\r\n', '\n');
          var end = all.indexOf('\n\n');
          while (end >= 0) {
            final event = check(_sseEvent(all.substring(0, end)));
            if (event != null) yield event;
            all = all.substring(end + 2);
            end = all.indexOf('\n\n');
          }
          buffer
            ..clear()
            ..write(all);
        }
        if (buffer.toString().trim().isNotEmpty) {
          final event = check(_sseEvent(buffer.toString()));
          if (event != null) yield event;
        }
      } else {
        final splitter = FrameSplitter();
        await for (final chunk in chunks) {
          for (final frame in splitter.add(chunk)) {
            final event = check(decodeMsgpack(frame));
            if (event != null) yield event;
          }
        }
        if (splitter.hasRemainder) throw NaiException(tr.streamInterrupted, interrupted: true);
      }
    } on FormatException catch (e) {
      throw NaiException(tr.invalidStream(e.message));
    } on SocketException catch (e) {
      throw NaiException(tr.connectionLost(e.message), interrupted: true);
    } on http.ClientException catch (e) {
      throw NaiException(tr.connectionLost(e.message), interrupted: true);
    }
    if (finals.length < count) throw NaiException(tr.streamInterrupted, interrupted: true);
  }

  static StreamEvent? _streamEvent(Object? value) {
    if (value is! Map) return null;
    final type = value['event_type'];
    if (type == 'error' || value['error'] != null) {
      throw NaiException(
        tr.generationFailed(value['message'] ?? value['error'] ?? tr.serverReportedError),
      );
    }
    if (type != 'final' && type != 'intermediate') return null;
    final data = value['image'];
    final Uint8List image;
    if (data is Uint8List) {
      image = data;
    } else if (data is String) {
      image = base64Decode(data);
    } else if (data is List) {
      image = Uint8List.fromList(data.cast<int>());
    } else {
      return null;
    }
    if (image.isEmpty) return null;
    return StreamEvent(
      isFinal: type == 'final',
      sample: (value['samp_ix'] as num?)?.toInt() ?? 0,
      step: (value['step_ix'] as num?)?.toInt() ?? 0,
      image: image,
    );
  }

  static Map<String, Object?>? _sseEvent(String record) {
    String? kind;
    final data = StringBuffer();
    for (final line in record.split('\n')) {
      if (line.startsWith('event:')) kind = line.substring(6).trim();
      if (line.startsWith('data:')) {
        if (data.isNotEmpty) data.write('\n');
        data.write(line.substring(5).trimLeft());
      }
    }
    final text = data.toString().trim();
    if (kind == 'error') {
      var detail = text;
      try {
        final parsed = jsonDecode(text);
        if (parsed is Map) detail = '${parsed['message'] ?? parsed['error'] ?? text}';
      } on FormatException {
        // 纯文本错误。
      }
      throw NaiException(tr.generationFailed(detail.isEmpty ? tr.serverReportedError : detail));
    }
    if (text.isEmpty || text == '[DONE]') return null;
    final parsed = jsonDecode(text);
    if (parsed is! Map) return null;
    return {...parsed.cast<String, Object?>(), 'event_type': parsed['event_type'] ?? kind};
  }

  /// Vibe 编码：返回编码后的数据，生成时放进 reference_image_multiple。每次收 2 点。
  Future<Uint8List> encodeVibe({
    required Uint8List image,
    required String model,
    required double informationExtracted,
  }) async {
    _requireKey();
    final response = await _send(
      () => _http.post(
        _resolve(baseUri, '/ai/encode-vibe'),
        headers: {
          ..._auth,
          'Content-Type': 'application/json',
          'Accept': 'application/octet-stream',
        },
        body: jsonEncode({
          'image': base64Encode(image),
          'model': model,
          'information_extracted': informationExtracted,
        }),
      ),
      generateTimeout,
    );
    if (response.bodyBytes.isEmpty) throw NaiException(tr.emptyVibeEncoding);
    return response.bodyBytes;
  }

  /// 官网的「放大」：放大 4 倍，不改画面内容。
  Future<List<Uint8List>> upscale(Uint8List png) async {
    _requireKey();
    final request = http.MultipartRequest('POST', _resolve(baseUri, '/ai/upscale'))
      ..headers.addAll({..._auth, 'Accept': 'application/zip, application/json'})
      ..files.add(
        http.MultipartFile.fromString(
          'request',
          jsonEncode({
            'image': 'image',
            'model': 'nai-diffusion-5-curated',
            'declared_blur_sigma': 0,
          }),
          filename: 'blob',
          contentType: http.MediaType('application', 'json'),
        ),
      )
      ..files.add(
        http.MultipartFile.fromBytes(
          'image',
          png,
          filename: 'image.png',
          contentType: http.MediaType('image', 'png'),
        ),
      );
    final streamed = await _sendStreamed(request, generateTimeout);
    return decodeImages(await http.Response.fromStream(streamed));
  }

  /// 导演工具：移除背景、线稿、草图、上色、表情、去杂物。
  Future<List<Uint8List>> augmentImage({
    required Uint8List image,
    required int width,
    required int height,
    required String reqType,
    String? prompt,
    int? defry,
  }) async {
    _requireKey();
    final response = await _send(
      () => _http.post(
        _resolve(baseUri, '/ai/augment-image'),
        headers: {
          ..._auth,
          'Content-Type': 'application/json',
          'Accept': 'application/zip, application/json',
        },
        body: jsonEncode({
          'image': base64Encode(image),
          'width': width,
          'height': height,
          'req_type': reqType,
          'prompt': ?prompt,
          'defry': ?defry,
        }),
      ),
      generateTimeout,
    );
    return decodeImages(response);
  }

  /// 标签建议，用于输入提示词时补全。
  Future<List<TagSuggestion>> suggestTags({required String model, required String prompt}) async {
    _requireKey();
    final uri = _resolve(
      baseUri,
      '/ai/generate-image/suggest-tags',
    ).replace(queryParameters: {'model': model, 'prompt': prompt, 'lang': 'en'});
    final response = await _send(
      () => _http.get(uri, headers: {..._auth, 'Accept': 'application/json'}),
      const Duration(seconds: 10),
    );
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    final list = data is Map ? data['tags'] : data;
    if (list is! List) return const [];
    return [
      for (final item in list.whereType<Map>())
        if (item['tag'] is String)
          TagSuggestion(
            item['tag'] as String,
            count: (item['count'] as num?)?.toInt() ?? 0,
            confidence: (item['confidence'] as num?)?.toDouble() ?? 0,
          ),
    ];
  }

  void _requireKey() {
    if (apiKey.trim().isEmpty) throw NaiException(tr.missingKey);
  }

  /// 查余额，顺便验证地址和密钥。
  Future<AccountInfo> account() async {
    if (apiKey.trim().isEmpty) throw NaiException(tr.missingKey);
    final response = await _send(
      () => _http.get(
        _resolve(_accountBase(), '/user/subscription'),
        headers: {..._auth, 'Accept': 'application/json'},
      ),
      accountTimeout,
    );
    try {
      final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, Object?>;
      final steps = data['trainingStepsLeft'] as Map<String, Object?>? ?? const {};
      num n(Object? v) => v is num ? v : 0;
      final usage = data['usage'] is Map ? data['usage'] as Map : const {};
      final regular = usage['percent'];
      final purchased = n(usage['purchasedPercent']);
      final relay = data['relay'];
      final tier = n(data['tier']).toInt();
      final expiresAt = data['expiresAt'];
      // 官网：B2B、服务、客服、管理员账号（accountType 1–4）总是有效；其余看到期时间和等级。
      final active =
          const {1, 2, 3, 4}.contains(n(data['accountType']).toInt()) ||
          (expiresAt is num
              ? expiresAt * 1000 > DateTime.now().millisecondsSinceEpoch && tier > 0
              : data['active'] == true);
      return AccountInfo(
        anlas: (n(steps['fixedTrainingStepsLeft']) + n(steps['purchasedTrainingSteps'])).toInt(),
        tier: tier,
        active: active,
        v5Allowance: usage['isNegative'] != true,
        usagePercent: regular is num
            ? (usage['isNegative'] == true ? 0 : regular.toDouble())
            : null,
        v5MediumOnly: relay is Map && relay['billing'] == 'local' && relay['v5MediumOnly'] == true,
        purchasedPercent: purchased.isFinite && purchased > 0 ? purchased.toDouble() : 0,
      );
    } on Object {
      throw NaiException(tr.invalidAccountResponse);
    }
  }

  void close() => _http.close();

  Future<http.Response> _send(Future<http.Response> Function() request, Duration timeout) async {
    final http.Response response;
    try {
      response = await request().timeout(timeout);
    } on TimeoutException {
      throw NaiException(tr.responseTimeout(timeout.inSeconds), interrupted: true);
    } on SocketException catch (e) {
      throw NaiException(tr.serverUnreachable(e.message), interrupted: true);
    } on http.ClientException catch (e) {
      throw NaiException(tr.serverUnreachable(e.message), interrupted: true);
    } on HandshakeException {
      throw NaiException(tr.httpsFailed);
    }
    if (response.statusCode >= 200 && response.statusCode < 300) return response;
    throw NaiException(_describeError(response), statusCode: response.statusCode);
  }

  Future<http.StreamedResponse> _sendStreamed(http.BaseRequest request, Duration timeout) async {
    final response = await _send(() async {
      final streamed = await _http.send(request);
      if (streamed.statusCode >= 200 && streamed.statusCode < 300) {
        return _StreamedHolder(streamed);
      }
      return http.Response.fromStream(streamed);
    }, timeout);
    return (response as _StreamedHolder).streamed;
  }

  String _describeError(http.Response response) {
    final code = response.statusCode;
    var detail = _errorDetail(response);
    final key = apiKey.trim();
    if (key.isNotEmpty) detail = detail.replaceAll(key, '***');
    final summary = switch (code) {
      400 => tr.invalidParameters,
      401 || 403 => tr.invalidKey,
      402 => tr.insufficientAnlas,
      404 => tr.endpointNotFound,
      429 => tr.tooManyRequests,
      >= 500 => tr.serverError,
      _ => tr.requestFailed,
    };
    return detail.isEmpty ? tr.httpError(summary, code) : tr.httpErrorDetail(summary, code, detail);
  }

  static String _errorDetail(http.Response response) {
    final text = utf8.decode(response.bodyBytes, allowMalformed: true).trim();
    if (text.isEmpty) return '';
    try {
      final data = jsonDecode(text);
      if (data is Map) {
        final message = data['message'] ?? data['error'];
        if (message is String && message.trim().isNotEmpty) return message.trim();
      }
    } on FormatException {
      // 不是 JSON，用原文。
    }
    if (text.startsWith('<')) return ''; // HTML 错误页，没有可读信息。
    return text.length > 200 ? '${text.substring(0, 200)}…' : text;
  }
}

/// 解析生成接口的响应：zip（官方）、JSON 里的 base64，或单张图片。
List<Uint8List> decodeImages(http.Response response) {
  final type = response.headers['content-type'] ?? '';
  final bytes = response.bodyBytes;
  if (type.contains('application/json')) {
    final data = jsonDecode(utf8.decode(bytes));
    final images = data is Map ? data['images'] : null;
    if (images is! List || images.isEmpty) throw NaiException(tr.noImageReturned);
    final sorted = [...images.whereType<Map>()]
      ..sort((a, b) => ((a['index'] as num?) ?? 0).compareTo((b['index'] as num?) ?? 0));
    return [for (final item in sorted) base64Decode(item['image'] as String)];
  }
  if (type.startsWith('image/')) {
    if (bytes.isEmpty) throw NaiException(tr.emptyImageReturned);
    return [bytes];
  }
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(bytes);
  } on Object {
    throw NaiException(tr.unexpectedImageType(type));
  }
  final files =
      archive.files
          .where(
            (f) =>
                f.isFile && RegExp(r'\.(png|webp|jpe?g)$', caseSensitive: false).hasMatch(f.name),
          )
          .toList()
        ..sort((a, b) => a.name.compareTo(b.name));
  if (files.isEmpty) throw NaiException(tr.archiveWithoutImages);
  return [for (final f in files) f.content];
}

/// 让成功的流式响应能走 [NaiClient._send] 的错误处理；正文留在 [streamed] 里。
class _StreamedHolder extends http.Response {
  _StreamedHolder(this.streamed) : super('', streamed.statusCode, headers: streamed.headers);

  final http.StreamedResponse streamed;
}

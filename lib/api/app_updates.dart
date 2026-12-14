import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../app/version.dart';
import '../l10n/language.dart';

const _repo = 'suzuka-suzuka/Esora';
const releasesUrl = 'https://github.com/$_repo/releases';
final _latest = Uri.https('api.github.com', '/repos/$_repo/releases/latest');

class UpdateException implements Exception {
  const UpdateException(this.message);
  final String message;
}

class UpdateFileChanged extends UpdateException {
  const UpdateFileChanged() : super('');

  @override
  String get message => tr.packageChanged;
}

enum UpdateTarget {
  windows('windows-x64-setup.exe'),
  arm64('android-arm64-v8a.apk'),
  arm('android-armeabi-v7a.apk'),
  x64('android-x86_64.apk'),
  universal('android.apk');

  const UpdateTarget(this.suffix);
  final String suffix;
  String get label => switch (this) {
    UpdateTarget.windows => 'Windows x64',
    UpdateTarget.arm64 => 'Android ARM64',
    UpdateTarget.arm => 'Android ARM32',
    UpdateTarget.x64 => 'Android x86_64',
    UpdateTarget.universal => tr.androidUniversal,
  };

  static UpdateTarget get current {
    if (Platform.isWindows) return windows;
    if (!Platform.isAndroid) throw UpdateException(tr.updatesUnsupported);
    return switch (Abi.current()) {
      Abi.androidArm64 => arm64,
      Abi.androidArm => arm,
      Abi.androidX64 => x64,
      _ => universal,
    };
  }
}

// 和发布脚本一致，只接受 v主版本.次版本.修订号，按数字逐段比较。
final _tag = RegExp(r'^v(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})$');

bool _isNewer(String tag, String current) {
  final match = _tag.firstMatch(tag);
  if (match == null) throw UpdateException(tr.invalidReleaseTag);
  final local = current.split('.').map(int.parse).toList();
  for (var i = 0; i < 3; i++) {
    final part = int.parse(match[i + 1]!);
    if (part != local[i]) return part > local[i];
  }
  return false;
}

class AppUpdate {
  const AppUpdate._(this.tag, this.target, this.size, this.checksum, this._notes);

  final String tag;
  final UpdateTarget target;
  final int size;
  final String checksum;
  final Map<String, String> _notes;

  /// 启动检查之后也可能切换语言，显示时才选版本说明。旧版只有一个章节时保留原文。
  String get notes {
    final locale = tr.localeName;
    return _notes[locale] ??
        (locale.startsWith('zh') ? _notes['zh'] ?? _notes['zh_Hant'] : null) ??
        _notes['en'] ??
        _notes.values.firstOrNull ??
        '';
  }

  String get filename => 'Esora-$tag-${target.suffix}';
  Uri get url => Uri.parse('$releasesUrl/download/$tag/$filename');

  static AppUpdate? parse(Object? data, UpdateTarget platform, {String current = appVersion}) {
    if (data is! Map || data['draft'] != false || data['prerelease'] != false) {
      throw UpdateException(tr.noRelease);
    }
    final tag = data['tag_name'];
    if (tag is! String) throw UpdateException(tr.missingReleaseVersion);
    if (!_isNewer(tag, current)) return null;
    final assets = data['assets'];
    if (assets is! List) throw UpdateException(tr.missingReleaseFiles);
    for (final target in [
      platform,
      if (platform != UpdateTarget.windows && platform != UpdateTarget.universal)
        UpdateTarget.universal,
    ]) {
      final name = 'Esora-$tag-${target.suffix}';
      for (final asset in assets.whereType<Map>()) {
        if (asset['name'] != name || asset['state'] != 'uploaded') continue;
        final size = asset['size'];
        final digest = asset['digest'];
        if (size is! int ||
            size <= 0 ||
            size > 512 * 1024 * 1024 ||
            digest is! String ||
            !RegExp(r'^sha256:[a-fA-F0-9]{64}$').hasMatch(digest)) {
          throw UpdateException(tr.invalidPackageInfo);
        }
        final body = data['body'];
        return AppUpdate._(
          tag,
          target,
          size,
          digest.substring(7).toLowerCase(),
          _parseNotes(body is String ? body : ''),
        );
      }
    }
    // Windows 工作流先创建 Release，Android 签名包可能还在上传。
    throw UpdateException(tr.noInstaller(tag));
  }

  static Map<String, String> _parseNotes(String body) {
    final sections = body.split(RegExp(r'^## ', multiLine: true));
    final notes = <String, String>{};
    for (final section in sections.skip(1)) {
      final end = section.indexOf('\n');
      if (end < 0) continue;
      final language = switch (section.substring(0, end).trim()) {
        '本次更新' || '更新内容' => 'zh',
        '更新內容' || '本次更新（繁體中文）' => 'zh_Hant',
        "What's New" || "What's Changed" || 'What’s Changed' => 'en',
        '変更点' || '今回の更新' => 'ja',
        _ => null,
      };
      final text = section.substring(end + 1).trim();
      if (language != null && text.isNotEmpty) {
        notes.putIfAbsent(language, () => _plainNotes(text));
      }
    }
    if (notes.isEmpty) notes[''] = _plainNotes(sections.first);
    return notes;
  }

  static String _plainNotes(String text) => text
      .replaceAll('**', '')
      .replaceAll(RegExp(r'^- ', multiLine: true), '• ')
      .trim()
      .split('\n')
      .take(12)
      .join('\n');

  Future<bool> verified(File file) async {
    if (!await file.exists() || await file.length() != size) return false;
    // 大 APK 在后台逐块计算，避免阻塞绘图和进度条。
    final hash = await Isolate.run(
      () async => (await sha256.bind(file.openRead()).first).toString(),
    );
    return hash == checksum;
  }
}

/// 独立的 GitHub 客户端，只复用代理设置。请求和错误消息不带绘图服务地址、令牌或下载签名。
class UpdateClient {
  UpdateClient(this._client);

  final http.Client _client;
  bool _closed = false;

  void close() {
    _closed = true;
    _client.close();
  }

  Future<http.StreamedResponse> _get(Uri uri, {bool download = false}) async {
    for (var n = 0; n <= 4; n++) {
      if (_closed) throw UpdateException(tr.canceled);
      final request = http.Request('GET', uri)
        ..followRedirects = false
        ..headers['User-Agent'] = 'Esora/$appVersion'
        ..headers['Accept'] = download ? 'application/octet-stream' : 'application/vnd.github+json';
      final response = await _client.send(request).timeout(const Duration(seconds: 20));
      if (response.statusCode == 200) return response;
      await response.stream.listen(null).cancel();
      if (response.statusCode == 403 || response.statusCode == 429) {
        throw UpdateException(tr.githubRateLimit);
      }
      if (!download || ![301, 302, 303, 307, 308].contains(response.statusCode)) {
        throw UpdateException(tr.githubRequestFailed(response.statusCode));
      }
      final next = uri.resolve(response.headers['location'] ?? '');
      if (next.scheme != 'https' ||
          next.port != 443 ||
          next.userInfo.isNotEmpty ||
          !const {
            'github.com',
            'release-assets.githubusercontent.com',
            'objects.githubusercontent.com',
          }.contains(next.host)) {
        throw UpdateException(tr.invalidDownloadUrl);
      }
      uri = next;
    }
    throw UpdateException(tr.tooManyRedirects);
  }

  Future<AppUpdate?> check({UpdateTarget? target, String current = appVersion}) async {
    final response = await _get(_latest);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(const Duration(seconds: 15))) {
      bytes.add(chunk);
      if (bytes.length > 1024 * 1024) throw UpdateException(tr.releaseTooLarge);
    }
    return AppUpdate.parse(
      jsonDecode(utf8.decode(bytes.takeBytes())),
      target ?? UpdateTarget.current,
      current: current,
    );
  }

  /// 成功校验后才将临时文件改成可安装的文件名。取消和失败都清理半包。
  Future<File> download(AppUpdate update, Directory cache, void Function(int) progress) async {
    await cache.create(recursive: true);
    final file = File.fromUri(cache.uri.resolve(update.filename));
    if (await update.verified(file)) return file;
    final part = File('${file.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.part');
    try {
      final response = await _get(update.url, download: true);
      if (response.contentLength != null && response.contentLength != update.size) {
        throw UpdateException(tr.downloadSizeMismatch);
      }
      var received = 0;
      final sink = await part.open(mode: FileMode.write);
      try {
        await for (final bytes in response.stream.timeout(const Duration(seconds: 30))) {
          if (_closed) throw UpdateException(tr.canceled);
          received += bytes.length;
          if (received > update.size) throw UpdateException(tr.downloadTooLarge);
          await sink.writeFrom(bytes);
          progress(received);
        }
      } finally {
        await sink.close();
      }
      if (received != update.size || !await update.verified(part)) {
        throw UpdateException(tr.verificationFailed);
      }
      if (_closed) throw UpdateException(tr.canceled);
      return await part.rename(file.path);
    } finally {
      if (await part.exists()) await part.delete();
    }
  }
}

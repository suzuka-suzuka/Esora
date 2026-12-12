import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../app/version.dart';

/// 把程序里没接住的错误记到数据文件夹的 `errors.log`，用户反馈问题时可以附上。
///
/// 记的是 Dart 这边的异常（界面出错、异步任务抛出来没人管的）。程序整个闪退（引擎或插件崩溃）
/// 记不到这里，要看 Windows 的事件查看器。
class ErrorLog {
  ErrorLog(this.file, {this.maxBytes = 1 << 20, this.maxEntries = 200});

  final File file;

  /// 超过这么大时把旧的挪成 `errors.old.log`，重新开一个。
  final int maxBytes;

  /// 一次运行最多记这么多条，免得每帧都出的错把硬盘写满。
  final int maxEntries;

  /// 写进去之前要抹掉的文字（密钥），每次写的时候现取。
  Iterable<String> Function() secrets = () => const [];

  int _entries = 0;
  String? _last;
  int _repeats = 0;

  /// 日志放在 [dir] 里的哪个文件。
  static File fileIn(Directory dir) => File('${dir.path}${Platform.pathSeparator}errors.log');

  static Future<ErrorLog> open() async => ErrorLog(fileIn(await getApplicationSupportDirectory()));

  /// 接管 Flutter 和 Dart 的未处理错误。Flutter 原来的处理照旧（调试时控制台还能看到）。
  void install() {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      record(details.exception, details.stack, context: details.context?.toDescription());
      previous?.call(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      record(error, stack);
      return true;
    };
  }

  /// 记一条。连着出同一个错只记第一次，换了别的错时补一句重复了几次。写不进去就算了。
  void record(Object error, StackTrace? stack, {String? context}) {
    final message = '$error';
    if (message == _last) {
      _repeats++;
      return;
    }
    if (_entries >= maxEntries) return;
    _entries++;
    final text = StringBuffer();
    if (_repeats > 0) text.writeln('（上一条又出现了 $_repeats 次）\n');
    _last = message;
    _repeats = 0;
    text.writeln(
      '[${DateTime.now().toIso8601String()}] Esora $appVersion，${Platform.operatingSystemVersion}',
    );
    if (context != null) text.writeln(context);
    text
      ..writeln(message)
      ..writeln(stack ?? '')
      ..writeln();
    var out = text.toString();
    for (final secret in secrets()) {
      final s = secret.trim();
      if (s.length >= 4) out = out.replaceAll(s, '***');
    }
    try {
      file.parent.createSync(recursive: true);
      if (file.existsSync() && file.lengthSync() > maxBytes) {
        file.renameSync('${file.parent.path}${Platform.pathSeparator}errors.old.log');
      }
      file.writeAsStringSync(out, mode: FileMode.append, flush: true);
    } on FileSystemException {
      // 记日志本身不能再出错。
    }
  }
}

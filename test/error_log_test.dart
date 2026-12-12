import 'dart:io';

import 'package:esora/core/error_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('esora_log_'));
  tearDown(() => temp.deleteSync(recursive: true));

  test('记下错误、堆栈和场合，密钥抹掉', () {
    final log = ErrorLog(ErrorLog.fileIn(temp))..secrets = () => ['skr_secret_key', ''];
    log.record(StateError('请求失败 skr_secret_key'), StackTrace.fromString('#0 main'), context: '生成时');
    final text = log.file.readAsStringSync();
    expect(text, contains('Esora '));
    expect(text, contains('生成时'));
    expect(text, contains('请求失败 ***'));
    expect(text, contains('#0 main'));
    expect(text, isNot(contains('skr_secret_key')));
  });

  test('连着出同一个错只记一次，换了错时补上次数', () {
    final log = ErrorLog(ErrorLog.fileIn(temp));
    for (var i = 0; i < 5; i++) {
      log.record('溢出了', null);
    }
    log.record('别的错', null);
    final text = log.file.readAsStringSync();
    expect('溢出了'.allMatches(text).length, 1);
    expect(text, contains('上一条又出现了 4 次'));
    expect(text, contains('别的错'));
  });

  test('一次运行最多记 maxEntries 条', () {
    final log = ErrorLog(ErrorLog.fileIn(temp), maxEntries: 3);
    for (var i = 0; i < 10; i++) {
      log.record('错 $i', null);
    }
    final text = log.file.readAsStringSync();
    expect(text, contains('错 2'));
    expect(text, isNot(contains('错 3')));
  });

  test('太大时把旧的挪成 errors.old.log', () {
    final log = ErrorLog(ErrorLog.fileIn(temp), maxBytes: 100);
    log.file.writeAsStringSync('旧' * 200);
    log.record('新的错', null);
    final old = File('${temp.path}${Platform.pathSeparator}errors.old.log');
    expect(old.readAsStringSync(), startsWith('旧'));
    expect(log.file.readAsStringSync(), contains('新的错'));
    expect(log.file.readAsStringSync(), isNot(contains('旧')));
  });

  test('写不进去也不抛错', () {
    final blocked = File('${temp.path}${Platform.pathSeparator}blocked')..writeAsStringSync('');
    final log = ErrorLog(File('${blocked.path}${Platform.pathSeparator}errors.log'));
    expect(() => log.record('错', null), returnsNormally);
  });
}

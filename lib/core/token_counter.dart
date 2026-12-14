import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../l10n/language.dart';
import 'tokenizers.dart';

/// 管着三个分词器：第一次用到时在后台 isolate 里读词表，读好了通知界面重画。
/// 没读好之前 [tokenizer] 返回 null，界面先用粗估。
class TokenCounter extends ChangeNotifier {
  TokenCounter._();

  static final instance = TokenCounter._();

  /// 跑测试时不自动读词表（读一次要几百毫秒），要用的测试自己调 [load] 或 [debugSet]。
  static bool autoLoad = !Platform.environment.containsKey('FLUTTER_TEST');

  final _ready = <TokenizerKind, PromptTokenizer>{};
  final _loading = <TokenizerKind>{};

  PromptTokenizer? tokenizer(TokenizerKind kind) {
    final t = _ready[kind];
    if (t == null && autoLoad) load(kind);
    return t;
  }

  Future<void> load(TokenizerKind kind) async {
    if (_ready.containsKey(kind) || !_loading.add(kind)) return;
    try {
      final data = await rootBundle.load(kind.asset);
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      _ready[kind] = await Isolate.run(() => PromptTokenizer.fromCompressed(kind, bytes));
      notifyListeners();
    } catch (e) {
      // 读不了就一直用粗估，不再重试。
      debugPrint(tr.readFailed(kind.file, e));
    }
  }

  @visibleForTesting
  void debugSet(TokenizerKind kind, PromptTokenizer? tokenizer) {
    if (tokenizer == null) {
      _ready.remove(kind);
    } else {
      _ready[kind] = tokenizer;
    }
    notifyListeners();
  }
}

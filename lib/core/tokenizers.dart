import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// 照官网前端的三个分词器数词元：V5 用 Qwen 3.5（字节级 BPE），V4 / V4.5 用 T5（Unigram），
// V3 用 CLIP（BPE）。assets/tokenizers 下是用 raw deflate 压缩的 JSON，
// 来源和转换方式见 licenses/README.md。只用来数词元，所以只算个数，不保留编号。

enum TokenizerKind {
  clip('clip_tokenizer.def'),
  t5('t5_tokenizer.def'),
  qwen('qwen35_tokenizer.def');

  const TokenizerKind(this.file);

  final String file;

  String get asset => 'assets/tokenizers/$file';
}

abstract class PromptTokenizer {
  /// 这段文字会变成几个词元。
  int count(String text);

  /// 从压缩词表建分词器。很慢（Qwen 的词表有 1700 万字），放在后台 isolate 里调。
  static PromptTokenizer fromCompressed(TokenizerKind kind, Uint8List bytes) {
    final json = jsonDecode(utf8.decode(ZLibDecoder(raw: true).convert(bytes)));
    return switch (kind) {
      TokenizerKind.clip => ClipTokenizer((json as Map)['text'] as String),
      TokenizerKind.t5 => T5Tokenizer.fromConfig(json as Map),
      TokenizerKind.qwen => QwenTokenizer.fromConfig(json as Map),
    };
  }
}

/// 一个词拆成几段的缓存，太大了就清掉。
class _WordCache {
  final _map = <String, int>{};

  int get(String word, int Function() compute) {
    final hit = _map[word];
    if (hit != null) return hit;
    if (_map.length > 50000) _map.clear();
    return _map[word] = compute();
  }
}

/// 字节到可见字符的对照表（GPT-2 / CLIP / Qwen 共用）。
final List<String> _byteChars = () {
  final bytes = <int>[
    for (var b = 0x21; b <= 0x7e; b++) b,
    for (var b = 0xa1; b <= 0xac; b++) b,
    for (var b = 0xae; b <= 0xff; b++) b,
  ];
  final chars = [...bytes];
  var n = 0;
  for (var b = 0; b < 256; b++) {
    if (!bytes.contains(b)) {
      bytes.add(b);
      chars.add(256 + n);
      n++;
    }
  }
  final out = List<String>.filled(256, '');
  for (var i = 0; i < bytes.length; i++) {
    out[bytes[i]] = String.fromCharCode(chars[i]);
  }
  return out;
}();

String _toByteChars(String text) => utf8.encode(text).map((b) => _byteChars[b]).join();

/// 按 BPE 规则合并：每次合并排名最前的一对，直到没有能合并的。返回合并后的各段。
List<String> _bpe(List<String> word, int? Function(String left, String right) rank) {
  while (word.length > 1) {
    int? best;
    String? left, right;
    for (var i = 0; i < word.length - 1; i++) {
      final r = rank(word[i], word[i + 1]);
      if (r != null && (best == null || r < best)) {
        best = r;
        left = word[i];
        right = word[i + 1];
      }
    }
    if (best == null) break;
    final merged = <String>[];
    var i = 0;
    while (i < word.length) {
      if (i < word.length - 1 && word[i] == left && word[i + 1] == right) {
        merged.add(left! + right!);
        i += 2;
      } else {
        merged.add(word[i]);
        i++;
      }
    }
    word = merged;
  }
  return word;
}

// ---------------------------------------------------------------- CLIP（V3）

/// 官网的 CLIP 分词：去掉 [] {}、解两次 HTML 实体、合并空白、转小写，按词拆开再 BPE。
class ClipTokenizer implements PromptTokenizer {
  ClipTokenizer(String mergesText) {
    final lines = mergesText.split('\n');
    // 官网只用第 1 到 48894 行（第 0 行是版本号）。
    final end = lines.length < 48895 ? lines.length : 48895;
    for (var i = 1; i < end; i++) {
      final parts = lines[i].split(' ');
      // 和官网一样，同一对出现两次时用后面的排名。
      if (parts.length == 2) _ranks['${parts[0]} ${parts[1]}'] = i - 1;
    }
  }

  final _ranks = <String, int>{};
  final _cache = _WordCache();

  static final _split = RegExp(
    r"<\|startoftext\|>|<\|endoftext\|>|'s|'t|'re|'ve|'m|'ll|'d|[\p{L}]+|[\p{N}]|[^\s\p{L}\p{N}]+",
    caseSensitive: false,
    unicode: true,
  );

  @override
  int count(String text) {
    var t = text.replaceAll(RegExp(r'[\[\]{}]'), ' ').trim();
    t = decodeHtmlEntities(decodeHtmlEntities(t)).trim();
    t = t.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
    var n = 0;
    for (final m in _split.allMatches(t)) {
      final word = m[0]!;
      if (word == '<|startoftext|>' || word == '<|endoftext|>') {
        n++;
        continue;
      }
      n += _cache.get(word, () {
        final chars = _toByteChars(word).split('');
        if (chars.length == 1) return 1;
        final w = [...chars.sublist(0, chars.length - 1), '${chars.last}</w>'];
        return _bpe(w, (a, b) => _ranks['$a $b']).length;
      });
    }
    return n;
  }
}

/// 解常见的 HTML 实体（官网用 html-entities 库解两次）。
String decodeHtmlEntities(String text) {
  if (!text.contains('&')) return text;
  const named = {
    'amp': '&',
    'lt': '<',
    'gt': '>',
    'quot': '"',
    'apos': "'",
    'nbsp': ' ',
    'copy': '©',
    'reg': '®',
    'hellip': '…',
    'mdash': '—',
    'ndash': '–',
  };
  return text.replaceAllMapped(RegExp(r'&(#[xX][0-9a-fA-F]+|#\d+|[a-zA-Z]+);'), (m) {
    final body = m[1]!;
    if (body.startsWith('#')) {
      final hex = body.length > 1 && (body[1] == 'x' || body[1] == 'X');
      final code = int.tryParse(hex ? body.substring(2) : body.substring(1), radix: hex ? 16 : 10);
      if (code == null || code > 0x10ffff) return m[0]!;
      return String.fromCharCode(code);
    }
    return named[body] ?? m[0]!;
  });
}

// ---------------------------------------------------------------- T5（V4 / V4.5）

class _TrieNode {
  final children = <int, _TrieNode>{};
  int? id;
}

/// 官网的 T5 Unigram 分词：去掉 [] {} 和 `1.5::` 这种权重写法，按空白拆词，每个词前面加「▁」，
/// 用 Viterbi 找分数最高的切法，最后加一个结束符。
class T5Tokenizer implements PromptTokenizer {
  T5Tokenizer._(this._scores, this._unkId, this._eosId, this._root);

  factory T5Tokenizer.fromConfig(Map json) {
    final model = json['model'] as Map;
    final vocab = model['vocab'] as List;
    final unkId = (model['unk_id'] as num).toInt();
    final scores = Float64List(vocab.length);
    var minScore = 1e6;
    final root = _TrieNode();
    final ids = <String, int>{};
    for (var i = 0; i < vocab.length; i++) {
      final entry = vocab[i] as List;
      final piece = entry[0] as String;
      scores[i] = (entry[1] as num).toDouble();
      if (scores[i] < minScore) minScore = scores[i];
      ids[piece] = i;
    }
    scores[unkId] = minScore - 10;
    // 和官网一样：同一个字出现几次时，用最后一个的编号。
    for (final e in ids.entries) {
      var node = root;
      for (final r in e.key.runes) {
        node = node.children.putIfAbsent(r, _TrieNode.new);
      }
      node.id = e.value;
    }
    return T5Tokenizer._(scores, unkId, ids['</s>'], root);
  }

  final Float64List _scores;
  final int _unkId;
  final int? _eosId;
  final _TrieNode _root;
  final _cache = _WordCache();

  @override
  int count(String text) {
    final eos = _eosId == null ? 0 : 1;
    if (text.isEmpty) return eos;
    final t = text.replaceAll(RegExp(r'[\[\]{}]'), '').replaceAll(RegExp(r'-?\d*\.?\d*::'), '');
    var n = 0;
    for (final word in t.split(RegExp(r'\s+'))) {
      final w = word.startsWith('▁') ? word : '▁$word';
      n += _cache.get(w, () => _viterbi(w));
    }
    return n + eos;
  }

  /// 照官网的格子：每个位置按前缀找词表里的词（按 UTF-16 码元查，和官网一样），
  /// 没有长度为 1 的就补一个未知词；分数相同时取先放进去的。
  int _viterbi(String s) {
    final len = s.length;
    final best = List<double>.filled(len + 1, double.negativeInfinity);
    final steps = List<int>.filled(len + 1, 0);
    final ends = List<List<(double, int)>>.generate(len + 1, (_) => []);
    best[0] = 0;
    for (var pos = 0; pos < len; pos++) {
      if (pos > 0) {
        final list = ends[pos];
        var bestScore = double.negativeInfinity;
        var bestSteps = 0;
        var first = true;
        for (final (score, n) in list) {
          if (first || score > bestScore) {
            bestScore = score;
            bestSteps = n;
            first = false;
          }
        }
        best[pos] = bestScore;
        steps[pos] = bestSteps;
      }
      var node = _root;
      var single = false;
      for (var i = pos; i < len; i++) {
        final next = node.children[s.codeUnitAt(i)];
        if (next == null) break;
        node = next;
        final id = node.id;
        if (id != null) {
          final l = i - pos + 1;
          ends[pos + l].add((best[pos] + _scores[id], steps[pos] + 1));
          if (l == 1) single = true;
        }
      }
      if (!single) ends[pos + 1].add((best[pos] + _scores[_unkId], steps[pos] + 1));
    }
    var bestScore = double.negativeInfinity;
    var bestSteps = 0;
    var first = true;
    for (final (score, n) in ends[len]) {
      if (first || score > bestScore) {
        bestScore = score;
        bestSteps = n;
        first = false;
      }
    }
    return bestSteps;
  }
}

// ---------------------------------------------------------------- Qwen 3.5（V5）

/// 官网的字节级 BPE（V5 用 Qwen 3.5 的词表）：先认出特殊词，其余按正则拆词，
/// 每个词转成字节字符再 BPE。官网先做 NFC 规范化；Dart 没有自带，这里跳过
/// （只影响拆开写的重音符号这类少见输入）。
class QwenTokenizer implements PromptTokenizer {
  QwenTokenizer._(this._vocab, this._ranks, this._specials, this._pattern);

  factory QwenTokenizer.fromConfig(Map json) {
    final vocab = (json['vocab'] as Map).cast<String, Object?>();
    final ranks = <String, int>{};
    final merges = json['merges'] as List;
    for (var i = 0; i < merges.length; i++) {
      final m = merges[i] as List;
      ranks['${m[0]}\u0000${m[1]}'] = i;
    }
    final specials = [for (final s in json['specialTokens'] as List) s as String];
    final config = json['config'] as Map;
    return QwenTokenizer._(vocab, ranks, specials, config['splitRegex'] as String);
  }

  final Map<String, Object?> _vocab;
  final Map<String, int> _ranks;
  final List<String> _specials;
  final String _pattern;
  late final _split = RegExp(_pattern, unicode: true);
  late final _tree = _buildTree();
  final _cache = _WordCache();

  _SpecialNode _buildTree() {
    final root = _SpecialNode('');
    final sorted = [..._specials]..sort((a, b) => b.length - a.length);
    for (final s in sorted) {
      var node = root;
      for (var i = 0; i < s.length; i++) {
        final c = s[i];
        node = node.children.firstWhere(
          (n) => n.char == c,
          orElse: () {
            final n = _SpecialNode(c);
            node.children.add(n);
            return n;
          },
        );
      }
      node.value = s;
    }
    return root;
  }

  @override
  int count(String text) {
    var n = 0;
    for (final word in _splitWords(text)) {
      if (_specials.contains(word)) {
        n++;
        continue;
      }
      n += _cache.get(word, () {
        final chars = _toByteChars(word).split('');
        final pieces = chars.length == 1 ? chars : _bpe(chars, (a, b) => _ranks['$a\u0000$b']);
        return pieces.where(_vocab.containsKey).length;
      });
    }
    return n;
  }

  /// 照官网 splitWords：边扫边在特殊词树里找，找到完整的特殊词就单独成段，其余交给正则。
  List<String> _splitWords(String t) {
    final out = <String>[];
    final root = _tree;
    var pending = '', current = '';
    var node = root;
    _SpecialNode? matched;
    void flush() {
      if (pending.isNotEmpty) {
        for (final m in _split.allMatches(pending)) {
          out.add(m[0]!);
        }
        pending = '';
      }
      if (current.isNotEmpty) {
        out.add(current);
        current = '';
        node = root;
      }
    }

    var l = 0;
    while (l < t.length) {
      final c = t[l];
      _SpecialNode? next;
      for (final child in node.children) {
        if (child.char == c) {
          next = child;
          break;
        }
      }
      if (next != null) {
        node = next;
        current += c;
        l++;
      } else if (current.isEmpty) {
        pending += c;
        l++;
      } else if (matched != null) {
        final value = matched.value!;
        final rest = current.substring(value.length);
        current = value;
        l -= rest.length;
        matched = null;
        flush();
      } else {
        pending += current[0];
        l -= current.length - 1;
        current = '';
        node = root;
      }
      if (node.value != null && current == node.value) matched = node;
    }
    if (current.isNotEmpty) {
      if (matched?.value != null) {
        final rest = current.substring(matched!.value!.length);
        current = matched.value!;
        flush();
        pending = rest;
      } else {
        pending += current;
        current = '';
      }
    }
    flush();
    return out;
  }
}

class _SpecialNode {
  _SpecialNode(this.char);

  final String char;
  final children = <_SpecialNode>[];
  String? value;
}

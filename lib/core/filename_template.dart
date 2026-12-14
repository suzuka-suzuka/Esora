// 官网用户设置里的「自定义文件名模板」：{标记|过滤器:值} 的写法，照官网前端代码移植。
// 例如 `{prompt|first:40|pre:-}`、`{characters|max:2|join:&}`。
import '../l10n/language.dart';

const defaultFilenameTemplate = '{prompt} s-{seed}';

/// 模板写错了（官网也会在设置里提示「模板无效」）。
class FilenameTemplateError implements Exception {
  const FilenameTemplateError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 模板能用的信息。
class FilenameMeta {
  const FilenameMeta({
    this.prompt = '',
    this.seed,
    this.date,
    this.model,
    this.modelName,
    this.width,
    this.height,
    this.index,
    this.id,
    this.type = '',
    this.characters = const [],
  });

  final String prompt;
  final int? seed;
  final DateTime? date;

  /// 模型名（接口里的），例如 nai-diffusion-5-full。
  final String? model;

  /// 模型简称，例如 V5 Full。
  final String? modelName;
  final int? width;
  final int? height;

  /// 一批里的第几张，从 0 开始（模板里显示从 1 开始）。
  final int? index;
  final String? id;

  /// 生成方式：inpaint、enhanced、upscale 这些，普通生成是空的。
  final String type;

  /// 角色：有名字用名字，没有就用提示词的第一个标签。
  final List<({String? name, String prompt})> characters;
}

const _textFilters = {
  'first': _Arg.positiveInt,
  'last': _Arg.positiveInt,
  'words': _Arg.nonzeroInt,
  'tags': _Arg.nonzeroInt,
  'pre': _Arg.text,
  'suf': _Arg.text,
  'pad': _Arg.positiveInt,
  'lower': _Arg.none,
  'upper': _Arg.none,
};
const _characterFilters = {
  'max': _Arg.positiveInt,
  'at': _Arg.positiveInt,
  'each': _Arg.positiveInt,
  'join': _Arg.text,
  'full': _Arg.none,
};
const _tokens = {
  'prompt',
  'seed',
  'date',
  'time',
  'model',
  'modelname',
  'resolution',
  'width',
  'height',
  'index',
  'id',
  'type',
  'characters',
};

enum _Arg { none, text, positiveInt, nonzeroInt }

sealed class _Part {}

class _Text extends _Part {
  _Text(this.text);

  final String text;
}

class _Token extends _Part {
  _Token(this.name, this.filters);

  final String name;
  final List<({String name, String? arg})> filters;
}

int? _int(String? s) =>
    s != null && RegExp(r'^-?\d+$').hasMatch(s.trim()) ? int.parse(s.trim()) : null;

/// 检查模板，写错了抛 [FilenameTemplateError]。
void validateFilenameTemplate(String template) => _parse(template);

List<_Part> _parse(String template) {
  final parts = <_Part>[];
  var text = '';
  var i = 0;
  while (i < template.length) {
    final c = template[i];
    if (c == '{') {
      if (i + 1 < template.length && template[i + 1] == '{') {
        text += '{';
        i += 2;
        continue;
      }
      final end = template.indexOf('}', i);
      if (end < 0) throw FilenameTemplateError(tr.unclosedToken(i + 1));
      if (text.isNotEmpty) {
        parts.add(_Text(text));
        text = '';
      }
      parts.add(_parseToken(template.substring(i + 1, end)));
      i = end + 1;
      continue;
    }
    text += c;
    i++;
  }
  if (text.isNotEmpty) parts.add(_Text(text));
  return parts;
}

_Token _parseToken(String body) {
  final pieces = body.split('|');
  final name = pieces.first.trim();
  if (!_tokens.contains(name)) throw FilenameTemplateError(tr.unknownToken(name));
  final isCharacters = name == 'characters';
  var textStarted = !isCharacters;
  final filters = <({String name, String? arg})>[];
  for (final piece in pieces.skip(1)) {
    final colon = piece.indexOf(':');
    final fname = (colon < 0 ? piece : piece.substring(0, colon)).trim();
    final arg = colon < 0 ? null : piece.substring(colon + 1);
    final textKind = _textFilters[fname];
    final charKind = _characterFilters[fname];
    if (textKind == null && charKind == null) throw FilenameTemplateError(tr.unknownFilter(fname));
    if (textKind == null) {
      if (!isCharacters) throw FilenameTemplateError(tr.characterFilterOnly(fname));
      if (textStarted) {
        throw FilenameTemplateError(tr.characterFilterOrder(fname));
      }
    } else {
      textStarted = true;
    }
    switch (textKind ?? charKind!) {
      case _Arg.none:
        if (arg != null) throw FilenameTemplateError(tr.filterNoValue(fname));
      case _Arg.text:
        if (arg == null) throw FilenameTemplateError(tr.filterNeedsValue(fname, fname));
      case _Arg.positiveInt:
        final n = _int(arg);
        if (n == null || n <= 0) throw FilenameTemplateError(tr.filterPositive(fname));
      case _Arg.nonzeroInt:
        final n = _int(arg);
        if (n == null || n == 0) throw FilenameTemplateError(tr.filterNonzero(fname));
    }
    filters.add((name: fname, arg: arg));
  }
  return _Token(name, filters);
}

String _applyText(String value, ({String name, String? arg}) f) {
  final runes = value.runes.toList();
  final n = _int(f.arg);
  switch (f.name) {
    case 'first':
      return String.fromCharCodes(runes.take(n!));
    case 'last':
      return String.fromCharCodes(runes.skip((runes.length - n!).clamp(0, runes.length)));
    case 'words':
      final words = value.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
      return (n! > 0 ? words.take(n) : words.skip((words.length + n).clamp(0, words.length))).join(
        ' ',
      );
    case 'tags':
      final tags = value.split(',').map((t) => t.trim()).where((t) => t.isNotEmpty).toList();
      return (n! > 0 ? tags.take(n) : tags.skip((tags.length + n).clamp(0, tags.length))).join(
        ', ',
      );
    case 'pre':
      return value.isEmpty ? '' : (f.arg ?? '') + value;
    case 'suf':
      return value.isEmpty ? '' : value + (f.arg ?? '');
    case 'pad':
      return RegExp(r'^\d+$').hasMatch(value) ? value.padLeft(n!, '0') : value;
    case 'lower':
      return value.toLowerCase();
    case 'upper':
      return value.toUpperCase();
  }
  return value;
}

const _genderTags = {'girl', 'female', 'boy', 'male', '1girl', '1boy'};

String _characters(_Token token, List<({String? name, String prompt})> list) {
  int? max, at, each;
  var full = false;
  var join = '+';
  String? value;
  String names() {
    final a = at;
    final Iterable<({String? name, String prompt})> picked = a == null
        ? list.take(max ?? 3)
        : (a <= list.length ? [list[a - 1]] : const []);
    return picked
        .map((c) {
          String s;
          if (full) {
            s = c.prompt.trim();
          } else if (c.name != null) {
            s = c.name!;
          } else {
            final tags = c.prompt.split(',').map((t) => t.trim()).where((t) => t.isNotEmpty);
            s = tags.isEmpty
                ? ''
                : _genderTags.contains(tags.first.toLowerCase())
                ? tags.elementAtOrNull(1) ?? tags.first
                : tags.first;
          }
          final e = each;
          return e == null ? s : String.fromCharCodes(s.runes.take(e));
        })
        .where((s) => s.isNotEmpty)
        .join(join);
  }

  for (final f in token.filters) {
    if (value == null && !_textFilters.containsKey(f.name)) {
      switch (f.name) {
        case 'full':
          full = true;
        case 'max':
          max = _int(f.arg);
        case 'at':
          at = _int(f.arg);
        case 'each':
          each = _int(f.arg);
        case 'join':
          join = f.arg ?? '';
      }
      continue;
    }
    value ??= names();
    value = _applyText(value, f);
  }
  return value ?? names();
}

String _two(int n) => n.toString().padLeft(2, '0');

String _tokenValue(_Token token, FilenameMeta m) {
  if (token.name == 'characters') return _characters(token, m.characters);
  var value = switch (token.name) {
    'prompt' => m.prompt,
    'seed' => m.seed?.toString() ?? '',
    'date' => m.date == null ? '' : '${m.date!.year}-${_two(m.date!.month)}-${_two(m.date!.day)}',
    'time' =>
      m.date == null ? '' : '${_two(m.date!.hour)}-${_two(m.date!.minute)}-${_two(m.date!.second)}',
    'model' => m.model ?? '',
    'modelname' => m.modelName ?? m.model ?? '',
    'resolution' => m.width != null && m.height != null ? '${m.width}x${m.height}' : '',
    'width' => m.width?.toString() ?? '',
    'height' => m.height?.toString() ?? '',
    'index' => m.index == null ? '' : '${m.index! + 1}',
    'id' => m.id ?? '',
    'type' => m.type,
    _ => '',
  };
  // 官网：提示词没用截取类过滤器时最多取 80 个字。
  if (token.name == 'prompt' &&
      !token.filters.any((f) => const {'first', 'last', 'words', 'tags'}.contains(f.name))) {
    value = String.fromCharCodes(value.runes.take(80));
  }
  for (final f in token.filters) {
    value = _applyText(value, f);
  }
  return value;
}

String _sanitize(String name) {
  var out = name.replaceAll(RegExp(r'[\n\r"%*/:<>?\\|]'), '_').trim();
  if (out.runes.length > 180) out = String.fromCharCodes(out.runes.take(180)).trim();
  return out;
}

/// 按模板生成文件名（不含扩展名）。模板写错时抛 [FilenameTemplateError]。
String renderFilename(String template, FilenameMeta meta) {
  final out = StringBuffer();
  for (final part in _parse(template)) {
    out.write(switch (part) {
      _Text(:final text) => text,
      final _Token t => _tokenValue(t, meta),
    });
  }
  return _sanitize(out.toString());
}

/// 官网默认的下载文件名：提示词前 80 个字加「 s-种子」。
String defaultDownloadName(String prompt, int seed, [String? suffix]) {
  final head = String.fromCharCodes(prompt.runes.take(80));
  return '$head s-$seed${suffix == null ? '' : ' ($suffix)'}'.replaceAll(
    RegExp(r'["%*/:<>?\\|]'),
    '_',
  );
}

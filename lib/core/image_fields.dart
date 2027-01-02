import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'png_metadata.dart';

/// NovelAI 藏在透明度最低位里的参数以这几个字开头，从左上角起一列一列往右排。
final _mark = ascii.encode('stealth_pngcomp');

/// 官网不解超过这么多像素的图。
const _maxPixels = 1 << 24;

/// 图里的生成参数（Software、Source、Comment 这些字段），没有时返回空表。
///
/// 照官网的顺序找：PNG 文字块、EXIF 备注、透明度最低位，前一处没有才看下一处。
/// 转发、压缩、另存常把文字块丢掉，后两处还在。
Map<String, String> readImageFields(Uint8List bytes) {
  final written = _writtenFields(bytes);
  return _mayHide(written, bytes) ? {...written, ..._hiddenFields(bytes)} : written;
}

/// 和 [readImageFields] 一样，只是要解码整张图时放到后台。
Future<Map<String, String>> loadImageFields(Uint8List bytes) async {
  final written = _writtenFields(bytes);
  if (!_mayHide(written, bytes)) return written;
  return {...written, ...await Isolate.run(() => _hiddenFields(bytes))};
}

Map<String, String> _writtenFields(Uint8List bytes) {
  final text = readPngText(bytes);
  return text.containsKey('Comment') ? text : {...text, ..._exifFields(bytes)};
}

/// JPEG、WebP、PNG 都把 EXIF 存成一整块不压缩的 TIFF，直接找它的开头，不用按格式分别拆。
Map<String, String> _exifFields(Uint8List b) {
  for (var i = 0; i + 8 <= b.length; i++) {
    final little = b[i] == 0x49 && b[i + 1] == 0x49 && b[i + 2] == 0x2A && b[i + 3] == 0;
    final big = b[i] == 0x4D && b[i + 1] == 0x4D && b[i + 2] == 0 && b[i + 3] == 0x2A;
    if (!little && !big) continue;
    final comment = _userComment(Uint8List.sublistView(b, i), little ? Endian.little : Endian.big);
    if (comment == null) continue;
    final fields = _fieldsFrom(_decodeComment(comment));
    if (fields.isNotEmpty) return fields;
  }
  return const {};
}

/// TIFF 里的 UserComment（0x9286），在 Exif 子目录（0x8769）里。
Uint8List? _userComment(Uint8List tiff, Endian endian) {
  final view = ByteData.sublistView(tiff);
  int? entry(int dir, int tag) {
    if (dir + 2 > tiff.length) return null;
    final end = min(dir + 2 + view.getUint16(dir, endian) * 12, tiff.length - 11);
    for (var at = dir + 2; at < end; at += 12) {
      if (view.getUint16(at, endian) == tag) return at;
    }
    return null;
  }

  final exif = entry(view.getUint32(4, endian), 0x8769);
  if (exif == null) return null;
  final at = entry(view.getUint32(exif + 8, endian), 0x9286);
  if (at == null) return null;
  final start = view.getUint32(at + 8, endian);
  final end = start + view.getUint32(at + 4, endian);
  return end <= tiff.length ? Uint8List.sublistView(tiff, start, end) : null;
}

/// UserComment 前 8 个字节写着编码。UTF-16 没有字节序标记时按大端。
String _decodeComment(Uint8List comment) {
  final code = latin1.decode(Uint8List.sublistView(comment, 0, min(8, comment.length)));
  final known = const {'UNICODE\x00', 'ASCII\x00\x00\x00', '\x00\x00\x00\x00\x00\x00\x00\x00'};
  final body = known.contains(code) ? Uint8List.sublistView(comment, 8) : comment;
  if (code != 'UNICODE\x00') return utf8.decode(body, allowMalformed: true);
  final little = body.length > 1 && body[0] == 0xFF && body[1] == 0xFE;
  final marked = little || body.length > 1 && body[0] == 0xFE && body[1] == 0xFF;
  final view = ByteData.sublistView(body);
  return String.fromCharCodes([
    for (var i = marked ? 2 : 0; i + 1 < body.length; i += 2)
      view.getUint16(i, little ? Endian.little : Endian.big),
  ]);
}

/// 字段的 JSON：只留文字的项。读不懂时返回空表。
Map<String, String> _fieldsFrom(String json) {
  try {
    final data = jsonDecode(json.replaceAll('\x00', ''));
    return {
      if (data is Map<String, Object?>)
        for (final e in data.entries)
          if (e.value case final String value) e.key: value,
    };
  } on FormatException {
    return const {};
  }
}

/// Comment 里的 JSON。和官网一样：Software 写着 NovelAI、Comment 能读才算，不然返回 null。
Map<String, Object?>? naiComment(Map<String, String> fields) {
  if (!(fields['Software'] ?? '').contains('NovelAI')) return null;
  try {
    final data = jsonDecode(fields['Comment'] ?? '');
    return data is Map<String, Object?> ? data : null;
  } on FormatException {
    return null;
  }
}

/// 要不要解码整张图去找藏起来的参数。
bool _mayHide(Map<String, String> written, Uint8List b) {
  if (written.containsKey('Comment')) return false;
  if (b.length > 33 && b[0] == 0x89 && b[1] == 0x50) return _pngHasMark(b);
  if (b.length < 16 || latin1.decode(Uint8List.sublistView(b, 8, 12)) != 'WEBP') return false;
  try {
    final info = img.WebPDecoder().startDecode(b);
    return info is img.WebPInfo && info.hasAlpha && info.width * info.height <= _maxPixels;
  } catch (_) {
    return false; // 坏图抛的不一定是 Exception
  }
}

/// 开头的标记正好在第一列，只解压用得到的那些行，普通的图不用整张解码。
bool _pngHasMark(Uint8List b) {
  final view = ByteData.sublistView(b);
  final width = view.getUint32(16), height = view.getUint32(20);
  final channels = switch (b[25]) {
    4 => 2,
    6 => 4,
    _ => 0,
  };
  if (channels == 0 || b[24] != 8 || width * height > _maxPixels) return false;
  final rows = _mark.length * 8;
  // 隔行扫描或者太矮的图，第一列放不下或者不按顺序排，只能整张解。
  if (b[28] != 0 || height < rows) return true;

  final stride = 1 + width * channels;
  final data = BytesBuilder(copy: false);
  final inflate = RawZLibFilter.inflateFilter();
  try {
    for (var pos = 8; pos + 12 <= b.length && data.length < rows * stride;) {
      final end = pos + 8 + view.getUint32(pos);
      if (end > b.length) break;
      if (latin1.decode(Uint8List.sublistView(b, pos + 4, pos + 8)) == 'IDAT') {
        inflate.process(b, pos + 8, end);
        while (data.length < rows * stride) {
          final out = inflate.processed(flush: false);
          if (out == null) break;
          data.add(out);
        }
      }
      pos = end + 4;
    }
  } on FormatException {
    return false;
  }
  final raw = data.takeBytes();
  if (raw.length < rows * stride) return false;
  // 一行的第一个像素左边没有东西，还原时只看上一行：Sub 等于原值，Up 和 Paeth 加上面，Average 加一半。
  var above = 0;
  for (var y = 0; y < rows; y++) {
    final at = y * stride;
    above =
        (raw[at + channels] +
            switch (raw[at]) {
              2 || 4 => above,
              3 => above >> 1,
              _ => 0,
            }) &
        0xFF;
    if (above & 1 != _mark[y >> 3] >> (7 - y % 8) & 1) return false;
  }
  return true;
}

/// 透明度最低位里的参数：标记、4 字节长度（按位算）、gzip 压缩的 JSON。
Map<String, String> _hiddenFields(Uint8List bytes) {
  try {
    final image = img.decodeImage(bytes, frame: 0);
    if (image == null) return const {};
    final pixels = image.toUint8List();
    final w = image.width, h = image.height, channels = image.numChannels;
    var at = 0;
    Uint8List? read(int length) {
      if (at + length * 8 > w * h) return null;
      final out = Uint8List(length);
      for (var i = 0; i < length * 8; i++, at++) {
        final alpha = pixels[(at % h * w + at ~/ h) * channels + channels - 1];
        out[i >> 3] = out[i >> 3] << 1 | alpha & 1;
      }
      return out;
    }

    final mark = read(_mark.length);
    if (mark == null || ascii.decode(mark, allowInvalid: true) != 'stealth_pngcomp') {
      return const {};
    }
    final size = read(4);
    if (size == null) return const {};
    final data = read(ByteData.sublistView(size).getUint32(0) ~/ 8);
    if (data == null) return const {};
    return _fieldsFrom(utf8.decode(gzip.decode(data), allowMalformed: true));
  } catch (_) {
    return const {}; // 坏图抛的不一定是 Exception
  }
}

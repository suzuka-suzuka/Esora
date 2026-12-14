import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;

import '../l10n/language.dart';

const _pngSignature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

/// 读出 PNG 里的文字块（tEXt / iTXt）。不是 PNG 或读不懂时返回空表。
Map<String, String> readPngText(Uint8List bytes) {
  if (bytes.length < 8) return const {};
  for (var i = 0; i < 8; i++) {
    if (bytes[i] != _pngSignature[i]) return const {};
  }
  final view = ByteData.sublistView(bytes);
  final out = <String, String>{};
  var pos = 8;
  while (pos + 8 <= bytes.length) {
    final length = view.getUint32(pos);
    final type = String.fromCharCodes(bytes, pos + 4, pos + 8);
    final start = pos + 8;
    final end = start + length;
    if (end + 4 > bytes.length) break;
    if (type == 'tEXt' || type == 'iTXt') {
      final entry = _readTextChunk(type, Uint8List.sublistView(bytes, start, end));
      if (entry != null) out[entry.key] = entry.value;
    } else if (type == 'IEND') {
      break;
    }
    pos = end + 4; // 跳过 CRC
  }
  return out;
}

/// 从文件读 PNG 的尺寸和文字块：只读各块的头和文字块，图像数据（IDAT）直接跳过，大图也很快。
/// 不是 PNG 或读不了时返回 null。
({int width, int height, Map<String, String> text})? readPngInfo(String path) {
  RandomAccessFile? file;
  try {
    file = File(path).openSync();
    final length = file.lengthSync();
    final signature = file.readSync(8);
    if (signature.length < 8 || !_isPng(signature)) return null;
    var width = 0;
    var height = 0;
    final text = <String, String>{};
    var pos = 8;
    while (pos + 8 <= length) {
      final head = file.readSync(8);
      if (head.length < 8) break;
      final size = ByteData.sublistView(head).getUint32(0);
      final type = String.fromCharCodes(head, 4, 8);
      final next = pos + 8 + size + 4;
      if (next > length) break;
      if (type == 'IHDR' && size >= 8) {
        final data = ByteData.sublistView(file.readSync(8));
        width = data.getUint32(0);
        height = data.getUint32(4);
      } else if ((type == 'tEXt' || type == 'iTXt') && size < 16 << 20) {
        final entry = _readTextChunk(type, file.readSync(size));
        if (entry != null) text[entry.key] = entry.value;
      } else if (type == 'IEND') {
        break;
      }
      pos = next;
      file.setPositionSync(pos);
    }
    return (width: width, height: height, text: text);
  } on FileSystemException {
    return null;
  } finally {
    file?.closeSync();
  }
}

/// 往 PNG 里写文字块（tEXt）：同名的旧块先去掉，新块放在 IEND 前。不是 PNG 时抛 [FormatException]。
Uint8List writePngText(Uint8List png, Map<String, String> entries) {
  if (png.length < 8 || !_isPng(png)) throw FormatException(tr.invalidPng);
  final view = ByteData.sublistView(png);
  final out = BytesBuilder(copy: false)..add(png.sublist(0, 8));
  var pos = 8;
  while (pos + 8 <= png.length) {
    final length = view.getUint32(pos);
    final type = String.fromCharCodes(png, pos + 4, pos + 8);
    final end = pos + 8 + length + 4;
    if (end > png.length) break;
    if (type == 'IEND') {
      for (final e in entries.entries) {
        out.add(_chunk('tEXt', [...latin1.encode(e.key), 0, ...utf8.encode(e.value)]));
      }
      out.add(png.sublist(pos, end));
      return out.takeBytes();
    }
    final keep = switch (type) {
      'tEXt' || 'iTXt' => !entries.containsKey(
        _readTextChunk(type, Uint8List.sublistView(png, pos + 8, end - 4))?.key,
      ),
      _ => true,
    };
    if (keep) out.add(png.sublist(pos, end));
    pos = end;
  }
  throw FormatException(tr.incompletePng);
}

bool _isPng(Uint8List bytes) {
  for (var i = 0; i < 8; i++) {
    if (bytes[i] != _pngSignature[i]) return false;
  }
  return true;
}

Uint8List _chunk(String type, List<int> data) {
  final body = [...ascii.encode(type), ...data];
  final head = ByteData(4)..setUint32(0, data.length);
  final crc = ByteData(4)..setUint32(0, getCrc32(body));
  return Uint8List.fromList([...head.buffer.asUint8List(), ...body, ...crc.buffer.asUint8List()]);
}

MapEntry<String, String>? _readTextChunk(String type, Uint8List data) {
  final zero = data.indexOf(0);
  if (zero <= 0) return null;
  final key = latin1.decode(data.sublist(0, zero));
  if (type == 'tEXt') {
    // 规范是 Latin-1，但 NovelAI 写进去的 JSON 是 UTF-8。
    return MapEntry(key, utf8.decode(data.sublist(zero + 1), allowMalformed: true));
  }
  // iTXt：关键字\0 压缩标志 压缩方法 语言\0 翻译关键字\0 正文
  if (zero + 3 > data.length) return null;
  final compressed = data[zero + 1] == 1;
  final langEnd = data.indexOf(0, zero + 3);
  if (langEnd < 0) return null;
  final keyEnd = data.indexOf(0, langEnd + 1);
  if (keyEnd < 0) return null;
  var text = data.sublist(keyEnd + 1);
  if (compressed) {
    try {
      text = Uint8List.fromList(zlib.decode(text));
    } on FormatException {
      return null;
    }
  }
  return MapEntry(key, utf8.decode(text, allowMalformed: true));
}

/// NovelAI 写在图里的生成参数（Comment 块的 JSON）。
Map<String, Object?>? readNovelAiComment(Uint8List bytes) {
  final comment = readPngText(bytes)['Comment'];
  if (comment == null) return null;
  try {
    final data = jsonDecode(comment);
    return data is Map<String, Object?> ? data : null;
  } on FormatException {
    return null;
  }
}

/// 图里记录的种子；批量生成时每张不一样。
int? seedFromPng(Uint8List bytes) {
  final seed = readNovelAiComment(bytes)?['seed'];
  return seed is num ? seed.toInt() : null;
}

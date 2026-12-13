import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'android_bridge.dart';

/// 把密钥这类东西加密成一段文本，再写进设置文件。
abstract interface class SecretBox {
  /// 加密，返回能写进 JSON 的文本；加密失败时返回 null。
  Future<String?> seal(String plain);

  /// 解开 [seal] 的结果；解不开（换了电脑或账户、重装过、内容被改过）时返回 null。
  Future<String?> open(String sealed);

  /// 这个平台用哪种：Windows 用 DPAPI，Android 用 Keystore；别的平台返回 null（明文保存）。
  static SecretBox? platform() => Platform.isWindows
      ? DpapiSecretBox()
      : Platform.isAndroid
      ? const KeystoreSecretBox()
      : null;
}

/// Android Keystore：密钥生成在系统的密钥库里，拿不出来；设置文件被拷走也解不开。
/// 卸载重装后密钥库里的密钥没了，以前存的解不开，要重新填。
final class KeystoreSecretBox implements SecretBox {
  const KeystoreSecretBox();

  @override
  Future<String?> seal(String plain) => AndroidBridge.seal(plain);

  @override
  Future<String?> open(String sealed) => AndroidBridge.open(sealed);
}

/// Windows 的数据保护接口（DPAPI，CryptProtectData）：用当前 Windows 账户的登录凭据加密，
/// 只有同一台电脑上的同一个账户能解开。设置文件被拷走、发给别人，里面的密钥也读不出来。
final class DpapiSecretBox implements SecretBox {
  /// CRYPTPROTECT_UI_FORBIDDEN：不弹任何系统窗口。
  static const _uiForbidden = 0x1;

  /// 附加的熵：别的程序不带这段就解不开（同一账户下的程序知道这段也能解，挡的是顺手读）。
  static final _entropy = utf8.encode('Esora settings v1');

  static final _crypt32 = DynamicLibrary.open('crypt32.dll');
  static final _protect = _crypt32.lookupFunction<_CryptNative, _CryptDart>('CryptProtectData');
  static final _unprotect = _crypt32.lookupFunction<_CryptNative, _CryptDart>('CryptUnprotectData');
  static final _localFree = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>(
        'LocalFree',
      );

  @override
  Future<String?> seal(String plain) async => sealSync(plain);

  @override
  Future<String?> open(String sealed) async => openSync(sealed);

  String? sealSync(String plain) {
    final bytes = _run(_protect, utf8.encode(plain));
    return bytes == null ? null : base64Encode(bytes);
  }

  String? openSync(String sealed) {
    final Uint8List input;
    try {
      input = base64Decode(sealed);
    } on FormatException {
      return null;
    }
    final bytes = _run(_unprotect, input);
    if (bytes == null) return null;
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return null;
    }
  }

  /// 调一次 CryptProtectData / CryptUnprotectData，把结果拷出来、释放系统分配的内存。
  static Uint8List? _run(_CryptDart call, List<int> input) => using((arena) {
    final output = arena<_DataBlob>();
    final ok = call(
      _blob(arena, input),
      nullptr,
      _blob(arena, _entropy),
      nullptr,
      nullptr,
      _uiForbidden,
      output,
    );
    if (ok == 0) return null;
    try {
      return Uint8List.fromList(output.ref.pbData.asTypedList(output.ref.cbData));
    } finally {
      _localFree(output.ref.pbData.cast());
    }
  });

  static Pointer<_DataBlob> _blob(Arena arena, List<int> bytes) {
    final data = arena<Uint8>(bytes.isEmpty ? 1 : bytes.length);
    data.asTypedList(bytes.length).setAll(0, bytes);
    return arena<_DataBlob>()
      ..ref.cbData = bytes.length
      ..ref.pbData = data;
  }
}

/// DATA_BLOB。
final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;

  external Pointer<Uint8> pbData;
}

/// 两个函数参数一样（第二个参数一个是说明文字、一个是取说明文字的指针，都传空）。
typedef _CryptNative = Int32 Function(
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<_DataBlob>,
);
typedef _CryptDart = int Function(
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<_DataBlob>,
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<_DataBlob>,
);

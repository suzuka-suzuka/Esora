import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../l10n/language.dart';

/// 联网时走不走代理。
enum ProxyMode {
  system,
  none,
  manual;

  String get label => switch (this) {
    ProxyMode.system => tr.followSystem,
    ProxyMode.none => tr.noProxy,
    ProxyMode.manual => tr.manualProxy,
  };
}

/// 一个 HTTP 代理服务器。Dart 只支持 HTTP 代理，不支持 SOCKS。
class ProxyServer {
  const ProxyServer(this.host, this.port, {this.username, this.password});

  final String host;
  final int port;
  final String? username;
  final String? password;

  /// 显示用，不带密码：`127.0.0.1:7890`。
  String get label => host.contains(':') ? '[$host]:$port' : '$host:$port';

  /// `HttpClient.findProxy` 要的写法。
  String get directive => username == null ? 'PROXY $label' : 'PROXY $username:$password@$label';

  static final _address = RegExp(r'^(?:(.*)@)?(\[[0-9A-Fa-f:.]+\]|[^\s:@/\[\]]+):(\d{1,5})$');

  /// 把用户填的代理地址整理好：`127.0.0.1:7890`、`http://127.0.0.1:7890`、
  /// `http://用户名:密码@主机:端口` 都行。格式不对时抛 [FormatException]，消息可直接显示给用户。
  static ProxyServer parse(String text) {
    var value = text.trim();
    if (value.isEmpty) throw FormatException(tr.missingProxy);
    final scheme = RegExp(r'^([A-Za-z][A-Za-z0-9+.-]*)://').firstMatch(value);
    if (scheme != null) {
      final name = scheme.group(1)!.toLowerCase();
      if (name.startsWith('socks')) {
        throw FormatException(tr.socksUnsupported);
      }
      if (name != 'http') throw FormatException(tr.httpOnly);
      value = value.substring(scheme.end);
    }
    value = value.replaceFirst(RegExp(r'/+$'), '');
    final match = _address.firstMatch(value);
    if (match == null) {
      throw FormatException(
        RegExp(r':\d+$').hasMatch(value) ? tr.invalidProxy : tr.proxyPortRequired,
      );
    }
    final port = int.parse(match.group(3)!);
    if (port < 1 || port > 65535) throw FormatException(tr.invalidProxyPort);
    var host = match.group(2)!;
    if (host.startsWith('[')) host = host.substring(1, host.length - 1);
    final userInfo = match.group(1);
    if (userInfo == null) return ProxyServer(host, port);
    final colon = userInfo.indexOf(':');
    if (colon <= 0 || colon == userInfo.length - 1) {
      throw FormatException(tr.proxyCredentials);
    }
    String decode(String s) {
      try {
        return Uri.decodeComponent(s);
      } on ArgumentError {
        return s;
      }
    }

    final username = decode(userInfo.substring(0, colon));
    final password = decode(userInfo.substring(colon + 1));
    if ('$username$password'.contains(';') || username.contains(':')) {
      throw FormatException(tr.proxyInvalidCharacters);
    }
    return ProxyServer(host, port, username: username, password: password);
  }

  @override
  bool operator ==(Object other) =>
      other is ProxyServer &&
      other.host == host &&
      other.port == port &&
      other.username == username &&
      other.password == password;

  @override
  int get hashCode => Object.hash(host, port, username, password);

  @override
  String toString() => label;
}

/// 系统代理：Windows「设置 → 网络和 Internet → 代理 → 手动设置代理」那一项。
/// Clash、v2rayN 这些软件打开「系统代理」时改的就是它。
class SystemProxy {
  const SystemProxy({this.servers = const {}, this.bypass = const [], this.autoConfig = false});

  /// 协议 → 代理。键是 `http`、`https`，或 `*`（所有协议共用一个）。
  final Map<String, ProxyServer> servers;

  /// 「请勿对以下条目开头的地址使用代理服务器」：可以带 `*` 通配，`<local>` 指不带点的主机名。
  final List<String> bypass;

  /// 系统开着「使用设置脚本」（PAC）。Esora 读不了脚本，只能按没有代理处理。
  final bool autoConfig;

  bool get isEmpty => servers.isEmpty;

  /// 访问 [uri] 时用哪个代理；直连时返回 null。
  ProxyServer? serverFor(Uri uri) {
    if (servers.isEmpty || _bypassed(uri.host)) return null;
    return servers[uri.scheme] ?? servers['*'];
  }

  bool _bypassed(String host) {
    for (final rule in bypass) {
      if (rule == '<local>') {
        if (!host.contains('.') && !host.contains(':')) return true;
        continue;
      }
      final pattern = rule.split('*').map(RegExp.escape).join('.*');
      if (RegExp('^$pattern\$', caseSensitive: false).hasMatch(host)) return true;
    }
    return false;
  }

  /// 从注册表里的几个值拼出来：`ProxyEnable`、`ProxyServer`、`ProxyOverride`、`AutoConfigURL`。
  ///
  /// `ProxyServer` 可以是 `127.0.0.1:7890`（所有协议共用），也可以按协议分开写
  /// `http=127.0.0.1:7890;https=127.0.0.1:7890;socks=127.0.0.1:7891`（SOCKS 用不了，跳过）。
  factory SystemProxy.fromRegistry({
    required bool enabled,
    String? server,
    String? override,
    String? autoConfigUrl,
  }) {
    final autoConfig = autoConfigUrl != null && autoConfigUrl.trim().isNotEmpty;
    if (!enabled || server == null || server.trim().isEmpty) {
      return SystemProxy(autoConfig: autoConfig);
    }
    final servers = <String, ProxyServer>{};
    for (final part in server.split(';')) {
      final entry = part.trim();
      if (entry.isEmpty) continue;
      final eq = entry.indexOf('=');
      final scheme = eq < 0 ? '*' : entry.substring(0, eq).trim().toLowerCase();
      if (scheme != '*' && scheme != 'http' && scheme != 'https') continue;
      try {
        servers[scheme] = ProxyServer.parse(eq < 0 ? entry : entry.substring(eq + 1));
      } on FormatException {
        // 写坏的那一项跳过。
      }
    }
    return SystemProxy(
      servers: servers,
      bypass: [
        for (final rule in (override ?? '').split(';'))
          if (rule.trim().isNotEmpty) rule.trim(),
      ],
      autoConfig: autoConfig,
    );
  }

  /// 现在的系统代理。Windows 读注册表（每次几微秒，所以每个请求现读，开关代理软件不用重启）；
  /// 别的平台和读不到时当没有。
  static SystemProxy read() {
    if (!Platform.isWindows) return const SystemProxy();
    try {
      return _readWindows();
    } on Object {
      return const SystemProxy();
    }
  }

  static SystemProxy _readWindows() {
    const key = r'Software\Microsoft\Windows\CurrentVersion\Internet Settings';
    return SystemProxy.fromRegistry(
      enabled: (_Registry.dword(key, 'ProxyEnable') ?? 0) != 0,
      server: _Registry.string(key, 'ProxyServer'),
      override: _Registry.string(key, 'ProxyOverride'),
      autoConfigUrl: _Registry.string(key, 'AutoConfigURL'),
    );
  }
}

/// 访问 [uri] 时走哪个代理；直连时返回 null。
///
/// 本机地址（localhost、127.x、::1）总是直连。手动设置时地址填错抛 [FormatException]。
/// 跟随系统时，系统没设代理就看环境变量 `HTTPS_PROXY` / `HTTP_PROXY` / `NO_PROXY`。
ProxyServer? proxyFor(
  Uri uri,
  ProxyMode mode,
  String address, {
  SystemProxy Function() system = SystemProxy.read,
  Map<String, String>? environment,
}) {
  if (isLoopbackHost(uri.host)) return null;
  switch (mode) {
    case ProxyMode.none:
      return null;
    case ProxyMode.manual:
      return ProxyServer.parse(address);
    case ProxyMode.system:
      final proxy = system();
      if (!proxy.isEmpty) return proxy.serverFor(uri);
      final directive = HttpClient.findProxyFromEnvironment(uri, environment: environment);
      if (!directive.startsWith('PROXY ')) return null;
      try {
        return ProxyServer.parse(directive.substring(6).split(';').first);
      } on FormatException {
        return null;
      }
  }
}

/// 本机地址：localhost、127.x、::1。这些总是直连。
bool isLoopbackHost(String host) {
  final h = host.toLowerCase();
  return h == 'localhost' ||
      h.endsWith('.localhost') ||
      h == '::1' ||
      h == '[::1]' ||
      RegExp(r'^127\.\d+\.\d+\.\d+$').hasMatch(h);
}

/// 按代理设置联网的 HTTP 客户端。连不上时错误信息里带上走的是哪个代理。
class ProxyHttpClient extends http.BaseClient {
  ProxyHttpClient({
    this.mode = ProxyMode.system,
    this.address = '',
    this.system = SystemProxy.read,
    Duration idleTimeout = const Duration(minutes: 10),
  }) {
    _inner = IOClient(
      HttpClient()
        // 空闲的连接留一会儿（默认 15 秒就断，下一次又要重新握手）。
        ..idleTimeout = idleTimeout
        ..findProxy = (uri) => _route(uri)?.directive ?? 'DIRECT',
    );
  }

  final ProxyMode mode;
  final String address;

  /// 读系统代理（测试里换成假的）。
  final SystemProxy Function() system;
  late final IOClient _inner;

  ProxyServer? _route(Uri uri) => proxyFor(uri, mode, address, system: system);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final ProxyServer? via;
    try {
      via = _route(request.url);
    } on FormatException catch (e) {
      throw http.ClientException(tr.proxyError(e.message), request.url);
    }
    try {
      return await _inner.send(request);
    } on http.ClientException catch (e) {
      if (via == null) rethrow;
      throw http.ClientException(tr.proxyConnectionError(e.message.trim(), via.label), e.uri);
    }
  }

  @override
  void close() => _inner.close();
}

/// 读当前用户注册表的几个值（Windows 的 RegGetValueW）。
abstract final class _Registry {
  /// HKEY_CURRENT_USER：句柄值是符号扩展后的 0x80000001。
  static final _hkcu = 0x80000001.toSigned(32);
  static const _rrfRtRegSz = 0x00000002;
  static const _rrfRtRegDword = 0x00000010;

  static final _regGetValue = DynamicLibrary.open('advapi32.dll')
      .lookupFunction<
        Int32 Function(
          IntPtr,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Uint32,
          Pointer<Uint32>,
          Pointer<Void>,
          Pointer<Uint32>,
        ),
        int Function(
          int,
          Pointer<Utf16>,
          Pointer<Utf16>,
          int,
          Pointer<Uint32>,
          Pointer<Void>,
          Pointer<Uint32>,
        )
      >('RegGetValueW');

  static String? string(String key, String name) => using((arena) {
    final subKey = key.toNativeUtf16(allocator: arena);
    final value = name.toNativeUtf16(allocator: arena);
    final size = arena<Uint32>();
    if (_regGetValue(_hkcu, subKey, value, _rrfRtRegSz, nullptr, nullptr, size) != 0) {
      return null;
    }
    final data = arena<Uint16>(size.value ~/ 2 + 1);
    if (_regGetValue(_hkcu, subKey, value, _rrfRtRegSz, nullptr, data.cast(), size) != 0) {
      return null;
    }
    return data.cast<Utf16>().toDartString();
  });

  static int? dword(String key, String name) => using((arena) {
    final data = arena<Uint32>();
    final size = arena<Uint32>()..value = 4;
    final result = _regGetValue(
      _hkcu,
      key.toNativeUtf16(allocator: arena),
      name.toNativeUtf16(allocator: arena),
      _rrfRtRegDword,
      nullptr,
      data.cast(),
      size,
    );
    return result == 0 ? data.value : null;
  });
}

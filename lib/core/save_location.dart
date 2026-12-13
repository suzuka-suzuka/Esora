import 'dart:io';

import 'package:file_selector/file_selector.dart';

import 'android_bridge.dart';

/// 「另存为」选位置：桌面上弹系统的保存框，返回选的路径，取消时返回 null。
///
/// Android 没有保存框，直接存进系统的「下载」文件夹，重名时加序号。
Future<String?> chooseSaveLocation({
  required String suggestedName,
  List<XTypeGroup> acceptedTypeGroups = const [],
}) async {
  if (Platform.isAndroid) {
    final dir = await AndroidBridge.downloadsDir();
    return dir == null ? null : freeFilePath(dir, suggestedName);
  }
  final location = await getSaveLocation(
    suggestedName: suggestedName,
    acceptedTypeGroups: acceptedTypeGroups,
  );
  return location?.path;
}

/// 选一个文件夹来存几个文件：桌面上弹选文件夹的框；Android 上是「下载」文件夹。
Future<String?> chooseSaveFolder({String? confirmButtonText}) async {
  if (Platform.isAndroid) return AndroidBridge.downloadsDir();
  return getDirectoryPath(confirmButtonText: confirmButtonText);
}

/// 能不能让用户挑一个文件夹来读（图库加文件夹）。Android 的选文件夹框给的不是普通路径，先不支持。
bool get canPickFolders => !Platform.isAndroid;

/// 存好以后：Android 上让系统马上看到这个文件（下载、相册里能找到）。
Future<void> savedFile(String path) async {
  if (Platform.isAndroid) await AndroidBridge.scanFiles([path]);
}

/// [dir] 里叫 [name] 的文件；已经有了就加 ` (2)`、` (3)`……
String freeFilePath(String dir, String name) {
  final sep = Platform.pathSeparator;
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  var path = '$dir$sep$name';
  for (var i = 2; File(path).existsSync(); i++) {
    path = '$dir$sep$stem ($i)$ext';
  }
  return path;
}

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'android_bridge.dart';

/// 把文件移到回收站，返回没移走的文件。
///
/// Windows 上调系统的 SHFileOperationW（和资源管理器里按 Delete 一样，能从回收站还原）；
/// 文件所在的盘没有回收站时系统会先问一句，不会悄悄彻底删除。Android 上移到系统回收站
/// （相册里能还原），系统会先让用户确认。别的系统没有统一的回收站，直接删除。
Future<List<String>> moveToRecycleBin(List<String> paths) async {
  if (paths.isEmpty) return const [];
  if (Platform.isWindows) return Isolate.run(() => _recycleWindows(paths));
  if (Platform.isAndroid) return AndroidBridge.trash(paths);
  final failed = <String>[];
  for (final p in paths) {
    try {
      await File(p).delete();
    } on FileSystemException {
      failed.add(p);
    }
  }
  return failed;
}

/// SHFILEOPSTRUCTW（64 位下按默认对齐）。
final class _FileOp extends Struct {
  @IntPtr()
  external int hwnd;
  @Uint32()
  external int wFunc;
  external Pointer<Uint16> pFrom;
  external Pointer<Uint16> pTo;
  @Uint16()
  external int fFlags;
  @Int32()
  external int fAnyOperationsAborted;
  external Pointer<Void> hNameMappings;
  external Pointer<Uint16> lpszProgressTitle;
}

const _foDelete = 0x0003;
const _fofSilent = 0x0004;
const _fofNoConfirmation = 0x0010;
const _fofAllowUndo = 0x0040;
const _fofNoErrorUi = 0x0400;
const _fofWantNukeWarning = 0x4000;
const _heapZeroMemory = 0x00000008;

List<String> _recycleWindows(List<String> all) {
  // 有一个文件不存在时系统会整批不动，所以只传还在的。
  final paths = [
    for (final p in all)
      if (File(p).existsSync()) p,
  ];
  if (paths.isEmpty) return const [];
  final kernel = DynamicLibrary.open('kernel32.dll');
  final shell = DynamicLibrary.open('shell32.dll');
  final getProcessHeap = kernel.lookupFunction<IntPtr Function(), int Function()>('GetProcessHeap');
  final heapAlloc = kernel
      .lookupFunction<
        Pointer<Void> Function(IntPtr, Uint32, IntPtr),
        Pointer<Void> Function(int, int, int)
      >('HeapAlloc');
  final heapFree = kernel
      .lookupFunction<
        Int32 Function(IntPtr, Uint32, Pointer<Void>),
        int Function(int, int, Pointer<Void>)
      >('HeapFree');
  final fileOperation = shell
      .lookupFunction<Int32 Function(Pointer<_FileOp>), int Function(Pointer<_FileOp>)>(
        'SHFileOperationW',
      );

  // 几个路径用 \0 隔开，最后再多一个 \0；回收站要求完整路径。
  final units = <int>[
    for (final p in paths) ...[...File(p).absolute.path.codeUnits, 0],
    0,
  ];
  final heap = getProcessHeap();
  final text = heapAlloc(heap, _heapZeroMemory, units.length * 2).cast<Uint16>();
  final op = heapAlloc(heap, _heapZeroMemory, sizeOf<_FileOp>()).cast<_FileOp>();
  if (text == nullptr || op == nullptr) {
    if (text != nullptr) heapFree(heap, 0, text.cast());
    if (op != nullptr) heapFree(heap, 0, op.cast());
    return paths;
  }
  try {
    text.asTypedList(units.length).setAll(0, units);
    op.ref
      ..wFunc = _foDelete
      ..pFrom = text
      ..fFlags =
          _fofSilent | _fofNoConfirmation | _fofAllowUndo | _fofNoErrorUi | _fofWantNukeWarning;
    // 返回值不可靠（部分成功时也可能非 0），下面按文件还在不在算。
    fileOperation(op);
  } finally {
    heapFree(heap, 0, text.cast());
    heapFree(heap, 0, op.cast());
  }
  return [
    for (final p in paths)
      if (File(p).existsSync()) p,
  ];
}

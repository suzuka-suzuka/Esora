import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../api/app_updates.dart';
import '../../app/palette.dart';
import '../../app/version.dart';
import '../../core/app_updater.dart';

/// 手动检查直接显示进度。启动提醒已经有结果，点开时不再发一次请求。
class UpdateDialog extends StatefulWidget {
  const UpdateDialog({
    super.key,
    required this.updater,
    required this.beforeInstall,
    required this.onSkip,
    this.available,
  });

  final AppUpdater updater;
  final Future<void> Function() beforeInstall;
  final ValueChanged<String> onSkip;
  final AppUpdate? available;

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  late AppUpdate? _update = widget.available;
  File? _file;
  bool _checking = false;
  bool _installing = false;
  int? _received;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (_update == null) _check();
  }

  @override
  void dispose() {
    widget.updater.cancel();
    super.dispose();
  }

  String _message(Object error) => switch (error) {
    UpdateException e => e.message,
    TimeoutException() => '连接 GitHub 超时，请检查网络和代理设置',
    FileSystemException() => '无法读写更新包，请检查磁盘空间和文件权限',
    FormatException() => '无法解析 GitHub 发布信息',
    _ => '无法连接 GitHub，请检查网络和代理设置',
  };

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      _update = await widget.updater.check();
    } catch (e) {
      _error = _message(e);
    }
    if (mounted) setState(() => _checking = false);
  }

  Future<void> _download() async {
    setState(() {
      _error = null;
      _received = 0;
    });
    try {
      _file = await widget.updater.download(_update!, (bytes) {
        if (mounted) setState(() => _received = bytes);
      });
    } catch (e) {
      _error = _message(e);
    }
    if (mounted) setState(() => _received = null);
  }

  Future<void> _install() async {
    setState(() {
      _installing = true;
      _error = null;
    });
    try {
      await widget.beforeInstall();
      if (!mounted) return;
      await widget.updater.install(_update!, _file!);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _installing = false;
        if (e is UpdateFileChanged) _file = null;
        _error = e is UpdateException ? e.message : '无法启动更新，请从发布页手动安装';
      });
    }
  }

  Future<void> _openReleases() async {
    try {
      await widget.updater.openReleases(_update);
    } catch (_) {
      if (mounted) setState(() => _error = '请用浏览器访问 $releasesUrl');
    }
  }

  String _size(int bytes) => '${(bytes / 1048576).toStringAsFixed(1)} MB';

  @override
  Widget build(BuildContext context) {
    final update = _update;
    final received = _received;
    final ready = _file != null;
    final windows = update?.target == UpdateTarget.windows;
    final busy = _checking || received != null || _installing;
    final title = _checking
        ? '正在检查更新'
        : update != null
        ? '发现新版本 ${update.tag}'
        : _error != null
        ? '检查更新失败'
        : '已是最新版本';
    return PopScope(
      canPop: !_installing,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        title: Text(title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
        content: SizedBox(
          width: 400,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('当前版本 v$appVersion', style: TextStyle(color: Palette.muted)),
              if (update != null) ...[
                const SizedBox(height: 6),
                Text(
                  '${update.target.label} · ${_size(update.size)}',
                  style: const TextStyle(color: Palette.accent),
                ),
                if (update.notes.isNotEmpty && !busy && !ready) ...[
                  const SizedBox(height: 14),
                  Text(
                    update.notes,
                    maxLines: 9,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(height: 1.5),
                  ),
                ],
                if (received != null) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(
                    value: received == update.size ? null : received / update.size,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    received == update.size
                        ? '正在校验 SHA-256…'
                        : '已下载 ${_size(received)} / ${_size(update.size)}',
                  ),
                ],
                if (ready && !_installing) ...[
                  const SizedBox(height: 14),
                  Text(
                    windows
                        ? '校验通过。安装时会关闭 Esora，完成后自动重启应用。请先保存正在编辑的内容。'
                        : '校验通过。请在系统安装器中确认更新。首次安装可能需要允许 Esora 安装应用。',
                  ),
                ],
              ],
              if (_checking || _installing) ...[
                const SizedBox(height: 16),
                const LinearProgressIndicator(),
              ],
              if (_error case final message?) ...[
                const SizedBox(height: 14),
                Text(message, style: const TextStyle(color: Palette.danger)),
              ],
              if (!busy) ...[
                const SizedBox(height: 10),
                Wrap(
                  children: [
                    TextButton.icon(
                      icon: const Icon(Icons.open_in_new, size: 16),
                      onPressed: _openReleases,
                      label: const Text('GitHub 发布页'),
                    ),
                    if (update != null &&
                        !ready &&
                        update.tag != widget.updater.settings.skippedUpdate)
                      TextButton(
                        onPressed: () {
                          widget.onSkip(update.tag);
                          Navigator.of(context).pop();
                        },
                        child: const Text('跳过此版本'),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        actions: [
          if (!_installing)
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(
                received != null
                    ? '取消下载'
                    : _checking
                    ? '取消'
                    : update != null
                    ? '稍后'
                    : '关闭',
              ),
            ),
          if (!busy && update != null)
            FilledButton(
              onPressed: ready ? _install : _download,
              child: Text(ready ? (windows ? '安装并重启' : '安装更新') : '下载更新'),
            )
          else if (!busy && _error != null)
            FilledButton(onPressed: _check, child: const Text('重新检查')),
        ],
      ),
    );
  }
}

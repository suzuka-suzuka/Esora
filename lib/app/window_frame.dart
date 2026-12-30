import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/language.dart';
import 'palette.dart';
import 'version.dart';

/// 与 Windows 原生窗口（`windows/runner/flutter_window.cpp`）通信的通道名。
const windowChannelName = 'esora/window';

/// 自定义标题栏的高度（逻辑像素）。
const windowTitleBarHeight = 34.0;

/// 应用级窗口外壳：在 Windows 上把系统原生标题栏换成自绘标题栏。
///
/// 挂在 `MaterialApp.builder` 外层，这样无论切到图库、设置，还是打开导演工具、
/// 画布、大图查看器，顶部标题栏都会稳定留在窗口最上方。
class WindowFrame extends StatefulWidget {
  const WindowFrame({
    super.key,
    required this.child,
    this.title = appName,
    this.channel = const MethodChannel(windowChannelName),
    this.enabled,
  });

  final Widget child;
  final String title;
  final MethodChannel channel;

  /// 测试时可显式打开或关闭；默认仅在 Windows 上启用。
  final bool? enabled;

  @override
  State<WindowFrame> createState() => _WindowFrameState();
}

class _WindowFrameState extends State<WindowFrame> {
  bool _maximized = false;
  bool _focused = true;

  bool get _enabled => widget.enabled ?? Platform.isWindows;

  @override
  void initState() {
    super.initState();
    if (_enabled) {
      widget.channel.setMethodCallHandler(_handleNativeCall);
      _syncState();
    }
  }

  @override
  void didUpdateWidget(covariant WindowFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.channel != widget.channel) {
      oldWidget.channel.setMethodCallHandler(null);
      if (_enabled) {
        widget.channel.setMethodCallHandler(_handleNativeCall);
        _syncState();
      }
    }
  }

  @override
  void dispose() {
    if (_enabled) {
      widget.channel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  Future<void> _handleNativeCall(MethodCall call) async {
    if (call.method == 'stateChanged' && call.arguments is Map) {
      _applyState(call.arguments as Map);
    }
  }

  void _applyState(Map<dynamic, dynamic> map) {
    final maximized = map['maximized'] is bool ? map['maximized'] as bool : _maximized;
    final focused = map['focused'] is bool ? map['focused'] as bool : _focused;
    if (!mounted) return;
    if (maximized != _maximized || focused != _focused) {
      setState(() {
        _maximized = maximized;
        _focused = focused;
      });
    }
  }

  Future<void> _syncState() async {
    try {
      final result = await widget.channel.invokeMethod<dynamic>('getState');
      if (result is Map) {
        _applyState(result);
      }
    } on MissingPluginException {
      // 测试环境或非 Windows 宿主没有注册原生通道，保持默认状态。
    } on PlatformException {
      // 忽略瞬时平台错误。
    }
  }

  Future<void> _invoke(String method) async {
    try {
      await widget.channel.invokeMethod<void>(method);
    } on MissingPluginException {
      // 测试环境无原生实现时静默忽略。
    } on PlatformException {
      // 忽略瞬时平台错误。
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_enabled) return widget.child;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _WindowTitleBar(
          title: widget.title,
          maximized: _maximized,
          focused: _focused,
          onStartDragging: () => _invoke('startDragging'),
          onMinimize: () => _invoke('minimize'),
          onToggleMaximize: () => _invoke('toggleMaximize'),
          onClose: () => _invoke('close'),
          onShowSystemMenu: () => _invoke('showSystemMenu'),
        ),
        Expanded(
          // 隔离 Navigator 内部路由的 BlockSemantics，避免把上面的标题栏从语义树里遮掉。
          child: Semantics(container: true, child: widget.child),
        ),
      ],
    );
  }
}

class _WindowTitleBar extends StatelessWidget {
  const _WindowTitleBar({
    required this.title,
    required this.maximized,
    required this.focused,
    required this.onStartDragging,
    required this.onMinimize,
    required this.onToggleMaximize,
    required this.onClose,
    required this.onShowSystemMenu,
  });

  final String title;
  final bool maximized;
  final bool focused;
  final VoidCallback onStartDragging;
  final VoidCallback onMinimize;
  final VoidCallback onToggleMaximize;
  final VoidCallback onClose;
  final VoidCallback onShowSystemMenu;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Palette.inset,
      child: SizedBox(
        height: windowTitleBarHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) => onStartDragging(),
                onDoubleTap: onToggleMaximize,
                onSecondaryTapUp: (_) => onShowSystemMenu(),
                child: Row(
                  children: [
                    const SizedBox(width: 12),
                    _EsoraTitleIcon(focused: focused),
                    const SizedBox(width: 8),
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.4,
                        color: focused ? Palette.text : Palette.faint,
                        height: 1.1,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _CaptionButton(
              kind: _CaptionKind.minimize,
              label: context.l10n.minimize,
              focused: focused,
              onPressed: onMinimize,
            ),
            _CaptionButton(
              kind: maximized ? _CaptionKind.restore : _CaptionKind.maximize,
              label: maximized ? context.l10n.restoreWindow : context.l10n.maximize,
              focused: focused,
              onPressed: onToggleMaximize,
            ),
            _CaptionButton(
              kind: _CaptionKind.close,
              label: context.l10n.close,
              focused: focused,
              isClose: true,
              onPressed: onClose,
            ),
          ],
        ),
      ),
    );
  }
}

enum _CaptionKind { minimize, maximize, restore, close }

class _CaptionButton extends StatefulWidget {
  const _CaptionButton({
    required this.kind,
    required this.label,
    required this.focused,
    required this.onPressed,
    this.isClose = false,
  });

  final _CaptionKind kind;
  final String label;
  final bool focused;
  final VoidCallback onPressed;
  final bool isClose;

  @override
  State<_CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<_CaptionButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final Color bg;
    if (widget.isClose) {
      bg = _pressed
          ? const Color(0xFFA82316)
          : _hovered
          ? const Color(0xFFC42B1C)
          : Palette.inset;
    } else {
      bg = _pressed
          ? Palette.hover
          : _hovered
          ? Palette.raised
          : Palette.inset;
    }

    final Color fg;
    if (widget.isClose && (_hovered || _pressed)) {
      fg = Colors.white;
    } else if (_hovered || _pressed) {
      fg = Palette.text;
    } else {
      fg = widget.focused ? Palette.muted : Palette.faint;
    }

    return Semantics(
      container: true,
      button: true,
      label: widget.label,
      onTap: widget.onPressed,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTap: () {
            setState(() => _pressed = false);
            widget.onPressed();
          },
          onTapCancel: () => setState(() => _pressed = false),
          child: AnimatedContainer(
            key: ValueKey(Palette.current),
            duration: const Duration(milliseconds: 90),
            width: 46,
            color: bg,
            alignment: Alignment.center,
            child: CustomPaint(
              size: const Size(10, 10),
              painter: _CaptionIconPainter(kind: widget.kind, color: fg, fillColor: bg),
            ),
          ),
        ),
      ),
    );
  }
}

class _CaptionIconPainter extends CustomPainter {
  const _CaptionIconPainter({required this.kind, required this.color, required this.fillColor});

  final _CaptionKind kind;
  final Color color;
  final Color fillColor;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..isAntiAlias = kind == _CaptionKind.close;

    switch (kind) {
      case _CaptionKind.minimize:
        final y = (size.height / 2).floorToDouble() + 0.5;
        canvas.drawLine(Offset(0, y), Offset(size.width, y), stroke);
      case _CaptionKind.maximize:
        canvas.drawRect(Rect.fromLTWH(0.5, 0.5, size.width - 1, size.height - 1), stroke);
      case _CaptionKind.restore:
        // 后面的小方框（向右上偏移 2px）
        canvas.drawRect(Rect.fromLTWH(2.5, 0.5, size.width - 3, size.height - 3), stroke);
        // 前面的小方框：先填底色遮住后方重叠线条，再描边
        final front = Rect.fromLTWH(0.5, 2.5, size.width - 3, size.height - 3);
        canvas.drawRect(front, Paint()..color = fillColor);
        canvas.drawRect(front, stroke);
      case _CaptionKind.close:
        stroke.strokeCap = StrokeCap.round;
        canvas.drawLine(
          const Offset(0.5, 0.5),
          Offset(size.width - 0.5, size.height - 0.5),
          stroke,
        );
        canvas.drawLine(Offset(size.width - 0.5, 0.5), Offset(0.5, size.height - 0.5), stroke);
    }
  }

  @override
  bool shouldRepaint(_CaptionIconPainter oldDelegate) =>
      oldDelegate.kind != kind || oldDelegate.color != color || oldDelegate.fillColor != fillColor;
}

/// 标题栏左上角的小徽标：呼应 `assets/icon/esora_icon.svg` 的弯月与星芒。
class _EsoraTitleIcon extends StatelessWidget {
  const _EsoraTitleIcon({required this.focused});

  final bool focused;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 18,
      height: 18,
      child: CustomPaint(painter: _EsoraIconPainter(focused: focused)),
    );
  }
}

class _EsoraIconPainter extends CustomPainter {
  _EsoraIconPainter({required this.focused});
  final theme = Palette.current;

  final bool focused;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(4.5));

    // 底块和细描边
    canvas.drawRRect(rrect, Paint()..color = Palette.panel);
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..color = Palette.border,
    );

    final gold = focused ? Palette.accent : Palette.faint;

    // 弯月（用两个错开的圆做差集）
    final outer = Path()..addOval(Rect.fromCircle(center: const Offset(8.6, 9.4), radius: 5.0));
    final inner = Path()..addOval(Rect.fromCircle(center: const Offset(10.6, 7.6), radius: 4.3));
    final crescent = Path.combine(PathOperation.difference, outer, inner);
    canvas.drawPath(crescent, Paint()..color = gold);

    // 弯月内侧的四角星芒
    const cx = 11.4;
    const cy = 7.0;
    const r = 2.6;
    const innerR = 0.7;
    final star = Path();
    for (var i = 0; i < 8; i++) {
      final angle = i * math.pi / 4 - math.pi / 2;
      final radius = i.isEven ? r : innerR;
      final x = cx + math.cos(angle) * radius;
      final y = cy + math.sin(angle) * radius;
      if (i == 0) {
        star.moveTo(x, y);
      } else {
        star.lineTo(x, y);
      }
    }
    star.close();
    canvas.drawPath(star, Paint()..color = gold);
  }

  @override
  bool shouldRepaint(_EsoraIconPainter oldDelegate) =>
      oldDelegate.theme != theme || oldDelegate.focused != focused;
}

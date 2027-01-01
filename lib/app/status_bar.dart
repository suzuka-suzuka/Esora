import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';

import '../core/android_bridge.dart';
import '../core/touch.dart';

/// 看大图时系统栏和图片底色一致。
final viewingPhoto = ValueNotifier(false);

/// 大图占着整个屏幕，退场动画走完才还回去。
final _filled = ValueNotifier(false);

/// 打开占满屏幕的大图：手机上藏起状态栏，关掉时放回来。
Future<void> pushPhoto(BuildContext context, TransitionRoute<void> route) async {
  viewingPhoto.value = _filled.value = true;
  if (touchOnly) unawaited(AndroidBridge.hideStatusBar(true));
  unawaited(route.completed.whenComplete(() => _filled.value = false));
  await Navigator.of(context, rootNavigator: true).push(route);
  viewingPhoto.value = false;
  if (touchOnly) unawaited(AndroidBridge.hideStatusBar(false));
}

/// 平时整个应用在状态栏下面。
///
/// 看大图时把状态栏那块也交给大图，后面的页面用 [StatusBarSpace.page] 自己让开。
/// 状态栏藏起来以后仍按原来的高度算，后面的页面和大图上的按钮都不会跳。
class StatusBarSpace extends StatefulWidget {
  const StatusBarSpace({super.key, required this.child});

  final Widget child;

  static Widget page({required Color color, required Widget child}) => ColoredBox(
    color: color,
    child: SafeArea(left: false, right: false, bottom: false, child: child),
  );

  @override
  State<StatusBarSpace> createState() => _StatusBarSpaceState();
}

class _StatusBarSpaceState extends State<StatusBarSpace> {
  Size _screen = Size.zero;
  double _height = 0;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return ValueListenableBuilder(
      valueListenable: _filled,
      builder: (context, filled, child) {
        final now = media.padding.top;
        _height = filled && media.size == _screen ? max(_height, now) : now;
        _screen = media.size;
        return MediaQuery(
          data: media.copyWith(padding: media.padding.copyWith(top: _height)),
          child: SafeArea(top: !filled, left: false, right: false, bottom: false, child: child!),
        );
      },
      child: widget.child,
    );
  }
}

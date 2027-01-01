import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'esora_logo.dart';
import 'palette.dart';
import 'theme.dart';
import 'version.dart';

/// 开屏页：盖在界面上，等画布和历史栏的图解好再淡出，不露出从空变成有图的过程。
///
/// 第一帧只有开屏页，真正画到屏幕上以后才建下面的界面。整个界面第一次画要将近一秒，
/// 一起画的话窗口出来得晚，从建好算起的时间也早就用完了，开屏页根本看不到。
///
/// Android 上接着系统的启动画面（`res/drawable/splash_logo.xml`），图标的大小、位置和
/// 底色要一样，换过来才看不出来。那边的颜色是写死的，所以不跟着主题走。
class StartupSplash extends StatefulWidget {
  const StartupSplash({super.key, this.reducedMotion = false, required this.child});

  final bool reducedMotion;
  final Widget child;

  static const logoSize = 112.0;

  /// 图很快就好时也留一会儿，免得闪一下。
  static const shortest = Duration(milliseconds: 500);

  /// 图太大或者一直读不出来时不再等，先让人用。
  static const longest = Duration(seconds: 3);

  @override
  State<StartupSplash> createState() => _StartupSplashState();
}

class _StartupSplashState extends State<StartupSplash> with SingleTickerProviderStateMixin {
  static const _interval = Duration(milliseconds: 50);

  late final _fade = AnimationController(
    vsync: this,
    value: 1,
    duration: const Duration(milliseconds: 260),
  );
  Timer? _timer;
  bool _shown = false;
  bool _leaving = false;
  bool _gone = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final binding = WidgetsBinding.instance;
    // 万一等不到这个通知，也不能一直停在开屏页。
    await binding.waitUntilFirstFrameRasterized.timeout(StartupSplash.longest, onTimeout: () {});
    // Windows 的第一帧是窗口还藏着时画的，显示出来以后可能是空的，要再画一次。
    await _drawn();
    if (!mounted) return;
    setState(() => _shown = true);
    // 界面建好时，要用的图都已经开始读了。
    binding.addPostFrameCallback((_) {
      if (mounted) _timer = Timer.periodic(_interval, _check);
    });
  }

  /// 等现在的画面真正画完。光栅线程最多排两帧，能跑完第三帧就说明第一帧已经上屏了。
  static Future<void> _drawn() async {
    for (var i = 0; i < 3; i++) {
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  void _check(Timer timer) {
    final waited = _interval * timer.tick;
    if (waited < StartupSplash.shortest) return;
    if (waited < StartupSplash.longest && imageCache.pendingImageCount > 0) return;
    timer.cancel();
    _leave();
  }

  Future<void> _leave() async {
    // 界面第一次画很慢，没画完就开始的话，淡出的开头会被跳过。
    await _drawn();
    if (!mounted) return;
    if (!widget.reducedMotion && !MediaQuery.disableAnimationsOf(context)) {
      setState(() => _leaving = true);
      await _fade.animateTo(0, curve: Curves.easeOut);
      if (!mounted) return;
    }
    setState(() => _gone = true);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_shown) widget.child else const SizedBox.shrink(),
        if (!_gone)
          IgnorePointer(
            ignoring: _leaving,
            child: FadeTransition(opacity: _fade, child: const _Splash()),
          ),
      ],
    );
  }
}

class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) {
    final colors = Platform.isAndroid ? ThemeStyle('dark') : Palette.current;
    final icons = colors.light ? Brightness.dark : Brightness.light;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: icons,
        systemStatusBarContrastEnforced: false,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: icons,
        systemNavigationBarContrastEnforced: false,
      ),
      child: Material(
        color: colors.inset,
        // 上面留出和名字一样高的空，图标才在正中间。
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox(height: 56),
            EsoraLogo(size: StartupSplash.logoSize, color: colors.accent),
            Container(
              height: 56,
              alignment: Alignment.bottomCenter,
              child: Text(
                appName,
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  color: colors.text,
                  fontSize: 24,
                  height: 1.2,
                  letterSpacing: 1,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/image_store.dart';
import '../core/settings.dart';
import '../core/vibe_cache.dart';
import '../core/vibe_store.dart';
import '../features/gallery/gallery_index.dart';
import '../features/generate/history_store.dart';
import 'palette.dart';
import 'shell.dart';
import 'window_frame.dart';

class EsoraApp extends StatelessWidget {
  const EsoraApp({
    super.key,
    required this.settings,
    required this.settingsStore,
    required this.imageStore,
    this.vibeCache,
    this.vibeStore,
    this.historyStore,
    this.galleryStore,
  });

  final AppSettings settings;
  final SettingsStore settingsStore;
  final ImageStore imageStore;
  final VibeCache? vibeCache;
  final VibeStore? vibeStore;
  final HistoryStore? historyStore;
  final GalleryStore? galleryStore;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Esora',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildTheme(),
      shortcuts: appShortcuts,
      // 手机上让开状态栏、刘海和底部手势条（桌面上这些都是 0）；状态栏图标用浅色。
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          systemStatusBarContrastEnforced: false,
          statusBarBrightness: Brightness.dark,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarIconBrightness: Brightness.light,
          systemNavigationBarContrastEnforced: false,
        ),
        child: WindowFrame(
          child: ColoredBox(
            // 透明状态栏下延续顶栏底色，侧边和底部手势区仍用原来的深色。
            color: Palette.panel,
            child: SafeArea(
              left: false,
              right: false,
              bottom: false,
              child: ColoredBox(
                color: Palette.inset,
                child: SafeArea(top: false, child: child ?? const SizedBox.shrink()),
              ),
            ),
          ),
        ),
      ),
      home: AppShell(
        settings: settings,
        settingsStore: settingsStore,
        imageStore: imageStore,
        vibeCache: vibeCache,
        vibeStore: vibeStore,
        historyStore: historyStore,
        galleryStore: galleryStore,
      ),
    );
  }
}

/// Flutter 自带的快捷键，再加上 Windows 习惯的 Ctrl+Y 重做（自带的只认 Ctrl+Shift+Z）。
/// 只对输入框起作用；画布、便签板的 Ctrl+Y 各自先处理掉了。
final appShortcuts = <ShortcutActivator, Intent>{
  ...WidgetsApp.defaultShortcuts,
  const SingleActivator(LogicalKeyboardKey.keyY, control: true): const RedoTextIntent(
    SelectionChangedCause.keyboard,
  ),
};

/// 深色主题，配色照官网：深蓝底、浅金色强调。
ThemeData buildTheme() {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xFF5B67B0),
        brightness: Brightness.dark,
      ).copyWith(
        surface: Palette.background,
        onSurface: Palette.text,
        onSurfaceVariant: Palette.muted,
        surfaceContainerLowest: Palette.inset,
        surfaceContainerLow: Palette.panel,
        surfaceContainer: Palette.panel,
        surfaceContainerHigh: Palette.raised,
        surfaceContainerHighest: Palette.hover,
        primary: Palette.accent,
        onPrimary: Palette.background,
        secondaryContainer: Palette.raised,
        onSecondaryContainer: Palette.accent,
        outline: Palette.faint,
        outlineVariant: Palette.border,
        error: Palette.danger,
      );
  const radius4 = BorderRadius.all(Radius.circular(4));
  const radius8 = BorderRadius.all(Radius.circular(8));
  const fieldBorder = OutlineInputBorder(
    borderRadius: radius4,
    borderSide: BorderSide(color: Palette.border),
  );
  // 指定雅黑，免得中文落到日文字形上。按钮、提示框这些自带字体样式的地方也要单独给。
  final font = Platform.isWindows ? 'Microsoft YaHei UI' : null;
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: Palette.background,
    canvasColor: Palette.background,
    fontFamily: font,
    visualDensity: VisualDensity.compact,
    appBarTheme: const AppBarTheme(
      backgroundColor: Palette.panel,
      scrolledUnderElevation: 0,
      elevation: 0,
    ),
    dividerTheme: const DividerThemeData(color: Palette.border, thickness: 1, space: 1),
    dialogTheme: const DialogThemeData(
      backgroundColor: Palette.panel,
      shape: RoundedRectangleBorder(
        borderRadius: radius8,
        side: BorderSide(color: Palette.border),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: Palette.raised,
      shape: const RoundedRectangleBorder(borderRadius: radius4),
      textStyle: TextStyle(color: Palette.text, fontSize: 14, fontFamily: font),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: const BoxDecoration(color: Palette.raised, borderRadius: radius4),
      textStyle: TextStyle(color: Palette.text, fontSize: 12, fontFamily: font),
      waitDuration: const Duration(milliseconds: 400),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: Palette.raised,
      contentTextStyle: TextStyle(color: Palette.text, fontFamily: font),
      behavior: SnackBarBehavior.floating,
      width: 420,
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 8,
      activeTrackColor: Palette.inset,
      inactiveTrackColor: Palette.inset,
      thumbColor: Palette.hover,
      overlayColor: const Color(0x14FFFFFF),
      thumbShape: const BarThumbShape(),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
      trackShape: const RoundedRectSliderTrackShape(),
      showValueIndicator: ShowValueIndicator.never,
      tickMarkShape: SliderTickMarkShape.noTickMark,
    ),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: Palette.inset,
      isDense: true,
      contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      border: fieldBorder,
      enabledBorder: fieldBorder,
      focusedBorder: OutlineInputBorder(
        borderRadius: radius4,
        borderSide: BorderSide(color: Palette.faint),
      ),
      hintStyle: TextStyle(color: Palette.faint, fontSize: 14),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Palette.accent : Colors.transparent,
      ),
      checkColor: const WidgetStatePropertyAll(Palette.background),
      side: const BorderSide(color: Palette.faint, width: 1.5),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(3))),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Palette.background : Palette.faint,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Palette.accent : Palette.inset,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Palette.accent,
        foregroundColor: Palette.background,
        disabledBackgroundColor: Palette.raised,
        textStyle: TextStyle(fontWeight: FontWeight.w700, fontFamily: font),
        shape: const RoundedRectangleBorder(borderRadius: radius4),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: Palette.text,
        side: const BorderSide(color: Palette.border),
        shape: const RoundedRectangleBorder(borderRadius: radius4),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: Palette.text,
        shape: const RoundedRectangleBorder(borderRadius: radius4),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: Palette.text,
        shape: const RoundedRectangleBorder(borderRadius: radius4),
      ),
    ),
    scrollbarTheme: const ScrollbarThemeData(
      thickness: WidgetStatePropertyAll(6),
      thumbColor: WidgetStatePropertyAll(Palette.raised),
      radius: Radius.circular(3),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: Palette.accent,
      linearTrackColor: Palette.inset,
    ),
  );
}

/// 官网滑块的把手：一根竖着的小圆角条。
class BarThumbShape extends SliderComponentShape {
  const BarThumbShape();

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) => const Size(12, 22);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final rect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: center, width: 12, height: 22),
      const Radius.circular(3),
    );
    final enabled = enableAnimation.value > 0.5;
    context.canvas
      ..drawRRect(rect, Paint()..color = enabled ? Palette.hover : Palette.raised)
      ..drawRRect(
        rect,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = enabled ? const Color(0x33FFFFFF) : const Color(0x14FFFFFF),
      );
  }
}

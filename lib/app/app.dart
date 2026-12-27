import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api/nai_client.dart';
import '../core/image_store.dart';
import '../core/settings.dart';
import '../core/vibe_cache.dart';
import '../core/vibe_store.dart';
import '../features/gallery/gallery_index.dart';
import '../features/generate/generate_controller.dart' show ClientFactory, defaultClientFactory;
import '../features/generate/history_store.dart';
import '../features/settings/welcome_page.dart';
import '../l10n/generated/app_localizations.dart';
import '../l10n/language.dart';
import 'palette.dart';
import 'shell.dart';
import 'version.dart';
import 'window_frame.dart';

class EsoraApp extends StatefulWidget {
  const EsoraApp({
    super.key,
    required this.settings,
    required this.settingsStore,
    required this.imageStore,
    this.clientFactory = defaultClientFactory,
    this.vibeCache,
    this.vibeStore,
    this.historyStore,
    this.galleryStore,
  });

  final AppSettings settings;
  final SettingsStore settingsStore;
  final ImageStore imageStore;
  final ClientFactory clientFactory;
  final VibeCache? vibeCache;
  final VibeStore? vibeStore;
  final HistoryStore? historyStore;
  final GalleryStore? galleryStore;

  @override
  State<EsoraApp> createState() => _EsoraAppState();
}

class _EsoraAppState extends State<EsoraApp> with WidgetsBindingObserver {
  late AppLanguage _language;
  late bool _showWelcome = widget.settings.needsWelcome;
  AccountInfo? _initialAccount;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _resolveLanguage();
  }

  @override
  void didUpdateWidget(EsoraApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.settings != oldWidget.settings) {
      _showWelcome = widget.settings.needsWelcome;
      _initialAccount = null;
    }
    _resolveLanguage();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    if (widget.settings.language == AppLanguage.system) setState(_resolveLanguage);
  }

  void _resolveLanguage() {
    _language = widget.settings.language.resolve(
      WidgetsBinding.instance.platformDispatcher.locales,
    );
    setAppLocale(_language.locale!);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: appName,
      debugShowCheckedModeBanner: false,
      locale: _language.locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        ...GlobalMaterialLocalizations.delegates,
      ],
      theme: buildTheme(_language),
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
      home: _showWelcome
          ? WelcomePage(
              settings: widget.settings,
              settingsStore: widget.settingsStore,
              clientFactory: widget.clientFactory,
              onLanguageChanged: () => setState(_resolveLanguage),
              onFinished: (account) => setState(() {
                _initialAccount = account;
                _showWelcome = false;
              }),
            )
          : AppShell(
              settings: widget.settings,
              clientFactory: widget.clientFactory,
              initialAccount: _initialAccount,
              settingsStore: widget.settingsStore,
              imageStore: widget.imageStore,
              vibeCache: widget.vibeCache,
              vibeStore: widget.vibeStore,
              historyStore: widget.historyStore,
              galleryStore: widget.galleryStore,
              onLanguageChanged: () => setState(_resolveLanguage),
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
ThemeData buildTheme([AppLanguage language = AppLanguage.simplified]) {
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
  // Windows 上为中日文选用对应的系统字体，避免同一个汉字用错字形。
  final font = !Platform.isWindows
      ? null
      : switch (language) {
          AppLanguage.traditional => 'Microsoft JhengHei UI',
          AppLanguage.japanese => 'Yu Gothic UI',
          AppLanguage.english => 'Segoe UI',
          _ => 'Microsoft YaHei UI',
        };
  // 英文界面也会出现中日文的语言名、用户提示词和文件名。
  final fallbacks = Platform.isWindows
      ? const [
          'Microsoft YaHei UI',
          'Microsoft JhengHei UI',
          'Yu Gothic UI',
          'Meiryo',
          'Segoe UI Emoji',
        ]
      : null;
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: Palette.background,
    canvasColor: Palette.background,
    fontFamily: font,
    fontFamilyFallback: fallbacks,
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
      textStyle: TextStyle(
        color: Palette.text,
        fontSize: 14,
        fontFamily: font,
        fontFamilyFallback: fallbacks,
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: const BoxDecoration(color: Palette.raised, borderRadius: radius4),
      textStyle: TextStyle(
        color: Palette.text,
        fontSize: 12,
        fontFamily: font,
        fontFamilyFallback: fallbacks,
      ),
      waitDuration: const Duration(milliseconds: 400),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: Palette.raised,
      contentTextStyle: TextStyle(
        color: Palette.text,
        fontFamily: font,
        fontFamilyFallback: fallbacks,
      ),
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
        textStyle: TextStyle(
          fontWeight: FontWeight.w700,
          fontFamily: font,
          fontFamilyFallback: fallbacks,
        ),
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

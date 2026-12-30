import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:material_ui/material_ui.dart';

import '../api/app_updates.dart';
import '../api/nai_client.dart';
import '../core/android_bridge.dart';
import '../core/app_updater.dart';
import '../core/image_store.dart';
import '../core/settings.dart';
import '../core/vibe_cache.dart';
import '../core/vibe_store.dart';
import '../features/gallery/gallery_controller.dart';
import '../features/gallery/gallery_index.dart';
import '../features/gallery/gallery_page.dart';
import '../features/generate/director_page.dart' show openDirectorPage;
import '../features/generate/generate_controller.dart';
import '../features/generate/generate_page.dart';
import '../features/generate/import_flow.dart';
import '../features/settings/settings_page.dart';
import '../features/settings/update_dialog.dart';
import '../features/settings/welcome_page.dart';
import '../l10n/language.dart';
import 'app_menu.dart';
import 'palette.dart';
import 'phone_layout.dart';

/// 导航栏上的页面。
enum AppPage { generate, gallery, settings }

/// 应用外壳：最左边一条导航栏（生成 / 图库 / 设置），右边是当前页面。
/// 手机上（窄于 [AppMenu.breakpoint]）没有导航栏，各页顶栏的菜单按钮拉出抽屉。
///
/// 生成页一直留着（切走再回来，正在生成的、输入框里的都还在）；图库和设置第一次点开时才建。
class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.settings,
    required this.settingsStore,
    required this.imageStore,
    this.clientFactory = defaultClientFactory,
    this.initialAccount,
    this.vibeCache,
    this.vibeStore,
    this.historyStore,
    this.galleryStore,
    this.updater,
    this.onLanguageChanged,
    this.onThemeChanged,
  });

  final AppSettings settings;
  final SettingsStore settingsStore;
  final ImageStore imageStore;
  final ClientFactory clientFactory;
  final AccountInfo? initialAccount;
  final VibeCache? vibeCache;
  final VibeStore? vibeStore;
  final HistoryStore? historyStore;
  final GalleryStore? galleryStore;
  final AppUpdater? updater;
  final VoidCallback? onLanguageChanged;
  final VoidCallback? onThemeChanged;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  late final _updater = widget.updater ?? AppUpdater(widget.settings);
  late final _controller = GenerateController(
    settings: widget.settings,
    settingsStore: widget.settingsStore,
    imageStore: widget.imageStore,
    clientFactory: widget.clientFactory,
    vibeCache: widget.vibeCache,
    vibeStore: widget.vibeStore,
    historyStore: widget.historyStore,
  )..account = widget.initialAccount;

  late final _gallery = GalleryController(
    settings: widget.settings,
    imageStore: widget.imageStore,
    store: widget.galleryStore,
    onSettingsChanged: _controller.settingsChanged,
  );

  AppPage _page = AppPage.generate;
  final _visited = <AppPage>{AppPage.generate};
  final _scaffold = GlobalKey<ScaffoldState>();
  ValueChanged<String>? _onGalleryPick;

  /// 窗口宽度跨过 [AppMenu.breakpoint] 时外面一层换了（抽屉 / 导航栏），页面本身要原样留着。
  final _pagesKey = GlobalKey();

  /// 返回键先问设置页要不要自己处理（手机上从某一类回到分类列表）。
  final _settingsBack = SettingsBack();

  /// Android：这次运行里问过读相册的权限没有（系统拒绝两次后就不再弹框了）。
  bool _askedPhotoAccess = false;

  @override
  void initState() {
    super.initState();
    // 生成页图片工具条上的收藏按钮要知道哪些图收藏了：启动后在后台把图库读一遍。
    _controller.favorites = _gallery;
    if (AndroidBridge.supportsSession) {
      WidgetsBinding.instance.addObserver(this);
      AndroidBridge.listenForShares(_queueShares);
      _controller.addListener(_syncTransfers);
      _sharesPending = true;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_gallery.loaded) _gallery.refresh();
      if (mounted && (kReleaseMode || widget.updater != null)) {
        _updater.clearOldPackages();
        if (widget.settings.autoCheckUpdates) _checkOnLaunch();
      }
    });
  }

  bool _serviceActive = false;
  bool _sharesPending = false;
  bool _readingShares = false;
  bool _paused = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _paused = true;
      _controller.enterBackground();
    } else if (state == AppLifecycleState.resumed) {
      _paused = false;
      unawaited(_controller.resumeConnections());
      _syncTransfers();
    }
  }

  void _syncTransfers() {
    final active = _controller.hasTransfers;
    if (active != _serviceActive) {
      _serviceActive = active;
      if (active) {
        unawaited(_startTransferService());
      } else {
        unawaited(AndroidBridge.generationService());
      }
    }
    if (!active && _sharesPending) _scheduleShareRead();
  }

  Future<void> _startTransferService() async {
    final started = await AndroidBridge.generationService(
      title: tr.backgroundTitle,
      text: tr.backgroundText,
    );
    if (!started && mounted && _serviceActive) showMessage(context, tr.backgroundUnavailable);
  }

  void _queueShares() {
    _sharesPending = true;
    _scheduleShareRead();
  }

  void _scheduleShareRead() {
    if (_readingShares || _paused || _controller.hasTransfers) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _sharesPending &&
          !_readingShares &&
          !_paused &&
          !_controller.hasTransfers &&
          ModalRoute.of(context)?.isCurrent == true) {
        unawaited(_readShares());
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 先等用户完成当前的生成或编辑，避免外部分享覆盖正在进行的操作。
  Future<void> _readShares() async {
    _readingShares = true;
    _sharesPending = false;
    try {
      final consumed = await AndroidBridge.withSharedPhotos((paths) async {
        if (!mounted) return;
        _scaffold.currentState?.closeDrawer();
        _go(AppPage.generate);
        await importSharedPhotos(context, _controller, paths);
      });
      if (consumed) _sharesPending = true;
    } on Exception {
      if (mounted) showMessage(context, tr.photosReadError);
    } finally {
      _readingShares = false;
      if (mounted && _sharesPending) _scheduleShareRead();
    }
  }

  Future<void> _checkOnLaunch() async {
    final AppUpdate? update;
    try {
      update = await _updater.check();
    } on Exception {
      // 启动时离线或 GitHub 限流都不打扰绘图，手动检查会显示错误。
      return;
    }
    if (!mounted ||
        update == null ||
        !widget.settings.autoCheckUpdates ||
        update.tag == widget.settings.skippedUpdate ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(tr.updateAvailable(update.tag)),
        duration: const Duration(seconds: 12),
        persist: false,
        action: SnackBarAction(label: tr.viewUpdate, onPressed: () => _showUpdate(update)),
      ),
    );
  }

  void _showUpdate([AppUpdate? available]) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => UpdateDialog(
        updater: _updater,
        available: available,
        onSkip: (tag) {
          widget.settings.skippedUpdate = tag;
          _controller.settingsChanged();
        },
        beforeInstall: () async {
          if (_controller.busy || _controller.runningBatches) {
            throw UpdateException(tr.waitForGeneration);
          }
          await _controller.flush();
          await widget.settingsStore.save(widget.settings);
        },
      ),
    );
  }

  @override
  void dispose() {
    if (AndroidBridge.supportsSession) {
      WidgetsBinding.instance.removeObserver(this);
      AndroidBridge.listenForShares(null);
      _controller.removeListener(_syncTransfers);
      if (_serviceActive) unawaited(AndroidBridge.generationService());
    }
    _updater.cancel();
    _gallery.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _go(AppPage page) {
    if (page == _page) return;
    final leaving = _page;
    setState(() {
      if (leaving == AppPage.gallery) _onGalleryPick = null;
      _page = page;
      _visited.add(page);
    });
    // 设置页改的东西（布局、连接）回到别的页面时生效；连接可能换了，余额重新查一次。
    if (leaving == AppPage.settings) {
      _controller
        ..settingsChanged()
        ..refreshAccount();
    }
    // 每次打开图库都看一眼文件夹里有没有新图（只读新的和改过的）。
    if (page == AppPage.gallery) {
      _gallery.refresh();
      _askPhotoAccess();
    }
  }

  /// Android：第一次打开图库时要读相册的权限。不给也能看 Esora 自己存的图，
  /// 给了才看得到重装前存的那些（重装后系统不再把它们算作 Esora 的文件）。
  Future<void> _askPhotoAccess() async {
    if (!Platform.isAndroid || _askedPhotoAccess) return;
    _askedPhotoAccess = true;
    if (await AndroidBridge.hasPhotoAccess()) return;
    if (await AndroidBridge.requestPhotoAccess() && mounted) _gallery.refresh();
  }

  void _openMenu() {
    FocusManager.instance.primaryFocus?.unfocus();
    _scaffold.currentState?.openDrawer();
  }

  void _pickFromGallery(ValueChanged<String> onPicked) {
    _onGalleryPick = (path) {
      _go(AppPage.generate);
      onPicked(path);
    };
    _go(AppPage.gallery);
  }

  /// 跳过引导后可从「未连接」再打开。已有部分配置或密钥失效时，直接去连接设置修正。
  void _openSettings() {
    Navigator.of(context).popUntil((route) => route.isFirst);
    final settings = widget.settings;
    if (settings.welcomeCompleted &&
        settings.baseUrl.isEmpty &&
        settings.apiKey.isEmpty &&
        !settings.apiKeyUnreadable) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (routeContext) => WelcomePage(
            settings: settings,
            settingsStore: widget.settingsStore,
            clientFactory: widget.clientFactory,
            onLanguageChanged: () => widget.onLanguageChanged?.call(),
            onFinished: (account) {
              Navigator.of(routeContext).pop();
              if (!settings.isConnectionSet) return;
              // 设置页里的文本控制器可能还是空的，下次打开时从新的连接配置重建。
              setState(() => _visited.remove(AppPage.settings));
              _controller.account = account;
              _controller.settingsChanged();
              if (account == null) _controller.refreshAccount();
              _controller.warmUpTags();
            },
          ),
        ),
      );
      return;
    }
    _go(AppPage.settings);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _page == AppPage.settings) _settingsBack.openConnection?.call();
    });
  }

  Widget _pageView(AppPage page) {
    if (!_visited.contains(page)) return const SizedBox.shrink();
    final active = page == _page;
    final child = switch (page) {
      AppPage.generate => GeneratePage(
        settings: widget.settings,
        settingsStore: widget.settingsStore,
        imageStore: widget.imageStore,
        controller: _controller,
        active: active,
        onOpenSettings: _openSettings,
      ),
      AppPage.gallery => GalleryPage(
        gallery: _gallery,
        controller: _controller,
        active: active,
        onPickImage: _onGalleryPick,
        onOpenGenerate: () => _go(AppPage.generate),
        // 从导演工具页返回时到生成页，结果就在那里。
        onOpenDirector: () {
          _go(AppPage.generate);
          openDirectorPage(context, _controller, onOpenSettings: _openSettings);
        },
      ),
      AppPage.settings => SettingsPage(
        settings: widget.settings,
        imageStore: widget.imageStore,
        onChanged: _controller.settingsChanged,
        onImageFolderChanged: _gallery.changeImageFolder,
        clientFactory: widget.clientFactory,
        back: _settingsBack,
        onCheckUpdates: _showUpdate,
        onLanguageChanged: widget.onLanguageChanged,
        onThemeChanged: widget.onThemeChanged,
      ),
    };
    return Offstage(
      offstage: !active,
      child: TickerMode(enabled: active, child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (AndroidBridge.supportsSession &&
        ModalRoute.isCurrentOf(context) == true &&
        _sharesPending) {
      _scheduleShareRead();
    }
    final window = MediaQuery.sizeOf(context);
    final width = window.width;
    final drawer = width < AppMenu.breakpoint || isShortLandscape(window);
    final compact = width < 760;
    AppMenuItem item(AppPage p, IconData icon, String label) =>
        (icon: icon, label: label, selected: p == _page, onTap: () => _go(p));
    final menu = AppDrawer(
      items: [
        item(AppPage.generate, Icons.auto_awesome_outlined, context.l10n.generate),
        item(AppPage.gallery, Icons.photo_library_outlined, context.l10n.gallery),
        item(AppPage.settings, Icons.settings_outlined, context.l10n.appSettings),
      ],
    );
    final pages = Stack(
      key: _pagesKey,
      children: [for (final page in AppPage.values) Positioned.fill(child: _pageView(page))],
    );
    // 抽屉打开时由 Scaffold 自己处理返回，底下的页面和面板保持原样。
    final menuOpen = drawer && (_scaffold.currentState?.isDrawerOpen ?? false);
    return PopScope(
      canPop: menuOpen || _page == AppPage.generate,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || menuOpen) return;
        if (_page == AppPage.settings && _settingsBack.handle()) return;
        if (_page == AppPage.gallery && _onGalleryPick == null && _gallery.hasExplicitSelection) {
          _gallery.clearSelection();
          return;
        }
        _go(AppPage.generate);
      },
      child: drawer
          ? Scaffold(
              key: _scaffold,
              backgroundColor: Palette.background,
              drawer: _onGalleryPick == null ? menu : null,
              onDrawerChanged: (_) => setState(() {}),
              body: AppMenu(
                open: _openMenu,
                pickFromGallery: _pickFromGallery,
                isOpen: menuOpen,
                child: pages,
              ),
            )
          : _withRail(compact, pages),
    );
  }

  Widget _withRail(bool compact, Widget pages) {
    return Scaffold(
      backgroundColor: Palette.inset,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NavRail(page: _page, compact: compact, onSelected: _go),
          Expanded(
            child: CustomPaint(
              foregroundPainter: _ContentCornerBorderPainter(radius: 10, color: Palette.border),
              child: ClipRRect(
                borderRadius: const BorderRadius.only(topLeft: Radius.circular(10)),
                child: ColoredBox(color: Palette.background, child: pages),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 沿着内容区左侧、左上圆角和顶部画一条连续的 1px 描边，让标题栏与左侧导航栏无缝融为一体。
class _ContentCornerBorderPainter extends CustomPainter {
  const _ContentCornerBorderPainter({required this.radius, required this.color});

  final double radius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..isAntiAlias = true;
    final path = Path()
      ..moveTo(0.5, size.height)
      ..lineTo(0.5, radius)
      ..arcToPoint(Offset(radius, 0.5), radius: Radius.circular(radius - 0.5), clockwise: true)
      ..lineTo(size.width, 0.5);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_ContentCornerBorderPainter oldDelegate) =>
      oldDelegate.radius != radius || oldDelegate.color != color;
}

/// 最左边的导航栏。窗口窄时只显示图标。
class NavRail extends StatelessWidget {
  const NavRail({super.key, required this.page, required this.onSelected, this.compact = false});

  final AppPage page;
  final ValueChanged<AppPage> onSelected;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    Widget item(AppPage p, IconData icon, String label) => _RailItem(
      icon: icon,
      label: label,
      selected: p == page,
      compact: compact,
      onTap: () => onSelected(p),
    );
    return Container(
      width: compact ? 52 : 64,
      padding: const EdgeInsets.only(top: 6, bottom: 10),
      color: Palette.inset,
      child: Column(
        children: [
          item(AppPage.generate, Icons.auto_awesome_outlined, context.l10n.generate),
          const SizedBox(height: 4),
          item(AppPage.gallery, Icons.photo_library_outlined, context.l10n.gallery),
          const Spacer(),
          item(AppPage.settings, Icons.settings_outlined, context.l10n.settings),
        ],
      ),
    );
  }
}

class _RailItem extends StatelessWidget {
  const _RailItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.compact,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? Palette.accent : Palette.muted;
    final size = compact ? 40.0 : 52.0;
    final button = Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? Palette.raised : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: SizedBox(
            width: size,
            height: size,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 20, color: color),
                if (!compact) ...[
                  const SizedBox(height: 3),
                  ExcludeSemantics(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label,
                          style: TextStyle(fontSize: 11, color: color, height: 1.2),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return compact ? Tooltip(message: label, child: button) : button;
  }
}

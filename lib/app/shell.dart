import 'package:material_ui/material_ui.dart';

import '../core/image_store.dart';
import '../core/settings.dart';
import '../core/vibe_cache.dart';
import '../core/vibe_store.dart';
import '../features/gallery/gallery_controller.dart';
import '../features/gallery/gallery_index.dart';
import '../features/gallery/gallery_page.dart';
import '../features/generate/generate_controller.dart';
import '../features/generate/generate_page.dart';
import '../features/settings/settings_page.dart';
import 'palette.dart';

/// 导航栏上的页面。
enum AppPage { generate, gallery, settings }

/// 应用外壳：最左边一条导航栏（生成 / 图库 / 设置），右边是当前页面。
///
/// 生成页一直留着（切走再回来，正在生成的、输入框里的都还在）；图库和设置第一次点开时才建。
class AppShell extends StatefulWidget {
  const AppShell({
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
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  late final _controller = GenerateController(
    settings: widget.settings,
    settingsStore: widget.settingsStore,
    imageStore: widget.imageStore,
    clientFactory: widget.clientFactory,
    vibeCache: widget.vibeCache,
    vibeStore: widget.vibeStore,
    historyStore: widget.historyStore,
  );

  late final _gallery = GalleryController(
    settings: widget.settings,
    imageStore: widget.imageStore,
    store: widget.galleryStore,
    onSettingsChanged: _controller.settingsChanged,
  );

  AppPage _page = AppPage.generate;
  final _visited = <AppPage>{AppPage.generate};

  @override
  void initState() {
    super.initState();
    // 生成页图片工具条上的收藏按钮要知道哪些图收藏了：启动后在后台把图库读一遍。
    _controller.favorites = _gallery;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_gallery.loaded) _gallery.refresh();
    });
  }

  @override
  void dispose() {
    _gallery.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _go(AppPage page) {
    if (page == _page) return;
    final leaving = _page;
    setState(() {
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
    if (page == AppPage.gallery) _gallery.refresh();
  }

  /// 没连接时点点数、点生成：关掉盖在上面的页面（导演工具、画布），切到设置。
  void _openSettings() {
    Navigator.of(context).popUntil((route) => route.isFirst);
    _go(AppPage.settings);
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
        onOpenGenerate: () => _go(AppPage.generate),
      ),
      AppPage.settings => SettingsPage(
        settings: widget.settings,
        imageStore: widget.imageStore,
        onChanged: _controller.settingsChanged,
        clientFactory: widget.clientFactory,
      ),
    };
    return Offstage(
      offstage: !active,
      child: TickerMode(enabled: active, child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 760;
    return Scaffold(
      backgroundColor: Palette.inset,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NavRail(page: _page, compact: compact, onSelected: _go),
          Expanded(
            child: CustomPaint(
              foregroundPainter: const _ContentCornerBorderPainter(
                radius: 10,
                color: Palette.border,
              ),
              child: ClipRRect(
                borderRadius: const BorderRadius.only(topLeft: Radius.circular(10)),
                child: ColoredBox(
                  color: Palette.background,
                  child: Stack(
                    children: [
                      for (final page in AppPage.values) Positioned.fill(child: _pageView(page)),
                    ],
                  ),
                ),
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
      ..arcToPoint(
        Offset(radius, 0.5),
        radius: Radius.circular(radius - 0.5),
        clockwise: true,
      )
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
          item(AppPage.generate, Icons.auto_awesome_outlined, '生成'),
          const SizedBox(height: 4),
          item(AppPage.gallery, Icons.photo_library_outlined, '图库'),
          const Spacer(),
          item(AppPage.settings, Icons.settings_outlined, '设置'),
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
                    child: Text(label, style: TextStyle(fontSize: 11, color: color, height: 1.2)),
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

import 'package:material_ui/material_ui.dart';

import '../l10n/language.dart';
import 'esora_logo.dart';
import 'palette.dart';
import 'version.dart';

/// 手机主页面共用左上角的菜单按钮和左侧导航抽屉。
class AppMenu extends InheritedWidget {
  const AppMenu({
    super.key,
    required this.open,
    required this.pickFromGallery,
    required this.isOpen,
    required super.child,
  });

  /// 窗口窄于这个宽度时收起导航栏，换成抽屉。
  static const breakpoint = 600.0;

  /// 打开抽屉。
  final VoidCallback open;
  final void Function(ValueChanged<String> onPicked) pickFromGallery;
  final bool isOpen;

  static AppMenu? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppMenu>();

  @override
  bool updateShouldNotify(AppMenu oldWidget) =>
      oldWidget.open != open ||
      oldWidget.pickFromGallery != pickFromGallery ||
      oldWidget.isOpen != isOpen;
}

/// 顶栏的菜单按钮，有导航栏时不显示。
class AppMenuButton extends StatelessWidget {
  const AppMenuButton({super.key, this.size = 40});

  final double size;

  /// 抽屉模式时返回按钮，否则 null（方便 `if (...) ...` 地放进一排里）。
  static Widget? maybe(BuildContext context, {double size = 40}) =>
      AppMenu.of(context) == null ? null : AppMenuButton(size: size);

  @override
  Widget build(BuildContext context) {
    final open = AppMenu.of(context)?.open;
    if (open == null) return const SizedBox.shrink();
    return SizedBox(
      width: size,
      height: size,
      child: IconButton(
        tooltip: context.l10n.menu,
        padding: EdgeInsets.zero,
        icon: const Icon(Icons.menu, size: 22, color: Palette.muted),
        onPressed: open,
      ),
    );
  }
}

/// 抽屉里的一项。
typedef AppMenuItem = ({IconData icon, String label, bool selected, VoidCallback onTap});

/// 抽屉只放跨页面导航，页面操作留在各自的工具栏里。
class AppDrawer extends StatelessWidget {
  const AppDrawer({super.key, required this.items});

  final List<AppMenuItem> items;

  @override
  Widget build(BuildContext context) {
    Widget tile(AppMenuItem item) {
      final color = item.selected ? Palette.accent : Palette.muted;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
        child: Material(
          color: item.selected ? Palette.raised : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: Semantics(
            selected: item.selected,
            button: true,
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () {
                Navigator.of(context).pop();
                item.onTap();
              },
              child: SizedBox(
                height: 48,
                child: Row(
                  children: [
                    const SizedBox(width: 14),
                    Icon(item.icon, size: 20, color: color),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(item.label, style: TextStyle(fontSize: 15, color: color)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Drawer(
      width: 248,
      backgroundColor: Palette.inset,
      shape: const RoundedRectangleBorder(),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 10),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 10, 10, 8),
              child: Row(
                children: [
                  const EsoraLogo(size: 28),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      appName,
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                  ),
                  IconButton(
                    tooltip: context.l10n.closeMenu,
                    icon: const Icon(Icons.close, size: 20, color: Palette.muted),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            for (final item in items) tile(item),
          ],
        ),
      ),
    );
  }
}

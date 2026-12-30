import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_menu.dart';
import 'compare_view.dart' show CompareView;
import 'generate_controller.dart';
import 'import_flow.dart' show focusInTextField;
import 'pin_board_view.dart' show PinBoardView;

/// 两页共用。先于输入框处理 Ctrl+Enter，避免多行提示词吃掉回车。
class GenerationShortcuts extends StatefulWidget {
  const GenerationShortcuts({
    super.key,
    required this.controller,
    required this.onSubmit,
    required this.child,
    this.active = true,
    this.director = false,
  });

  final GenerateController controller;
  final VoidCallback onSubmit;
  final Widget child;
  final bool active;
  final bool director;

  // MenuAnchor 不走 Navigator，鼠标点开时焦点也可能还在菜单外。
  static void toggleMenu(BuildContext context, MenuController menu) {
    if (menu.isOpen) return menu.close();
    final shortcuts = context.findAncestorStateOfType<_GenerationShortcutsState>();
    if (shortcuts?._menu?.isOpen != true) shortcuts?._menu = menu;
    menu.open();
  }

  static Widget textMenu(BuildContext context, EditableTextState field) {
    final shortcuts = field.context.findAncestorStateOfType<_GenerationShortcutsState>();
    final menu = const TextField().contextMenuBuilder!(context, field);
    return shortcuts == null ? menu : KeyedSubtree(key: shortcuts._textMenu, child: menu);
  }

  @override
  State<GenerationShortcuts> createState() => _GenerationShortcutsState();
}

class _GenerationShortcutsState extends State<GenerationShortcuts> {
  MenuController? _menu;
  final _textMenu = GlobalKey();

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_handle);
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_handle);
    super.dispose();
  }

  KeyEventResult _handle(KeyEvent event) {
    if (!mounted || !widget.active || event is KeyUpEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final key = event.logicalKey;
    final submit = keys.isControlPressed && key == LogicalKeyboardKey.enter;
    final delta = switch (key) {
      LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowLeft => -1,
      LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.arrowRight => 1,
      _ => 0,
    };
    if (!submit && (delta == 0 || keys.isControlPressed || keys.isMetaPressed)) {
      return KeyEventResult.ignored;
    }
    if (ModalRoute.isCurrentOf(context) == false ||
        context.getInheritedWidgetOfExactType<AppMenu>()?.isOpen == true ||
        _menu?.isOpen == true ||
        _textMenu.currentContext != null) {
      return KeyEventResult.ignored;
    }
    final focus = FocusManager.instance.primaryFocus?.context;
    if (submit) {
      final text = focus?.findAncestorWidgetOfExactType<EditableText>();
      if (text?.controller.value.isComposingRangeValid == true) return KeyEventResult.ignored;
      if (event is KeyDownEvent) widget.onSubmit();
      return KeyEventResult.handled;
    }
    final c = widget.controller;
    if (focusInTextField() ||
        focus?.findAncestorWidgetOfExactType<Slider>() != null ||
        (!widget.director &&
            (c.editingPositions ||
                focus?.findAncestorWidgetOfExactType<CompareView>() != null ||
                c.viewingPins ||
                focus?.findAncestorWidgetOfExactType<PinBoardView>() != null))) {
      return KeyEventResult.ignored;
    }
    if (c.selected != null || delta > 0) c.selectAdjacent(delta);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

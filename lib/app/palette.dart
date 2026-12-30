import 'package:material_ui/material_ui.dart';

import 'theme.dart';

abstract final class Palette {
  static ThemeStyle current = ThemeStyle('dark');

  static Color get background => current.background;
  static Color get panel => current.panel;
  static Color get raised => current.raised;
  static Color get hover => current.hover;
  static Color get inset => current.inset;
  static Color get accent => current.accent;
  static Color get price => current.price;
  static Color get extraUsage => current.extraUsage;
  static Color get text => current.text;
  static Color get muted => current.muted;
  static Color get danger => current.danger;
  static Color get dangerText => current.dangerText;

  // 默认主题沿用客户端原来的色值。
  static Color get faint => current.standard ? const Color(0x80ffffff) : current.faint;
  static Color get border => current.standard ? raised : current.border;
  static Color get warning => current.standard ? const Color(0xffff7878) : dangerText;
  static Color get onGold => current.standard ? background : current.onGold;
  static Color get onDanger => current.standard ? background : current.onDanger;
  static Color get added => current.standard ? const Color(0xff8bd8a6) : current.added;
}

/// 看大图时系统栏和图片底色一致。
final viewingGalleryPhoto = ValueNotifier(false);

import 'package:material_ui/material_ui.dart';

/// 官网生图页的配色（从官网页面量出来的）。
abstract final class Palette {
  /// 中间图片区的底色。
  static const background = Color(0xFF13152C);

  /// 左栏、卡片。
  static const panel = Color(0xFF191B31);

  /// 按钮、下拉框、选中的分段。
  static const raised = Color(0xFF22253F);

  /// 鼠标移上去时稍亮一点。
  static const hover = Color(0xFF2C3050);

  /// 输入框里面。
  static const inset = Color(0xFF0E0F21);

  /// 卡片边框，和按钮同色。
  static const border = Color(0xFF22253F);

  /// 浅金色：生成按钮、点数、选中的历史图。
  static const accent = Color(0xFFF5F3C2);

  /// 官网深色主题的额外体力段。
  static const extraUsage = Color(0xFF9773FF);

  static const text = Color(0xFFFFFFFF);

  /// 次要文字（70%）。
  static const muted = Color(0xB3FFFFFF);

  /// 小节标题这类更淡的文字（50%）。
  static const faint = Color(0x80FFFFFF);

  static const danger = Color(0xFFFF7A8A);

  /// 官网的警告色（提醒、超出上限的数字）。
  static const warning = Color(0xFFFF7878);
}

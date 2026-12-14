import 'dart:io';

import 'package:flutter/foundation.dart';

import '../l10n/language.dart';

/// 测试里切成手机（true）或电脑（false）；null 时看真实平台。
@visibleForTesting
bool? debugTouchOnly;

/// 手机上没有键盘和鼠标：快捷键、右键、Ctrl+点击这类提示不显示。
/// 手机上悬停提示靠长按弹出，提示里写键盘操作只会让人困惑。
/// 看真实平台而不是 defaultTargetPlatform：flutter test 里后者固定是 Android。
bool get touchOnly => debugTouchOnly ?? (Platform.isAndroid || Platform.isIOS);

/// 按钮提示带上快捷键，比如「撤销（Ctrl+Z）」；手机上只留「撤销」。
String withShortcut(String text, String shortcut) =>
    touchOnly ? text : tr.withShortcut(text, shortcut);

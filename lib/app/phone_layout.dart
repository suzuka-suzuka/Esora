import 'dart:ui' show Size;

/// 矮横屏仍然用手机控件。用窗口尺寸判断方向，避免软键盘让布局来回切换。
bool isShortLandscape(Size window) => window.height < 500 && window.width < 900;

/// 生成区和导演工具共用的切换条件。导航栏等会占用一部分窗口宽度。
bool usePhoneWorkspace(Size window, double availableWidth) =>
    availableWidth < 760 || isShortLandscape(window);

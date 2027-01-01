import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// 模拟安卓藏起和放回状态栏：窗口上面的边距跟着变。返回每次的请求（true 是藏）。
List<bool> mockStatusBar(WidgetTester t) {
  const channel = MethodChannel('esora/android');
  final messenger = t.binding.defaultBinaryMessenger;
  final shown = t.view.padding;
  final requests = <bool>[];
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method != 'hideStatusBar') return null;
    requests.add(call.arguments as bool);
    t.view.padding = requests.last
        ? FakeViewPadding(left: shown.left, right: shown.right, bottom: shown.bottom)
        : FakeViewPadding(
            left: shown.left,
            top: shown.top,
            right: shown.right,
            bottom: shown.bottom,
          );
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return requests;
}

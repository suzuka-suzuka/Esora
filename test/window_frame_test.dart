import 'package:esora/app/app.dart';
import 'package:esora/app/window_frame.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('自定义标题栏按钮、拖拽与最大化状态同步', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      const channel = MethodChannel('esora/window_test');
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'getState') {
          return <String, Object>{'maximized': false, 'focused': true};
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          builder: (context, child) => WindowFrame(
            channel: channel,
            enabled: true,
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Scaffold(body: Center(child: Text('内容区'))),
        ),
      );
      await tester.pumpAndSettle();

      expect(calls, contains('getState'));
      expect(find.text('Esora'), findsOneWidget);
      expect(find.text('内容区'), findsOneWidget);
      expect(find.bySemanticsLabel('最小化'), findsOneWidget);
      expect(find.bySemanticsLabel('最大化'), findsOneWidget);
      expect(find.bySemanticsLabel('关闭'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('最小化'));
      await tester.tap(find.bySemanticsLabel('最大化'));
      await tester.tap(find.bySemanticsLabel('关闭'));
      await tester.pump();
      expect(calls, containsAllInOrder(['getState', 'minimize', 'toggleMaximize', 'close']));

      // 拖拽标题区触发 startDragging
      await tester.drag(find.text('Esora'), const Offset(40, 0));
      await tester.pump(const Duration(milliseconds: 500));
      expect(calls, contains('startDragging'));

      // 模拟原生通知窗口进入最大化状态
      const codec = StandardMethodCodec();
      final message = codec.encodeMethodCall(
        const MethodCall('stateChanged', <String, Object>{'maximized': true, 'focused': true}),
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        message,
        (_) {},
      );
      await tester.pump();

      expect(find.bySemanticsLabel('向下还原'), findsOneWidget);
      expect(find.bySemanticsLabel('最大化'), findsNothing);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('禁用时不显示标题栏', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        builder: (context, child) => WindowFrame(
          enabled: false,
          child: child ?? const SizedBox.shrink(),
        ),
        home: const Scaffold(body: Text('纯内容')),
      ),
    );

    expect(find.text('纯内容'), findsOneWidget);
    expect(find.bySemanticsLabel('最小化'), findsNothing);
  });
}

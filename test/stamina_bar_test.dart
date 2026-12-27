import 'package:esora/api/generation.dart';
import 'package:esora/api/nai_client.dart';
import 'package:esora/app/palette.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/stamina_bar.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/test_stores.dart';

void main() {
  test('新装和旧版设置默认自动显示，用户开启始终显示后保存选择', () {
    expect(AppSettings().alwaysShowOpusUsageBar, isFalse);
    for (final old in [true, false]) {
      final settings = AppSettings.fromJson({'showFreeUsage': old});
      expect(settings.alwaysShowOpusUsageBar, isFalse);
      settings.alwaysShowOpusUsageBar = true;
      final saved = settings.toJson();
      expect(saved.containsKey('showFreeUsage'), isFalse);
      expect(AppSettings.fromJson(saved).alwaysShowOpusUsageBar, isTrue);
    }
  });

  test('两种体力分别低于 5% 才自动显示，始终显示仍须匹配模型和订阅', () {
    final c = GenerateController(
      settings: AppSettings(),
      settingsStore: MemorySettingsStore(),
      imageStore: UnusedImageStore(),
    );
    addTearDown(c.dispose);
    double? visible(double? regular, double extra, {int tier = 3, bool active = true}) {
      c.account = AccountInfo(
        anlas: 0,
        tier: tier,
        active: active,
        usagePercent: regular,
        purchasedPercent: extra,
      );
      return c.freeUsagePercent;
    }

    expect(c.freeUsagePercent, isNull);
    expect(visible(0, 0), 0);
    expect(visible(4.99, 4.99), 4.99);
    expect(visible(5, 0), isNull);
    expect(visible(0, 5), isNull);
    expect(visible(0, 400), isNull);
    expect(visible(73, 300), isNull);
    for (final always in [false, true]) {
      c.settings.alwaysShowOpusUsageBar = always;
      for (final model in ImageModel.values) {
        c.params.model = model;
        expect(visible(1, 1), model.isV5 ? 1 : null, reason: model.name);
        expect(visible(73, 300), always && model.isV5 ? 73 : null, reason: model.name);
      }
    }
    c.params.model = ImageModel.v5Full;
    expect(visible(0, 400), 0);
    expect(visible(105, 0), 105);
    expect(visible(null, 20), isNull);
    expect(visible(0, 0, tier: 2), isNull);
    expect(visible(0, 0, active: false), isNull);
  });

  testWidgets('体力条按总量缩放，每 100% 留圆弧缺口，普通与额外体力在同一段内无缝衔接', (t) async {
    final key = GlobalKey();
    Future<void> show(double regular, double extra) async {
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: RepaintBoundary(
              key: key,
              child: SizedBox(
                width: 418,
                child: StaminaBar(percent: regular, purchasedPercent: extra),
              ),
            ),
          ),
        ),
      );
    }

    // 直接检查渲染结果，避免只验证文字而遗漏空条、错误配色或错位的分隔。
    Future<Color Function(int, int)> snapshot() async {
      final frame = t.renderObject<RenderRepaintBoundary>(find.byKey(key));
      final bar = t.getRect(find.byType(CustomPaint)).shift(-t.getTopLeft(find.byKey(key)));
      expect(bar.size, const Size(400, 6));
      final data = await t.runAsync(() async {
        // 以两倍分辨率采样，避开 3px 圆角边缘的抗锯齿混色。
        final image = await frame.toImage(pixelRatio: 2);
        final bytes = await image.toByteData();
        image.dispose();
        return bytes;
      });
      final pixels = data!;
      return (int x, int y) {
        final row = (bar.top.round() + y) * 2;
        final column = (bar.left.round() + x) * 2;
        final offset = (row * frame.size.width.round() * 2 + column) * 4;
        return Color(0xff000000 | (pixels.getUint32(offset) >> 8));
      };
    }

    await show(35, 25);
    var pixel = await snapshot();
    expect(pixel(138, 2), Palette.accent);
    expect(pixel(141, 2), Palette.extraUsage);
    expect(pixel(238, 2), Palette.extraUsage);
    expect(pixel(241, 2), Palette.background);

    await show(73, 300);
    await t.pump(const Duration(milliseconds: 250));
    pixel = await snapshot();
    expect(pixel(300, 2), Palette.extraUsage);
    expect(pixel(340, 2), Palette.background);
    await t.pump(const Duration(milliseconds: 250));
    pixel = await snapshot();
    expect(pixel(77, 2), Palette.accent);
    expect(pixel(79, 2), Palette.extraUsage);
    expect(pixel(397, 2), Palette.extraUsage);
    for (final x in [107, 214, 321]) {
      expect(pixel(x, 0), Palette.background);
      expect(pixel(x - 5, 0), Palette.extraUsage);
    }

    await show(0, 400);
    await t.pumpAndSettle();
    pixel = await snapshot();
    for (final x in [4, 150, 250, 395]) {
      expect(pixel(x, 2), Palette.extraUsage);
    }
    for (final x in [100, 200, 300]) {
      expect(pixel(x, 0), Palette.background);
    }
    await show(100, 0);
    await t.pumpAndSettle();
    pixel = await snapshot();
    expect(pixel(100, 0), Palette.accent);
    expect(pixel(395, 2), Palette.accent);
    expect(find.textContaining('额外体力'), findsNothing);

    await show(0, 0);
    await t.pumpAndSettle();
    pixel = await snapshot();
    expect(pixel(2, 2), Palette.background);
    expect(find.text('Opus 免费生成剩余 0%'), findsOneWidget);
    expect(find.byType(Text), findsOneWidget);
  });
}

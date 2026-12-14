import 'package:esora/features/gallery/gallery_controller.dart';
import 'package:esora/features/gallery/gallery_page.dart';
import 'package:esora/features/gallery/thumbnails.dart';
import 'package:esora/features/generate/generate_page.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// 文件读写和解码运行在真实时钟上，回调和界面更新还需要测试时钟继续推进。
Future<void> pumpUntilIo(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 300 && !ready(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(ready(), isTrue, reason: '等待文件操作或界面更新超时');
}

/// 卸载界面会取消排队的缩略图。等已开始的图库扫描、缩略图和详情图解码结束再删目录。
Future<void> unmountImageUi(WidgetTester tester) async {
  // AppShell 启动后就扫描图库，即使还没有打开过图库页。
  final galleries = <GalleryController>{
    for (final page in tester.widgetList<GeneratePage>(
      find.byType(GeneratePage, skipOffstage: false),
    ))
      if (page.controller?.favorites case final GalleryController gallery) gallery,
    for (final page in tester.widgetList<GalleryPage>(
      find.byType(GalleryPage, skipOffstage: false),
    ))
      page.gallery,
  };
  await tester.pumpWidget(const SizedBox.shrink());
  await pumpUntilIo(
    tester,
    () =>
        galleries.every((g) => !g.loading) &&
        ThumbnailCache.instance.pending == 0 &&
        tester.binding.imageCache.pendingImageCount == 0,
  );
}

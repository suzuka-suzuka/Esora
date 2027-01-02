import 'dart:convert';
import 'dart:io';

import 'package:esora/api/generation.dart';
import 'package:esora/api/nai_client.dart';
import 'package:esora/app/app.dart';
import 'package:esora/app/shell.dart';
import 'package:esora/core/image_store.dart';
import 'package:esora/core/png_metadata.dart';
import 'package:esora/core/settings.dart';
import 'package:esora/core/touch.dart';
import 'package:esora/features/gallery/gallery_controller.dart';
import 'package:esora/features/gallery/gallery_detail.dart';
import 'package:esora/features/gallery/gallery_index.dart';
import 'package:esora/features/gallery/gallery_page.dart';
import 'package:esora/features/gallery/thumbnails.dart';
import 'package:esora/features/generate/generate_controller.dart';
import 'package:esora/features/generate/image_area.dart';
import 'package:esora/features/settings/settings_page.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'image_fields_test.dart' show hiddenPng, sampleImages;
import 'image_ops_test.dart' show solidPng;
import 'support/test_stores.dart';
import 'support/widget_io.dart';

final _sep = Platform.pathSeparator;

/// 写一张带 NovelAI 参数的 PNG。
Future<File> _naiPng(
  String path, {
  String prompt = '1girl, solo',
  int seed = 42,
  String? requestType,
  String? reqType,
  String source = 'NovelAI Diffusion V5 81E2A1BD',
  DateTime? time,
}) async {
  final png = await solidPng(16, 24);
  final comment = {
    'prompt': prompt,
    'uc': 'lowres',
    'seed': seed,
    'steps': 23,
    'scale': 5.5,
    'sampler': 'k_euler_ancestral',
    'request_type': ?requestType,
    'req_type': ?reqType,
    'v4_prompt': {
      'caption': {
        'base_caption': prompt,
        'char_captions': [
          {'char_caption': 'girl, red hair', 'centers': <Object>[]},
        ],
      },
    },
  };
  final bytes = writePngText(png, {
    'Software': 'NovelAI',
    'Source': source,
    'Description': prompt,
    'Comment': jsonEncode(comment),
  });
  final file = File(path)..createSync(recursive: true);
  file.writeAsBytesSync(bytes);
  if (time != null) file.setLastModifiedSync(time);
  return file;
}

Future<File> _plainPng(String path, {DateTime? time}) async {
  final file = File(path)..createSync(recursive: true);
  file.writeAsBytesSync(await solidPng(10, 10));
  if (time != null) file.setLastModifiedSync(time);
  return file;
}

/// 测试里不动回收站，直接删。
Future<List<String>> _delete(List<String> paths) async {
  for (final p in paths) {
    File(p).deleteSync();
  }
  return const [];
}

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('esora_gallery_'));
  tearDown(() => temp.deleteSync(recursive: true));

  group('读图', () {
    test('readPngInfo 读尺寸和文字块', () async {
      final f = await _naiPng('${temp.path}${_sep}a.png');
      final info = readPngInfo(f.path)!;
      expect((info.width, info.height), (16, 24));
      expect(info.text['Software'], 'NovelAI');
      expect(jsonDecode(info.text['Comment']!)['seed'], 42);
      expect(readPngInfo('${temp.path}${_sep}missing.png'), isNull);
      final txt = File('${temp.path}${_sep}b.png')..writeAsStringSync('not a png');
      expect(readPngInfo(txt.path), isNull);
    });

    test('按参数认模型和方式', () async {
      GalleryItem read(File f) => readGalleryItem(f.path, f.statSync());
      final t2i = read(await _naiPng('${temp.path}${_sep}t2i.png', prompt: 'cat, night'));
      expect(t2i.kind, GalleryKind.generate);
      expect(t2i.model, ImageModel.v5Full);
      expect(t2i.prompt, 'cat, night');
      expect(t2i.negative, 'lowres');
      expect(t2i.characters, ['girl, red hair']);
      expect((t2i.seed, t2i.steps, t2i.scale, t2i.sampler), (42, 23, 5.5, 'Euler Ancestral'));
      expect((t2i.width, t2i.height), (16, 24));
      expect(t2i.hasParams, true);

      final i2i = read(
        await _naiPng(
          '${temp.path}${_sep}i2i.png',
          requestType: 'Img2ImgRequest',
          source: 'NovelAI Diffusion V4.5 4BDE2A90',
        ),
      );
      expect((i2i.kind, i2i.model), (GalleryKind.img2img, ImageModel.v45Full));
      final inpaint = read(
        await _naiPng('${temp.path}${_sep}inp.png', requestType: 'NativeInfillingRequest'),
      );
      expect(inpaint.kind, GalleryKind.inpaint);

      final tool = read(await _naiPng('${temp.path}${_sep}tool.png', reqType: 'lineart'));
      expect((tool.kind, tool.kindLabel, tool.hasParams), (GalleryKind.director, '线稿', false));

      final plain = read(await _plainPng('${temp.path}${_sep}plain.png'));
      expect((plain.kind, plain.width, plain.hasParams), (GalleryKind.none, 10, false));

      final jpg = File('${temp.path}${_sep}x.jpg')..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0]);
      expect(read(jpg).kind, GalleryKind.none);
    });

    test('没有文字块的图按 EXIF 和透明度读出参数', () {
      GalleryItem read(String name, List<int> bytes) {
        final f = File('${temp.path}$_sep$name')..writeAsBytesSync(bytes);
        return readGalleryItem(f.path, f.statSync());
      }

      final png = read('hidden.png', hiddenPng());
      expect((png.kind, png.model, png.seed), (GalleryKind.generate, ImageModel.v4Full, 31));
      expect((png.width, png.height), (32, 128));
      for (final (name, type) in [('a.JPG', 'jpeg'), ('a.webp', 'webp'), ('a.png', 'png')]) {
        // 照片只读开头，后面再长也不影响。
        final item = read(name, [
          ...sampleImages[type]!,
          if (type == 'jpeg') ...List.filled(1 << 18, 0),
        ]);
        expect((item.prompt, item.model, item.seed), ('女孩, rain', ImageModel.v45Full, 77));
      }
      expect(read('hidden.webp', sampleImages['hiddenWebp']!).prompt, '1girl, 风');
    });

    test('扫文件夹：子文件夹也读，没变的直接用，改过的重读，同一个文件只算一次', () async {
      final root = '${temp.path}${_sep}images';
      final a = await _naiPng('$root${_sep}2026-12-10${_sep}a.png', seed: 1);
      await _naiPng('$root${_sep}2026-12-11${_sep}b.png', seed: 2);
      File('$root${_sep}notes.txt').writeAsStringSync('x');
      // 另加的文件夹在存图文件夹里面：里面的图不重复算。
      final first = scanGallerySync([root, '$root${_sep}2026-12-11'], {});
      expect(first.map((i) => i.seed).toSet(), {1, 2});
      expect(first, hasLength(2));

      final known = {for (final i in first) galleryPathKey(i.path): i};
      final again = scanGallerySync([root], known);
      expect(again.every((i) => identical(known[galleryPathKey(i.path)], i)), true);

      await _naiPng(a.path, seed: 9, time: DateTime(2030));
      final changed = scanGallerySync([root], known);
      expect(changed.map((i) => i.seed).toSet(), {9, 2});
    });

    test('索引存了能读回来', () async {
      final f = await _naiPng('${temp.path}${_sep}a.png');
      final item = readGalleryItem(f.path, f.statSync());
      final store = GalleryStore(File('${temp.path}${_sep}index.json'));
      expect(await store.load(), isEmpty);
      await store.save([item]);
      final back = (await store.load())[galleryPathKey(f.path)]!;
      expect(back.toJson(), item.toJson());
    });

    test('旧索引里没读到参数的图重新读，读到过的照用', () async {
      final file = File('${temp.path}${_sep}index.json');
      final store = GalleryStore(file);
      GalleryItem item(String path, GalleryKind kind) =>
          GalleryItem(path: path, size: 1, modified: 1, kind: kind);
      await store.save([item('a.png', GalleryKind.none), item('b.png', GalleryKind.generate)]);
      expect(await store.load(), hasLength(2));
      file.writeAsStringSync(
        jsonEncode({...jsonDecode(file.readAsStringSync()) as Map, 'version': 1}),
      );
      expect((await store.load()).keys, ['b.png']);
    });
  });

  group('GalleryController', () {
    late String root;
    late AppSettings settings;
    late GalleryController g;
    var saved = 0;

    setUp(() async {
      root = '${temp.path}${_sep}images';
      await _naiPng(
        '$root${_sep}d1${_sep}a.png',
        prompt: 'cat, night',
        seed: 111,
        time: DateTime(2026, 11, 30, 10),
      );
      await _naiPng(
        '$root${_sep}d2${_sep}b.png',
        prompt: 'dog, beach',
        seed: 222,
        source: 'NovelAI Diffusion V4.5 4BDE2A90',
        time: DateTime(2026, 12, 10, 9),
      );
      await _naiPng(
        '$root${_sep}d2${_sep}c.png',
        prompt: 'cat, day',
        seed: 333,
        requestType: 'Img2ImgRequest',
        time: DateTime(2026, 12, 10, 18),
      );
      await _plainPng('$root${_sep}d3${_sep}d.png', time: DateTime(2026, 12, 11, 8));
      settings = AppSettings();
      saved = 0;
      g = GalleryController(
        settings: settings,
        imageStore: ImageStore(Directory(root)),
        store: GalleryStore(File('${temp.path}${_sep}index.json')),
        onSettingsChanged: () => saved++,
        recycle: _delete,
      );
      await g.refresh();
    });

    tearDown(() => g.dispose());

    List<String> names(Iterable<GalleryItem> items) => [for (final i in items) i.name];

    test('切换存图目录保留旧图库和收藏，恢复默认后也不移动文件', () async {
      final original = g.visible.first;
      expect(await g.toggleFavorite([original]), 0);
      final target = Directory('${temp.path}$_sep新目录');
      await g.changeImageFolder(target);
      await g.refresh();
      expect(g.favoriteCount, 1);
      expect(g.total, 4);
      expect(settings.galleryFolders, [root]);
      expect(settings.imageFolder, target.path);
      final restored = AppSettings.fromJson(settings.toJson());
      expect(restored.previousImageFolders, {root});
      final images = ImageStore(Directory(root), customPath: restored.imageFolder);
      final saved = await images.save(await solidPng(5, 9), seed: 23);
      expect(saved.parent.path, target.path);
      await g.changeImageFolder(g.imageStore.defaultRoot);
      await g.refresh();
      expect(settings.imageFolder, isNull);
      expect(settings.galleryFolders, [target.path]);
      expect(g.favoriteCount, 1);
      expect(g.total, 5);
      expect(await saved.exists(), isTrue);
      expect(await File(original.path).exists(), isTrue);
    });

    test('存图目录不可用时保留当前目录和图库设置', () async {
      final path = g.visible.first.path;
      await expectLater(g.changeImageFolder(Directory(path)), throwsA(isA<FileSystemException>()));
      expect(g.imageStore.root.path, root);
      expect(settings.imageFolder, isNull);
      expect(settings.galleryFolders, isEmpty);
      expect(g.total, 4);
    });

    test('按天分组，最新的在前；可以倒过来', () {
      expect(g.total, 4);
      expect(names(g.visible), ['d.png', 'c.png', 'b.png', 'a.png']);
      expect(
        [for (final d in g.days) d.day],
        [DateTime(2026, 12, 11), DateTime(2026, 12, 10), DateTime(2026, 11, 30)],
      );
      expect(names(g.days[1].items), ['c.png', 'b.png']);
      g.newestFirst = false;
      expect(names(g.visible), ['a.png', 'b.png', 'c.png', 'd.png']);
      expect(settings.galleryNewestFirst, false);
      expect(g.months.map((m) => (m.month, m.count)), [
        (DateTime(2026, 12), 3),
        (DateTime(2026, 11), 1),
      ]);
      expect(g.daysOf(DateTime(2026, 12)).map((d) => d.count), [1, 2]);
    });

    test('搜索、按模型和方式筛、按范围筛', () {
      g.query = 'cat';
      expect(names(g.visible), ['c.png', 'a.png']);
      g.query = 'cat night';
      expect(names(g.visible), ['a.png']);
      g.query = '222';
      expect(names(g.visible), ['b.png']);
      g.query = '';
      g.model = ImageModel.v45Full;
      expect(names(g.visible), ['b.png']);
      g.model = null;
      g.kind = GalleryKind.img2img;
      expect(names(g.visible), ['c.png']);
      g.kind = GalleryKind.none;
      expect(names(g.visible), ['d.png']);
      g.kind = null;
      expect(g.models, [ImageModel.v5Full, ImageModel.v45Full]);

      g.chooseMonth(DateTime(2026, 12));
      expect(names(g.visible), ['d.png', 'c.png', 'b.png']);
      g.chooseDay(DateTime(2026, 12, 10));
      expect(names(g.visible), ['c.png', 'b.png']);
      g.choosePlace(GalleryScope.folder('$root${_sep}d1'));
      expect(names(g.visible), ['a.png']);
    });

    test('地点和日期同时筛选：能保留日期就保留，再选一次退回上级', () async {
      final d2 = GalleryScope.folder('$root${_sep}d2');
      final month = DateTime(2026, 12);
      final day = DateTime(2026, 12, 10);
      await g.toggleFavorite([g.visible.first, g.visible[1]]);
      g.chooseMonth(month);
      g.chooseDay(day);
      g.choosePlace(d2);
      expect(names(g.visible), ['c.png', 'b.png']);
      expect(g.scope.day, day);
      expect(g.months, [(month: month, count: 2)]);
      expect(g.daysOf(month), [(day: day, count: 2)]);

      g.choosePlace(const GalleryScope.favorites());
      expect(names(g.visible), ['c.png']);
      expect(g.months, [(month: month, count: 2)]);
      expect(g.daysOf(month).map((d) => d.count), [1, 1]);
      g.choosePlace(const GalleryScope.favorites());
      expect(g.scope.kind, ScopeKind.all);
      expect(g.scope.day, day);
      expect(names(g.visible), ['c.png', 'b.png']);

      g.chooseDay(day);
      expect(g.scope.day, isNull);
      expect(g.scope.month, month);
      g.chooseDay(day);
      g.chooseMonth(month);
      expect(g.scope.day, isNull);
      expect(g.scope.month, month);
      g.chooseMonth(month);
      expect(g.scope, const GalleryScope.all());
      expect(g.visible, hasLength(4));

      g.chooseDay(DateTime(2026, 11, 30));
      g.choosePlace(d2);
      expect(g.scope, d2);
      g.choosePlace(d2);
      expect(g.scope, const GalleryScope.all());
      g.chooseMonth(month);
      g.choosePlace(d2);
      g.choosePlace(const GalleryScope.all());
      expect(g.scope, const GalleryScope.all());
      expect(g.visible, hasLength(4));

      // 还在范围里的接着选中，看不到的不留。
      final shown = g.visible;
      g.tap(shown[1]);
      g.chooseMonth(month);
      expect(names(g.selection), ['c.png']);
      g.choosePlace(GalleryScope.folder('$root${_sep}d1'));
      expect(g.selection, isEmpty);
      g.choosePlace(const GalleryScope.all());
      g.tap(shown[1]);
      g.tap(shown[3], toggle: true);
      expect(names(g.selection), ['c.png', 'a.png']);
      g.chooseMonth(month);
      expect(names(g.selection), ['c.png']);
    });

    test('Ctrl 加减、Shift 选一段', () {
      final list = g.visible;
      g.tap(list[0]);
      expect(names(g.selection), ['d.png']);
      g.tap(list[2], toggle: true);
      expect(names(g.selection), ['d.png', 'b.png']);
      g.tap(list[0], toggle: true);
      expect(names(g.selection), ['b.png']);
      g.tap(list[1]);
      g.tap(list[3], range: true);
      expect(names(g.selection), ['c.png', 'b.png', 'a.png']);
      expect(g.isSelected(list[0]), false);
      g.clearSelection();
      expect(names(g.selection), ['a.png']);
      expect(g.step(-1)?.name, 'b.png');
      g.selectAll();
      expect(g.selection, hasLength(4));
    });

    test('拖缩略图大小时不存设置，松手才存', () {
      g.setThumbSize(200, save: false);
      g.setThumbSize(230, save: false);
      expect(g.thumbSize, 230);
      expect(saved, 0);
      g.setThumbSize(240);
      expect(saved, 1);
      g.setThumbSize(9999);
      expect(g.thumbSize, 320);
    });

    String favDir() => '$root$_sep收藏';

    test('收藏：复制一份到收藏文件夹，原图标星、只显示一张；再点一次删掉那份', () async {
      final b = g.visible[2];
      expect(await g.toggleFavorite([b]), 0);
      final copy = File('${favDir()}${_sep}b.png');
      expect(copy.readAsBytesSync(), File(b.path).readAsBytesSync());
      expect(copy.lastModifiedSync().millisecondsSinceEpoch, b.modified);
      expect(g.isFavorite(b), true);
      expect(g.total, 4);
      expect(names(g.visible), ['d.png', 'c.png', 'b.png', 'a.png']);
      g.scope = const GalleryScope.favorites();
      expect([for (final i in g.visible) i.path], [b.path]);
      expect(g.favoriteCount, 1);
      // 重新读文件夹也认得出来。
      await g.refresh();
      expect(g.total, 4);
      expect(g.favoriteCount, 1);

      await g.toggleFavorite([b]);
      expect(copy.existsSync(), false);
      expect(File(b.path).existsSync(), true);
      expect(g.visible, isEmpty);
      expect(g.total, 4);
    });

    test('收藏文件夹里自己放的图算收藏；取消时挪回存图文件夹；重名的换个名字', () async {
      await _plainPng('${favDir()}${_sep}x.png', time: DateTime(2026, 12, 5));
      await _plainPng('${favDir()}${_sep}d.png', time: DateTime(2026, 12, 6));
      await g.refresh();
      expect(g.total, 6);
      g.scope = const GalleryScope.favorites();
      expect(names(g.visible), ['d.png', 'x.png']);

      final x = g.visible[1];
      g.tap(x);
      await g.toggleFavorite([x]);
      expect(File(x.path).existsSync(), false);
      expect(File('$root${_sep}x.png').existsSync(), true);
      expect(g.total, 6);
      expect(g.focused?.path, '$root${_sep}x.png');
      expect(names(g.visible), ['d.png']);

      g.scope = const GalleryScope.all();
      final d = g.visible.firstWhere((i) => i.path.endsWith('d3${_sep}d.png'));
      await g.toggleFavorite([d]);
      expect(File('${favDir()}${_sep}d (2).png').existsSync(), true);
      expect(g.isFavorite(d), true);
    });

    test('按文件收藏（生成页用）：刚生成、图库还没读到的图也行', () async {
      final fresh = await _naiPng('$root${_sep}new.png', time: DateTime(2026, 12, 11, 20));
      expect(g.isFavoriteFile(fresh.path), false);
      expect(await g.toggleFavoriteFile(fresh.path), true);
      expect(File('${favDir()}${_sep}new.png').existsSync(), true);
      expect(g.isFavoriteFile(fresh.path), true);
      expect(g.total, 5);
      expect(await g.toggleFavoriteFile(fresh.path), true);
      expect(File('${favDir()}${_sep}new.png').existsSync(), false);
      expect(await g.toggleFavoriteFile('$root${_sep}missing.png'), false);
    });

    test('以前只记在设置里的收藏，读图时复制进收藏文件夹', () async {
      final b = g.visible[2];
      final s2 = AppSettings()..galleryFavorites.add(b.path);
      var saved2 = 0;
      final g2 = GalleryController(
        settings: s2,
        imageStore: ImageStore(Directory(root)),
        onSettingsChanged: () => saved2++,
        recycle: _delete,
      );
      await g2.refresh();
      expect(File('${favDir()}${_sep}b.png').existsSync(), true);
      expect(s2.galleryFavorites, isEmpty);
      expect(saved2, 1);
      expect(g2.favoriteCount, 1);
      expect(g2.total, 4);
      g2.dispose();
    });

    test('删除：文件没了，换成后面那张，收藏也拿掉', () async {
      final c = g.visible[1];
      await g.toggleFavorite([c]);
      g.tap(c);
      final removed = await g.delete([c]);
      expect(names(removed), ['c.png']);
      expect(File(c.path).existsSync(), false);
      expect(File('${favDir()}${_sep}c.png').existsSync(), false, reason: '收藏里那份也一起移走');
      expect(g.total, 3);
      expect(g.focused?.name, 'b.png');
      expect(g.favoriteCount, 0);
      // 索引里也没了：重开以后不会冒出来。
      final index = await GalleryStore(File('${temp.path}${_sep}index.json')).load();
      expect(index.containsKey(galleryPathKey(c.path)), false);
    });

    test('加文件夹：读里面的图；重复的不加', () async {
      expect(g.addFolder(root), false);
      final other = '${temp.path}${_sep}downloads';
      await _naiPng('$other${_sep}x.png', seed: 999);
      expect(g.addFolder(other), true);
      expect(settings.galleryFolders, [other]);
      await g.refresh();
      expect(g.total, 5);
      g.scope = GalleryScope.folder(other);
      expect(names(g.visible), ['x.png']);
      g.removeFolder(other);
      expect(g.scope.kind, ScopeKind.all);
      await g.refresh();
      expect(g.total, 4);
    });

    test('直接加图：复制到今天的文件夹并选中，原件不动；重名加序号；已经在图库里的、读不了的不加', () async {
      final other = '${temp.path}${_sep}downloads';
      final outside = await _naiPng(
        '$other${_sep}x.png',
        prompt: 'fox',
        seed: 999,
        time: DateTime(2020, 1, 2),
      );
      final gif = File('$other${_sep}y.gif')..writeAsBytesSync([71, 73, 70]);
      final broken = File('$other${_sep}z.png')..writeAsBytesSync([1, 2, 3]);

      final result = await g.addImages([
        for (final f in [outside, gif, broken]) XFile(f.path),
      ]);
      expect(result, (added: 1, failed: 2));
      expect(g.total, 5);
      final added = g.focused!;
      expect(added.name, 'x.png');
      expect(added.path, startsWith('$root$_sep'));
      expect(added.seed, 999);
      // 算今天加的，不排到原图的日期里去。
      expect(DateTime.now().difference(added.time).inMinutes, lessThan(5));
      expect(outside.existsSync(), true);

      expect(await g.addImages([XFile(outside.path)]), (added: 1, failed: 0));
      expect(g.focused!.name, 'x_2.png');

      // 图库文件夹里的图拖回来：不再存一份，只选中它。
      expect(await g.addImages([XFile(added.path)]), (added: 0, failed: 0));
      expect(g.focused, added);
      expect(g.total, 6);

      // 重新扫一遍还是这些。
      await g.refresh();
      expect(g.total, 6);
    });
  });

  group('界面', () {
    Finder rail(String label) =>
        find.descendant(of: find.byType(NavRail), matching: find.text(label));

    Widget app(Widget home) => MaterialApp(
      theme: buildTheme(),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );

    testWidgets('导航栏切换生成、图库、设置；菜单换成两个按钮，点数框没有刷新按钮', (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = AppSettings();
      await tester.pumpWidget(
        app(
          AppShell(
            settings: settings,
            settingsStore: MemorySettingsStore(),
            imageStore: ImageStore(Directory('${temp.path}${_sep}images')),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('生成 1 张图'), findsOneWidget);
      expect(find.byTooltip('导演工具'), findsWidgets);
      expect(find.byTooltip('提示词片段'), findsWidgets);
      expect(find.byIcon(Icons.menu), findsNothing);
      expect(find.byIcon(Icons.refresh), findsNothing);

      await tester.tap(rail('图库'));
      await pumpUntilIo(tester, () => find.text('还没有图').evaluate().isNotEmpty);
      expect(find.byType(GalleryPage), findsOneWidget);
      expect(find.text('还没有图'), findsOneWidget);
      expect(find.text('生成 1 张图').hitTestable(), findsNothing);

      await tester.tap(rail('设置'));
      await tester.pump();
      expect(find.text('星绘'), findsOneWidget);
      expect(find.text('服务地址'), findsNothing);
      await tester.tap(find.text('界面'));
      await tester.pump();
      expect(find.text('页面布局'), findsOneWidget);

      await tester.tap(rail('生成'));
      await tester.pump();
      expect(find.text('生成 1 张图').hitTestable(), findsOneWidget);

      // 没连接就生成：切到设置页。
      await tester.tap(find.text('生成 1 张图'));
      await tester.pump();
      await tester.pump();
      expect(find.text('请先连接绘图服务'), findsOneWidget);
      expect(find.byType(SettingsPage).hitTestable(), findsOneWidget);
      await unmountImageUi(tester);
    });

    testWidgets('设置页：改了马上写进设置并通知保存', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = AppSettings();
      var changed = 0;
      await tester.pumpWidget(
        app(
          Scaffold(
            body: SettingsPage(
              settings: settings,
              imageStore: ImageStore(Directory(temp.path)),
              onChanged: () => changed++,
            ),
          ),
        ),
      );
      await tester.tap(find.text('第三方服务'));
      await tester.pump();
      await tester.enterText(find.byType(TextField).first, ' https://relay.example.com ');
      expect(settings.baseUrl, isEmpty);
      expect(changed, 0);
      await tester.enterText(find.byType(TextField).last, ' abc ');
      expect(settings.baseUrl, 'https://relay.example.com');
      expect(settings.apiKey, 'abc');
      expect(changed, 1);
      await tester.tap(find.text('提示词'));
      await tester.pump();
      await tester.tap(find.text('标签补全'));
      await tester.pump();
      expect(settings.tagSuggestions, false);
      expect(changed, 2);
      await tester.tap(find.text('界面'));
      await tester.pumpAndSettle();
      final alwaysShow = find.text('始终显示 Opus 额度条');
      await tester.ensureVisible(alwaysShow);
      await tester.tap(alwaysShow);
      await tester.pumpAndSettle();
      expect(settings.alwaysShowOpusUsageBar, true);
      expect(changed, 3);
      await tester.tap(find.text('图片和文件'));
      await tester.pump();
      expect(find.text(temp.path), findsOneWidget);
    });

    testWidgets('设置页：代理切到手动、填地址，填错标红；测试连接用传进来的客户端', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = AppSettings(baseUrl: 'https://relay.example.com', apiKey: 'skr_x');
      final seen = <AppSettings>[];
      await tester.pumpWidget(
        app(
          Scaffold(
            body: SettingsPage(
              settings: settings,
              imageStore: ImageStore(Directory(temp.path)),
              onChanged: () {},
              clientFactory: (s) {
                seen.add(s);
                return NaiClient(
                  baseUrl: s.baseUrl,
                  apiKey: s.apiKey,
                  httpClient: MockClient(
                    (_) async => http.Response(
                      jsonEncode({
                        'tier': 3,
                        'active': true,
                        'trainingStepsLeft': {'fixedTrainingStepsLeft': 120},
                      }),
                      200,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      expect(find.text('跟随系统'), findsOneWidget);
      expect(find.byType(TextField), findsNWidgets(2));

      await tester.tap(find.text('跟随系统'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('手动设置').last);
      await tester.pumpAndSettle();
      expect(settings.proxyMode, ProxyMode.manual);
      expect(find.byType(TextField), findsNWidgets(3));

      await tester.enterText(find.byType(TextField).at(2), 'socks5://127.0.0.1:7891');
      await tester.pump();
      expect(settings.proxyAddress, 'socks5://127.0.0.1:7891');
      expect(find.textContaining('不支持 SOCKS 代理'), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(2), ' 127.0.0.1:7890 ');
      await tester.pumpAndSettle();
      expect(settings.proxyAddress, '127.0.0.1:7890');
      expect(find.textContaining('不支持 SOCKS 代理'), findsNothing);

      await tester.tap(find.text('测试连接'));
      await tester.pumpAndSettle();
      expect(seen.single.proxyAddress, '127.0.0.1:7890');
      expect(find.textContaining('连接成功'), findsOneWidget);

      await tester.tap(find.text('手动设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('不使用代理').last);
      await tester.pumpAndSettle();
      expect(settings.proxyMode, ProxyMode.none);
      expect(find.textContaining('连接成功'), findsNothing);
      expect(find.text('所有请求直接连接，不走代理'), findsOneWidget);
      // 切走再切回来，填过的地址还在。
      expect(settings.proxyAddress, '127.0.0.1:7890');
    });

    testWidgets('图库页：选中看参数，收藏，用作基础图回生成页，Delete 移走', (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final root = '${temp.path}${_sep}images';
      final files = (await tester.runAsync(() async {
        return [
          await _naiPng('$root${_sep}a.png', prompt: 'cat, night', time: DateTime(2026, 12, 1)),
          await _naiPng('$root${_sep}b.png', prompt: 'dog, beach', time: DateTime(2026, 12, 2)),
        ];
      }))!;
      final settings = AppSettings();
      final store = MemorySettingsStore();
      final images = ImageStore(Directory(root));
      final c = GenerateController(settings: settings, settingsStore: store, imageStore: images);
      final g = GalleryController(
        settings: settings,
        imageStore: images,
        onSettingsChanged: c.settingsChanged,
        recycle: _delete,
      );
      var opened = 0;
      await tester.pumpWidget(
        app(
          Scaffold(
            body: GalleryPage(
              gallery: g,
              controller: c,
              onOpenGenerate: () => opened++,
              onOpenDirector: () {},
            ),
          ),
        ),
      );
      await pumpUntilIo(tester, () => g.loaded);
      expect(find.text('2 张'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey(files[0].path)));
      await tester.pump();
      expect(find.text('cat, night'), findsOneWidget);
      expect(find.text('a.png'), findsOneWidget);

      final dock = find.byType(GalleryItemDetail);
      expect(find.descendant(of: dock, matching: find.byType(ThumbImage)), findsNothing);
      for (final label in ['复用参数', '用作基础图', 'Vibe 迁移', '精准参考', '导演工具', '另存无参数副本']) {
        expect(find.descendant(of: dock, matching: find.text(label)).hitTestable(), findsOneWidget);
      }
      for (final label in ['收藏', '复制图片', '另存为', '移到回收站']) {
        expect(find.byTooltip(label), findsNothing);
        expect(find.descendant(of: dock, matching: find.text(label)), findsNothing);
      }
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byKey(ValueKey(files[0].path))));
      await tester.pump();
      await tester.tap(find.byTooltip('收藏'));
      await pumpUntilIo(tester, () => find.byTooltip('取消收藏').evaluate().isNotEmpty);
      final copy = File('$root$_sep收藏${_sep}a.png');
      expect(copy.existsSync(), true);
      expect(find.byTooltip('取消收藏'), findsOneWidget);

      await mouse.removePointer();
      await tester.pump();
      expect(find.byTooltip('取消收藏'), findsNothing);

      await tester.tap(find.text('用作基础图'));
      await pumpUntilIo(tester, () => opened == 1);
      expect(c.baseImage, isNotNull);
      expect(opened, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(find.text('移到回收站？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '移到回收站'));
      await pumpUntilIo(tester, () => find.text('dog, beach').evaluate().isNotEmpty);
      expect(files[0].existsSync(), false);
      expect(g.total, 1);
      expect(copy.existsSync(), false);
      // 删掉后看的是剩下那张。
      expect(find.text('dog, beach'), findsOneWidget);

      await unmountImageUi(tester);
      g.dispose();
      c.dispose();
    });

    testWidgets('图库页：悬停按钮操作指针下的图，筛选时同时保留地点和日期', (tester) async {
      tester.view.physicalSize = const Size(1400, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(() => debugTouchOnly = null);
      final root = '${temp.path}${_sep}images';
      await tester.runAsync(() async {
        await _naiPng('$root${_sep}a.png', prompt: 'stars, ' * 100, time: DateTime(2025, 12, 1));
        await _naiPng('$root${_sep}b.png', time: DateTime(2025, 11, 9));
      });
      final settings = AppSettings();
      final images = ImageStore(Directory(root));
      final c = GenerateController(
        settings: settings,
        settingsStore: MemorySettingsStore(),
        imageStore: images,
      );
      final g = GalleryController(settings: settings, imageStore: images, recycle: _delete);
      await tester.pumpWidget(
        app(
          Scaffold(
            body: GalleryPage(
              gallery: g,
              controller: c,
              onOpenGenerate: () {},
              onOpenDirector: () {},
            ),
          ),
        ),
      );
      await pumpUntilIo(tester, () => g.loaded);
      final chosen = g.visible.first;
      final other = g.visible.last;
      await tester.tap(find.byKey(ValueKey(chosen.path)));
      await tester.pump();
      final dock = find.byType(GalleryItemDetail);
      final scroll = find.descendant(of: dock, matching: find.byType(ListView));
      final reuse = find.text('复用参数');
      final before = tester.getTopLeft(reuse);
      final list = tester.widget<ListView>(scroll).controller!;
      expect(list.position.maxScrollExtent, greaterThan(0));
      list.jumpTo(list.position.maxScrollExtent);
      await tester.pump();
      expect(tester.getTopLeft(reuse), before);
      tester.view.physicalSize = const Size(1400, 520);
      await tester.pump();
      final clean = find.text('另存无参数副本');
      await tester.ensureVisible(clean);
      await tester.pump();
      expect(clean.hitTestable(), findsOneWidget);
      expect(find.descendant(of: scroll, matching: clean), findsOneWidget);
      tester.view.physicalSize = const Size(1400, 640);
      await tester.pump();
      final target = find.byKey(ValueKey(other.path));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(target));
      await tester.pump();
      final actions = find.descendant(of: target, matching: find.byType(Tooltip));
      expect(tester.widgetList<Tooltip>(actions).map((t) => t.message), [
        '收藏',
        '复制图片',
        '另存为',
        '移到回收站',
      ]);
      await tester.tap(find.byTooltip('收藏'));
      await pumpUntilIo(tester, () => find.byTooltip('取消收藏').evaluate().isNotEmpty);
      expect(g.isFavorite(other), isTrue);
      expect(g.isFavorite(chosen), isFalse);
      expect(g.selection, [chosen]);
      await tester.tap(find.byTooltip('移到回收站'));
      await tester.pumpAndSettle();
      expect(find.textContaining('b.png'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(g.selection, [chosen]);

      g.selectAll();
      await tester.pump();
      expect(actions, findsNothing);
      expect(find.text('已选 2 张'), findsOneWidget);
      g.clearSelection();
      await tester.pump();
      expect(actions, findsNWidgets(4));
      g.setThumbSize(159);
      await tester.pumpAndSettle();
      expect(actions, findsNothing);
      debugTouchOnly = true;
      g.setThumbSize(160);
      await tester.pumpAndSettle();
      expect(actions, findsNothing);
      debugTouchOnly = false;
      await mouse.removePointer();
      await tester.pump();

      expect(
        tester.getTopLeft(find.text('文件夹')).dy,
        lessThan(tester.getTopLeft(find.text('日期')).dy),
      );
      Future<void> choose(String label) async {
        await tester.tap(find.text(label));
        await tester.pump();
      }

      await choose('2025 年 12 月');
      await choose('12 月 1 日');
      await choose('存图文件夹');
      expect(g.scope.day, DateTime(2025, 12, 1));
      expect(g.scope.kind, ScopeKind.folder);
      await choose('收藏');
      expect(g.scope.month, isNull);
      expect(find.text('2025 年 12 月'), findsNothing);
      expect(g.visible, [other]);
      await choose('收藏');
      expect(g.scope, const GalleryScope.all());
      await choose('2025 年 12 月');
      await choose('2025 年 12 月');
      expect(find.text('12 月 1 日'), findsNothing);
      expect(g.visible, hasLength(2));
      await unmountImageUi(tester);
      g.dispose();
      c.dispose();
    });

    testWidgets('图库页：拖进来、Ctrl+V 粘贴都加进图库；焦点在搜索框时不接粘贴', (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final other = '${temp.path}${_sep}downloads$_sep';
      final (dropped, copied) = (await tester.runAsync(() async {
        return (
          await _naiPng('${other}x.png', prompt: 'fox, snow'),
          await _naiPng('${other}y.png', prompt: 'owl, forest'),
        );
      }))!;
      var clipboard = [copied.path];
      const channel = MethodChannel('pasteboard');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'files' ? clipboard : null,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final settings = AppSettings();
      final images = ImageStore(Directory('${temp.path}${_sep}images'));
      final c = GenerateController(
        settings: settings,
        settingsStore: MemorySettingsStore(),
        imageStore: images,
      );
      final g = GalleryController(settings: settings, imageStore: images, recycle: _delete);
      final page = app(
        Scaffold(
          body: GalleryPage(
            gallery: g,
            controller: c,
            onOpenGenerate: () {},
            onOpenDirector: () {},
          ),
        ),
      );
      await tester.pumpWidget(page);
      await pumpUntilIo(tester, () => g.loaded);
      expect(find.byTooltip('添加图片'), findsOneWidget);

      DropTarget target() => tester.widget<DropTarget>(find.byType(DropTarget));
      target().onDragEntered!(
        DropEventDetails(localPosition: Offset.zero, globalPosition: Offset.zero),
      );
      await tester.pump();
      expect(find.text('松开导入'), findsOneWidget);
      target().onDragDone!(
        DropDoneDetails(
          files: [DropItemFile(dropped.path)],
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await pumpUntilIo(tester, () => find.text('已添加 1 张图').evaluate().isNotEmpty);
      expect(find.text('松开导入'), findsNothing);
      expect(find.text('fox, snow'), findsOneWidget, reason: '右边显示刚加的那张');

      Future<void> paste() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
      }

      await paste();
      await pumpUntilIo(tester, () => g.total == 2);
      expect(g.focused!.name, 'y.png');

      await tester.tap(find.byType(TextField));
      await tester.pump();
      await paste();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      expect(g.total, 2);

      await tester.pump(const Duration(seconds: 4));
      await unmountImageUi(tester);
      g.dispose();
      c.dispose();
    });

    testWidgets('图库页：今天和昨天的图不写日期，更早的照常写', (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final root = '${temp.path}${_sep}images';
      final now = DateTime.now();
      await tester.runAsync(() async {
        for (final (i, time) in [
          now,
          DateTime(now.year, now.month, now.day - 1, 12),
          DateTime(2024, 2, 29, 12),
        ].indexed) {
          await _plainPng('$root$_sep$i.png', time: time);
        }
      });
      final settings = AppSettings()..galleryThumbSize = 96;
      final images = ImageStore(Directory(root));
      final c = GenerateController(
        settings: settings,
        settingsStore: MemorySettingsStore(),
        imageStore: images,
      );
      final g = GalleryController(settings: settings, imageStore: images, recycle: _delete);
      await tester.pumpWidget(
        app(
          Scaffold(
            body: GalleryPage(
              gallery: g,
              controller: c,
              onOpenGenerate: () {},
              onOpenDirector: () {},
            ),
          ),
        ),
      );
      await pumpUntilIo(tester, () => g.loaded);
      for (final title in ['今天', '昨天', '2024 年 2 月 29 日']) {
        expect(find.text(title), findsOneWidget);
      }
      await unmountImageUi(tester);
      g.dispose();
      c.dispose();
    });

    testWidgets('图库页：缩略图按原比例排成等高行，↑ ↓ 换到上下行最近的那张', (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final root = '${temp.path}${_sep}images';
      // 10 张方图，同一天，越后面越新。
      final files = (await tester.runAsync(() async {
        return [
          for (var i = 0; i < 10; i++)
            await _plainPng('$root$_sep$i.png', time: DateTime(2026, 12, 1, 8, i)),
        ];
      }))!;
      final settings = AppSettings()..galleryThumbSize = 96;
      final store = MemorySettingsStore();
      final images = ImageStore(Directory(root));
      final c = GenerateController(settings: settings, settingsStore: store, imageStore: images);
      final g = GalleryController(settings: settings, imageStore: images, recycle: _delete);
      await tester.pumpWidget(
        app(
          Scaffold(
            body: GalleryPage(
              gallery: g,
              controller: c,
              onOpenGenerate: () {},
              onOpenDirector: () {},
            ),
          ),
        ),
      );
      await pumpUntilIo(tester, () => g.loaded);

      // 中间宽 1400 - 220 - 340 - 两边 32 = 808：一行 8 张方图（94 高），第二行 2 张（96 高，不拉伸）。
      Rect box(int i) => tester.getRect(find.byKey(ValueKey(files[i].path)));
      expect(box(9).width, closeTo(box(9).height, 0.01));
      expect(box(9).top, box(2).top);
      expect(box(1).top, greaterThan(box(2).bottom));
      expect(box(1).height, 96);

      await tester.tap(find.byKey(ValueKey(files[9].path)));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(g.focused?.name, '1.png');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(g.focused?.name, '8.png');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(g.focused?.name, '8.png', reason: '最上面一行再往上不动');

      await unmountImageUi(tester);
      g.dispose();
      c.dispose();
    });

    testWidgets('图库页：围绕选中图整片缩放，松手重排后再解码，点击轨道直接滑动', (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final root = '${temp.path}${_sep}images';
      final files = (await tester.runAsync(() async {
        return [
          for (var i = 0; i < 120; i++)
            await _plainPng('$root$_sep$i.png', time: DateTime(2026, 12, 1 + i ~/ 30, 8, i % 30)),
        ];
      }))!;
      final settings = AppSettings()..galleryThumbSize = 220;
      final store = MemorySettingsStore();
      final images = ImageStore(Directory(root));
      final c = GenerateController(settings: settings, settingsStore: store, imageStore: images);
      final g = GalleryController(settings: settings, imageStore: images, recycle: _delete);
      await tester.pumpWidget(
        app(
          Scaffold(
            body: GalleryPage(
              gallery: g,
              controller: c,
              onOpenGenerate: () {},
              onOpenDirector: () {},
            ),
          ),
        ),
      );
      await pumpUntilIo(tester, () => g.loaded);
      final grid = find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(grid).position;
      position.jumpTo(1450);
      await tester.pump();

      Finder image(int i) => find.byKey(ValueKey(files[i].path));
      Rect box(int i) => tester.getRect(image(i));
      final anchor = image(88);
      final decoded = find.descendant(of: anchor, matching: find.byType(ThumbImage));
      int bucket() => tester.widget<ThumbImage>(decoded).bucket;
      // 未选图时，屏幕中间那一张保持不动。拖动暂停半秒才重新排满。
      final middle = box(88);
      expect(g.focused, isNull);
      g.setThumbSize(240, save: false);
      await tester.pump();
      expect((box(88).center - middle.center).distance, lessThan(0.5));
      await tester.pump(const Duration(milliseconds: 400));
      expect(box(88).height / middle.height, closeTo(240 / 220, 0.001));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pumpAndSettle();
      expect(box(88).center.dy, closeTo(middle.center.dy, 0.5));
      expect(box(88).height, greaterThan(middle.height * 1.2));
      g.setThumbSize(220);
      await tester.pumpAndSettle();

      await tester.tap(anchor);
      await tester.pumpAndSettle();
      final element = tester.element(decoded);
      final before = box(88);
      final neighbor = box(87);
      expect(bucket(), 256);
      expect(find.byType(ThumbImage).evaluate().length, lessThan(80));
      expect(g.focused!.path, files[88].path);

      g.setThumbSize(260, save: false);
      await tester.pump();
      expect(box(88).center.dy, closeTo(before.center.dy, 0.5));
      g.setThumbSize(300, save: false);
      await tester.pump();
      final scaled = box(88);
      expect((scaled.center - before.center).distance, lessThan(0.5));
      expect(scaled.height / before.height, closeTo(300 / 220, 0.001));
      expect(
        (box(87).center - scaled.center).dx,
        closeTo((neighbor.center - before.center).dx * 300 / 220, 0.5),
      );
      expect(box(87).top, closeTo(scaled.top, 0.5));
      expect(bucket(), 256, reason: '即使画面高度超过 256，拖动时也不重解');

      g.setThumbSize(300);
      await tester.pump();
      expect(box(88).height, closeTo(scaled.height, 0.5));
      await tester.pump(const Duration(milliseconds: 80));
      final mid = box(88);
      expect(mid.center.dy, closeTo(before.center.dy, 0.5));
      expect(mid.height, lessThan(scaled.height));
      expect(bucket(), 256);
      await tester.pumpAndSettle();
      final grown = box(88);
      expect(grown.center.dy, closeTo(before.center.dy, 0.5));
      expect(grown.height, lessThan(mid.height));
      expect(bucket(), 384);
      expect(tester.element(decoded), same(element), reason: '换行后沿用同一张缩略图');
      expect(position.pixels, greaterThan(1450));

      final slider = tester.getRect(find.byType(Slider));
      await tester.tapAt(Offset(slider.left + 27, slider.center.dy));
      await tester.pump();
      expect(g.thumbSize, lessThan(200));
      expect(box(88).height, closeTo(grown.height, 0.5));
      await tester.pump(const Duration(milliseconds: 70));
      final shrinking = box(88).height;
      expect(shrinking, lessThan(grown.height));
      await tester.pumpAndSettle();
      expect(box(88).height, lessThan(shrinking));
      expect(bucket(), 256);

      // 跨过 1.5 倍时提前排满，避免两侧留出大片空白。
      final small = g.thumbSize;
      final smallRect = box(88);
      g.setThumbSize(300, save: false);
      await tester.pump();
      expect(box(88).height, closeTo(smallRect.height, 0.5));
      await tester.pump(const Duration(milliseconds: 70));
      expect(box(88).height, greaterThan(smallRect.height));
      expect(bucket(), 256);
      await tester.pumpAndSettle();
      expect(box(88).height, closeTo(grown.height, 0.5));
      g.setThumbSize(small);
      await tester.pumpAndSettle();

      settings.reducedMotion = true;
      g.setThumbSize(300);
      await tester.pump();
      expect(box(88).height, closeTo(grown.height, 0.5));
      expect(bucket(), 384);
      await tester.pumpAndSettle();
      expect(box(88).height, closeTo(grown.height, 0.5));

      await unmountImageUi(tester);
      g.dispose();
      c.dispose();
    });

    testWidgets('生成页图片工具条：收藏按钮，图库还没打开过也认得', (tester) async {
      tester.view.physicalSize = const Size(1500, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final root = '${temp.path}${_sep}images';
      final file = (await tester.runAsync(() => _naiPng('$root${_sep}a.png')))!;
      final bytes = file.readAsBytesSync();
      final settings = AppSettings(reducedMotion: true);
      final store = MemorySettingsStore();
      final images = ImageStore(Directory(root));
      final c = GenerateController(settings: settings, settingsStore: store, imageStore: images);
      final g = GalleryController(settings: settings, imageStore: images, recycle: _delete);
      c.favorites = g;
      final entry = HistoryEntry(
        params: GenerationParams(),
        seed: 42,
        batchSize: 1,
        bytes: bytes,
        file: file,
      );
      c.history.add(entry);
      c.select(entry);
      await tester.pumpWidget(
        app(
          Scaffold(
            body: ListenableBuilder(
              listenable: c,
              builder: (_, _) => ImageArea(controller: c),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('收藏'));
      await pumpUntilIo(tester, () => find.byTooltip('取消收藏').evaluate().isNotEmpty);
      final copy = File('$root$_sep收藏${_sep}a.png');
      expect(copy.existsSync(), true);
      expect(g.loaded, true);
      expect(find.byTooltip('取消收藏'), findsOneWidget);

      await tester.tap(find.byTooltip('取消收藏'));
      await pumpUntilIo(tester, () => find.byTooltip('收藏').evaluate().isNotEmpty);
      expect(copy.existsSync(), false);
      expect(find.byTooltip('收藏'), findsOneWidget);

      await unmountImageUi(tester);
      g.dispose();
      c.dispose();
    });

    testWidgets('手机宽度：没有导航栏，菜单按钮拉出抽屉切页面；返回键先关面板、再回生成页', (tester) async {
      tester.view.physicalSize = const Size(400, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        app(
          AppShell(
            settings: AppSettings(),
            settingsStore: MemorySettingsStore(),
            imageStore: ImageStore(Directory('${temp.path}${_sep}images')),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(NavRail), findsNothing);
      Finder menu() => find.byTooltip('菜单').hitTestable();
      expect(menu(), findsOneWidget);

      Future<void> drawerTo(String label) async {
        expect(tester.getCenter(menu()).dx, closeTo(28, 1));
        await tester.tap(menu());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(Drawer), findsOneWidget);
        final drawer = find.byType(Drawer);
        expect(tester.getTopLeft(drawer).dx, closeTo(0, 1));
        Finder entry(String text) => find.descendant(of: drawer, matching: find.text(text));
        expect(entry('导演工具'), findsNothing);
        expect(entry('重置输入'), findsNothing);
        expect(tester.getCenter(entry('图库')).dy - tester.getCenter(entry('生成')).dy, closeTo(52, 1));
        expect(
          tester.getCenter(entry('应用设置')).dy - tester.getCenter(entry('图库')).dy,
          closeTo(52, 1),
        );
        await tester.tap(find.descendant(of: find.byType(Drawer), matching: find.text(label)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        if (label == '图库') {
          final g = tester.widget<GalleryPage>(find.byType(GalleryPage)).gallery;
          await pumpUntilIo(tester, () => g.loaded && !g.loading);
        }
        expect(find.byType(Drawer), findsNothing);
      }

      await drawerTo('图库');
      expect(find.byType(GalleryPage).hitTestable(), findsOneWidget);
      expect(menu(), findsOneWidget, reason: '图库顶栏也有菜单按钮');

      // 返回键：从图库回生成页，不退出。
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byType(GalleryPage).hitTestable(), findsNothing);
      expect(find.byKey(const ValueKey('mobile-prompt-bar')).hitTestable(), findsOneWidget);

      // 拉起提示词面板后，返回键先把面板收起来。
      await tester.tap(find.byKey(const ValueKey('mobile-prompt-bar')));
      await tester.pump();
      expect(find.byKey(const ValueKey('mobile-prompt-bar')), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byKey(const ValueKey('mobile-prompt-bar')).hitTestable(), findsOneWidget);

      // 设置：先是分类列表，点进「连接」，返回键回到列表（还在设置页）。
      await drawerTo('应用设置');
      expect(menu(), findsOneWidget, reason: '设置页的分类列表顶栏有菜单按钮');
      expect(find.text('星绘'), findsNothing);
      await tester.tap(find.text('连接'));
      await tester.pump();
      expect(find.text('星绘'), findsOneWidget);
      expect(find.byTooltip('返回'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('星绘'), findsNothing);
      expect(find.text('图片和文件').hitTestable(), findsOneWidget);
      await tester.tap(find.text('连接'));
      await tester.pump();
      expect(find.text('星绘'), findsOneWidget);

      // 窗口变宽：换回导航栏，还停在设置页。
      tester.view.physicalSize = const Size(1400, 900);
      await tester.pump();
      expect(find.byType(NavRail), findsOneWidget);
      expect(find.byTooltip('菜单'), findsNothing);
      expect(find.text('星绘'), findsOneWidget);
      await unmountImageUi(tester);
    });
  });
}

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:esora/features/gallery/justified_layout.dart';
import 'package:esora/features/gallery/thumbnails.dart';
import 'package:flutter_test/flutter_test.dart';

import 'image_ops_test.dart' show solidPng;

void main() {
  group('等高行排法', () {
    double rowWidth(JustifiedRow r, double gap) =>
        r.widths.fold(0.0, (a, b) => a + b) + gap * (r.count - 1);

    test('排满的行正好一行宽，高度接近目标；最后一行不拉伸', () {
      final aspects = [for (var i = 0; i < 20; i++) 832 / 1216];
      final rows = justifyRows(aspects, width: 1000, height: 200, gap: 8);
      expect(rows.map((r) => r.count).fold(0, (a, b) => a + b), 20);
      for (final r in rows.take(rows.length - 1)) {
        expect(rowWidth(r, 8), closeTo(1000, 1e-6));
        expect(r.height, inInclusiveRange(160, 240));
      }
      final last = rows.last;
      expect(last.height, 200);
      expect(rowWidth(last, 8), lessThan(1000));
      // 行接着排，没漏没重。
      for (var i = 1; i < rows.length; i++) {
        expect(rows[i].start, rows[i - 1].end);
      }
    });

    test('横竖混排：同一行一样高，宽度按比例', () {
      final aspects = [1216 / 832, 832 / 1216, 1.0, 1216 / 832, 832 / 1216, 1.0, 1.0];
      final rows = justifyRows(aspects, width: 900, height: 180, gap: 8);
      final first = rows.first;
      for (var i = 0; i < first.count - 1; i++) {
        expect(
          first.widths[i] / first.height,
          closeTo(clampThumbAspect(aspects[first.start + i]), 1e-9),
        );
      }
    });

    test('一张就比一行宽时自己占一行；不知道比例的当方的', () {
      final rows = justifyRows([10, 1, double.nan], width: 400, height: 200, gap: 8);
      // 10:1 按 3:1 排，400 宽放不下 200 高，自己一行、缩矮。
      expect(rows.first.count, 1);
      expect(rows.first.height, closeTo(400 / maxThumbAspect, 1e-9));
      expect(rows.last.widths, [196, 196]);
      expect(justifyRows(const [], width: 400, height: 200, gap: 8), isEmpty);
    });
  });

  group('缩略图', () {
    late Directory temp;

    setUp(() => temp = Directory.systemTemp.createTempSync('esora_thumbs_'));
    tearDown(() => temp.deleteSync(recursive: true));

    Future<String> png(String name, int w, int h) async {
      final f = File('${temp.path}${Platform.pathSeparator}$name');
      await f.writeAsBytes(await solidPng(w, h));
      return f.path;
    }

    Future<ui.Image?> load(ThumbnailCache cache, String path, int bucket) {
      final done = Completer<ui.Image?>();
      cache.load(path, 1, bucket, onReady: done.complete, onError: () => done.complete(null));
      return done.future;
    }

    test('按档的高度解码，不放大；小档能用大档的', () async {
      final cache = ThumbnailCache();
      final tall = await png('tall.png', 300, 600);
      final small = await png('small.png', 40, 50);

      final a = (await load(cache, tall, 256))!;
      expect((a.width, a.height), (128, 256));
      a.dispose();
      final b = (await load(cache, small, 256))!;
      expect((b.width, b.height), (40, 50));
      b.dispose();

      expect(cache.lookup(tall, 1, 384), isNull);
      expect(cache.lookup(tall, 2, 256), isNull, reason: '文件改过就不用旧的');
      final c = (await load(cache, tall, 512))!;
      expect(c.height, 512);
      c.dispose();
      final reuse = cache.lookup(tall, 1, 384)!;
      expect(reuse.height, 512);
      reuse.dispose();
      expect(ThumbnailCache.bucketFor(300), 384);
      expect(ThumbnailCache.bucketFor(5000), ThumbnailCache.buckets.last);
    });

    test('同时只解几张；排队时不要了就不解；读不了报错', () async {
      final cache = ThumbnailCache(parallel: 1);
      final first = await png('1.png', 64, 64);
      final second = await png('2.png', 64, 64);

      final got = <String>[];
      final firstDone = Completer<void>();
      cache.load(
        first,
        1,
        256,
        onReady: (i) {
          got.add('1');
          i.dispose();
          firstDone.complete();
        },
        onError: () {},
      );
      final queued = cache.load(
        second,
        1,
        256,
        onReady: (i) {
          got.add('2');
          i.dispose();
        },
        onError: () {},
      );
      expect(cache.pending, 2);
      queued.cancel();
      expect(cache.pending, 1);
      await firstDone.future;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(got, ['1']);
      expect(cache.pending, 0);
      expect(cache.lookup(second, 1, 256), isNull);

      expect(await load(cache, '${temp.path}${Platform.pathSeparator}missing.png', 256), isNull);
    });

    test('超过内存上限时丢掉最久没用的', () async {
      // 64×64×4 = 16 KB 一张，上限放得下两张。
      final cache = ThumbnailCache(maxBytes: 40 << 10);
      final paths = [for (var i = 0; i < 3; i++) await png('$i.png', 64, 64)];
      for (final p in paths) {
        (await load(cache, p, 256))!.dispose();
      }
      expect(cache.lookup(paths[0], 1, 256), isNull);
      final kept = cache.lookup(paths[2], 1, 256);
      expect(kept, isNotNull);
      kept!.dispose();
    });
  });
}

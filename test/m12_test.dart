import 'dart:io';
import 'dart:typed_data';

import 'package:english_reading_app/cover_cache.dart';
import 'package:flutter_test/flutter_test.dart';

/// M12 封面磁盘缓存测试：键稳定性、命中不走网络、并发去重、
/// 容量淘汰、损坏自愈、失败不落盘。

/// 造一段能过魔数嗅探的假 PNG 字节（8 字节签名 + 填充到 [total]）。
Uint8List fakePng(int total, [int fill = 0x61]) {
  final b = Uint8List(total);
  b.setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  for (var i = 8; i < total; i++) {
    b[i] = fill;
  }
  return b;
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('m12_cover_cache_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  CoverCache makeCache({
    required CoverDownloader downloader,
    int maxBytes = CoverCache.defaultMaxBytes,
  }) {
    return CoverCache(
      directoryProvider: () async => dir,
      downloader: downloader,
      retryDelay: (_) async {},
      maxBytes: maxBytes,
    );
  }

  File cacheFileFor(String url) => File('${dir.path}/${coverCacheKey(url)}');

  group('缓存键（coverCacheKey）', () {
    test('同 URL 永远同键、格式为 16 位十六进制', () {
      const url = 'https://ichef.bbci.co.uk/ace/standard/976/cpsprodpb/x.jpg';
      final k1 = coverCacheKey(url);
      final k2 = coverCacheKey(url);
      expect(k1, k2);
      expect(k1, matches(RegExp(r'^[0-9a-f]{16}$')));
    });

    test('不同 URL 不同键（改一个字符也不同）', () {
      final a = coverCacheKey('https://example.com/a.jpg');
      final b = coverCacheKey('https://example.com/b.jpg');
      final c = coverCacheKey('https://example.com/a.jpg?x=1');
      expect(a, isNot(b));
      expect(a, isNot(c));
      expect(b, isNot(c));
    });
  });

  group('图片嗅探（looksLikeImageBytes）', () {
    test('常见格式头部都认', () {
      expect(looksLikeImageBytes(fakePng(32)), isTrue);
      expect(
          looksLikeImageBytes(
              Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4])),
          isTrue);
      expect(
          looksLikeImageBytes(Uint8List.fromList(
              [0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0, 0])),
          isTrue);
      // WebP: RIFF....WEBP
      expect(
          looksLikeImageBytes(Uint8List.fromList([
            0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, //
            0x57, 0x45, 0x42, 0x50, 0, 0
          ])),
          isTrue);
    });

    test('HTML 错误页、空字节、乱码都不认', () {
      expect(
          looksLikeImageBytes(
              Uint8List.fromList('<html><body>404</body></html>'.codeUnits)),
          isFalse);
      expect(looksLikeImageBytes(Uint8List(0)), isFalse);
      expect(looksLikeImageBytes(Uint8List.fromList([1, 2])), isFalse);
      expect(
          looksLikeImageBytes(Uint8List.fromList('not an image'.codeUnits)),
          isFalse);
    });
  });

  group('取图与落盘', () {
    test('首次下载落盘；同实例再取、换新实例再取都不再走网络', () async {
      var calls = 0;
      final bytes = fakePng(64);
      final cache = makeCache(downloader: (url) async {
        calls++;
        return bytes;
      });
      const url = 'https://example.com/cover1.jpg';

      final got1 = await cache.bytesFor(url);
      expect(got1, bytes);
      expect(calls, 1);
      // 落盘了：文件名 = 缓存键，内容 = 下载字节。
      final f = cacheFileFor(url);
      expect(await f.exists(), isTrue);
      expect(await f.readAsBytes(), bytes);

      // 同实例再取：内存命中。
      final got2 = await cache.bytesFor(url);
      expect(got2, bytes);
      expect(calls, 1);

      // 换新实例（模拟杀 App 重开）：磁盘命中，下载器一次都不许调。
      final cache2 = makeCache(downloader: (url) async {
        calls++;
        throw StateError('不该走网络');
      });
      final got3 = await cache2.bytesFor(url);
      expect(got3, bytes);
      expect(calls, 1);
    });

    test('同一 URL 并发取用只下载一次', () async {
      var calls = 0;
      final bytes = fakePng(48);
      final cache = makeCache(downloader: (url) async {
        calls++;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return bytes;
      });
      const url = 'https://example.com/cover2.jpg';
      final results = await Future.wait([
        cache.bytesFor(url),
        cache.bytesFor(url),
        cache.bytesFor(url),
      ]);
      expect(calls, 1);
      for (final r in results) {
        expect(r, bytes);
      }
    });

    test('下载失败不落盘、不留半截文件；下次取用重新来一轮', () async {
      var calls = 0;
      final cache = makeCache(downloader: (url) async {
        calls++;
        throw const HttpException('网络不通');
      });
      const url = 'https://example.com/cover3.jpg';
      await expectLater(cache.bytesFor(url), throwsA(isA<HttpException>()));
      // 一轮 = 4 次尝试（M8 口径）。
      expect(calls, 4);
      // 目录里不该有成品文件，也不该有残留临时文件。
      final names =
          await dir.list().map((e) => e.uri.pathSegments.last).toList();
      expect(names.where((n) => !n.contains('.tmp')), isEmpty);
      // 失败不缓存：再取又是一整轮。
      await expectLater(cache.bytesFor(url), throwsA(isA<HttpException>()));
      expect(calls, 8);
    });

    test('下载回来的不是图片（HTML 页）按失败处理，不落盘', () async {
      var calls = 0;
      final cache = makeCache(downloader: (url) async {
        calls++;
        return Uint8List.fromList('<html>error</html>'.codeUnits);
      });
      const url = 'https://example.com/cover4.jpg';
      await expectLater(cache.bytesFor(url), throwsA(isA<HttpException>()));
      expect(calls, 4);
      expect(await cacheFileFor(url).exists(), isFalse);
    });
  });

  group('损坏自愈', () {
    test('磁盘文件被写坏 → 自动删除并回源重拉，落盘的是新字节', () async {
      final good = fakePng(56, 0x62);
      var calls = 0;
      final cache = makeCache(downloader: (url) async {
        calls++;
        return good;
      });
      const url = 'https://example.com/cover5.jpg';
      await cache.bytesFor(url);
      expect(calls, 1);

      // 人为写坏缓存文件。
      final f = cacheFileFor(url);
      await f.writeAsString('garbage-not-an-image');

      // 新实例（无内存命中）读盘 → 发现损坏 → 回源。
      final fresh = fakePng(56, 0x63);
      final cache2 = makeCache(downloader: (url) async {
        calls++;
        return fresh;
      });
      final got = await cache2.bytesFor(url);
      expect(got, fresh);
      expect(calls, 2);
      // 坏文件已被新字节替换。
      expect(await f.readAsBytes(), fresh);
    });
  });

  group('容量淘汰', () {
    CoverCacheEntry entry(String key, int size, int t) =>
        CoverCacheEntry(key: key, size: size, lastAccessMillis: t);

    test('纯函数：未超限不淘汰', () {
      expect(
          selectCoverEvictions([entry('a', 100, 1), entry('b', 100, 2)], 300),
          isEmpty);
    });

    test('纯函数：超限按最久未用淘汰到达标', () {
      final evict = selectCoverEvictions(
        [entry('new', 100, 30), entry('old', 100, 10), entry('mid', 100, 20)],
        150,
      );
      expect(evict, ['old', 'mid']);
    });

    test('纯函数：protectedKey 不淘汰（刚落盘的保住）', () {
      final evict = selectCoverEvictions(
        [entry('fresh', 100, 10), entry('older', 100, 20)],
        150,
        protectedKey: 'fresh',
      );
      expect(evict, ['older']);
    });

    test('集成：落盘总量超上限时最久未用的被删，被删的再取要重拉', () async {
      var calls = 0;
      final cache = makeCache(
        downloader: (url) async {
          calls++;
          return fakePng(60);
        },
        maxBytes: 100,
      );
      const urlA = 'https://example.com/a.jpg';
      const urlB = 'https://example.com/b.jpg';
      await cache.bytesFor(urlA);
      expect(calls, 1);
      // 把 A 的文件时间拨老，确保 LRU 顺序确定（不等毫秒级时间差）。
      await cacheFileFor(urlA)
          .setLastModified(DateTime.fromMillisecondsSinceEpoch(1000));
      await cache.bytesFor(urlB);
      expect(calls, 2);
      // 总量 120 > 100：A（最久未用）被淘汰，B（刚落盘）保留。
      expect(await cacheFileFor(urlA).exists(), isFalse);
      expect(await cacheFileFor(urlB).exists(), isTrue);
      // 新实例取 A：磁盘没了 → 重新下载。
      final cache2 = makeCache(
        downloader: (url) async {
          calls++;
          return fakePng(60);
        },
        maxBytes: 100,
      );
      await cache2.bytesFor(urlA);
      expect(calls, 3);
    });
  });
}

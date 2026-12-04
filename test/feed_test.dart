import 'dart:convert';
import 'dart:io';

import 'package:english_reading_app/feed.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _article({
  String id = 'a1',
  double score = 34.5,
  String band = '简单',
  List<String>? paragraphs,
}) =>
    {
      'id': id,
      'title': 'Title $id',
      'source': 'BBC',
      'url': 'https://example.com/$id',
      'band': band,
      'score': score,
      'wordCount': 456,
      'minutes': 4,
      'paragraphs': paragraphs ?? ['First paragraph.', 'Second paragraph.'],
    };

void main() {
  group('难度阈值（校准结论）', () {
    test('简单 <40 / 中等 40–62 / 困难 >62', () {
      expect(bandForScore(0), '简单');
      expect(bandForScore(39.9), '简单');
      expect(bandForScore(40), '中等');
      expect(bandForScore(62), '中等');
      expect(bandForScore(62.1), '困难');
      expect(bandForScore(82.2), '困难');
    });
  });

  group('parseDailyFeed', () {
    test('对象形：带 date 和 articles', () {
      final raw = jsonEncode({
        'date': '2026-12-04',
        'articles': [_article()],
      });
      final feed = parseDailyFeed(raw);
      expect(feed, isNotNull);
      expect(feed!.date, '2026-12-04');
      expect(feed.articles.length, 1);
      expect(feed.articles.first.band, '简单');
    });

    test('裸数组形：与内置 articles.json 同结构', () {
      final feed = parseDailyFeed(jsonEncode([_article()]));
      expect(feed, isNotNull);
      expect(feed!.date, isNull);
      expect(feed.articles.length, 1);
    });

    test('声明的 band 与分数对不上时，以分数复核为准', () {
      final raw = jsonEncode([
        _article(score: 73.8, band: '简单'),
      ]);
      final feed = parseDailyFeed(raw);
      expect(feed!.articles.first.band, '困难');
    });

    test('坏结构一律返回 null', () {
      expect(parseDailyFeed('not json'), isNull);
      expect(parseDailyFeed('{"articles": []}'), isNull);
      expect(parseDailyFeed('[]'), isNull);
      expect(parseDailyFeed('{"date": "2026-12-04"}'), isNull);
    });

    test('正文为空的文章被跳过，其余合格的照收', () {
      final raw = jsonEncode([
        _article(id: 'bad', paragraphs: []),
        _article(id: 'good'),
      ]);
      final feed = parseDailyFeed(raw);
      expect(feed!.articles.length, 1);
      expect(feed.articles.first.id, 'good');
    });

    test('缺 wordCount/minutes 时按正文推算，不因此丢弃', () {
      final j = _article()
        ..remove('wordCount')
        ..remove('minutes');
      final feed = parseDailyFeed(jsonEncode([j]));
      expect(feed, isNotNull);
      expect(feed!.articles.first.wordCount, greaterThan(0));
      expect(feed.articles.first.minutes, greaterThan(0));
    });
  });

  group('补拉判断', () {
    test('上次拉取日期不是今天就要拉', () {
      expect(feedNeedsFetch(lastFetchedDate: '2026-12-03', today: '2026-12-04'),
          isTrue);
      expect(feedNeedsFetch(lastFetchedDate: '', today: '2026-12-04'), isTrue);
      expect(feedNeedsFetch(lastFetchedDate: '2026-12-04', today: '2026-12-04'),
          isFalse);
    });

    test('日期格式 yyyy-MM-dd', () {
      expect(feedTodayString(DateTime(2026, 1, 5)), '2026-01-05');
      expect(feedTodayString(DateTime(2026, 12, 31)), '2026-12-31');
    });
  });

  group('FeedFetcher（注入假 GET，不碰真实网络）', () {
    test('返回原文', () async {
      final fetcher = FeedFetcher(getOverride: (url) async {
        expect(url.host, 'example.com');
        return '{"articles": []}';
      });
      expect(await fetcher.fetch(Uri.parse('https://example.com/d.json')),
          '{"articles": []}');
    });
  });

  group('FeedFileCache（临时目录）', () {
    test('写完能原样读回；不存在时返回 null', () async {
      final dir = await Directory.systemTemp.createTemp('feed_cache_test');
      try {
        final cache = FeedFileCache(File('${dir.path}/daily.json'));
        expect(await cache.read(), isNull);
        await cache.write('{"date":"2026-12-04","articles":[]}');
        expect(await cache.read(), '{"date":"2026-12-04","articles":[]}');
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });
}

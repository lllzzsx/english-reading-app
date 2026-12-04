import 'package:english_reading_app/feed.dart';
import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/store.dart';
import 'package:flutter_test/flutter_test.dart';

/// M3c 文章库：封面字段解析 / 封面 HTML 提取 / 判重累积 / 日期分组 /
/// 老格式兼容。全部纯函数，不碰网络、不碰真实文件。

Map<String, dynamic> artJson({
  String id = 'a1',
  String url = 'https://example.com/a1',
  Object? cover = 'https://cdn.example.com/cover.jpg',
  Object? date = '2026-12-04',
  double score = 30,
  bool omitCover = false,
  bool omitDate = false,
}) {
  return {
    'id': id,
    'title': 'Title $id',
    'source': 'Psyche',
    'url': url,
    if (!omitCover) 'cover': cover,
    if (!omitDate) 'date': date,
    'band': '简单',
    'score': score,
    'wordCount': 500,
    'minutes': 5,
    'paragraphs': ['First paragraph text.', 'Second paragraph text.'],
  };
}

Article mk({
  String id = 'a1',
  String url = 'https://example.com/a1',
  String cover = '',
  String date = '',
  String title = 'T',
}) =>
    Article(
      id: id,
      title: title,
      source: 'Psyche',
      url: url,
      cover: cover,
      date: date,
      band: '简单',
      score: 30,
      wordCount: 500,
      minutes: 5,
      paragraphs: const ['p1', 'p2'],
    );

void main() {
  group('封面字段解析（parseDailyFeed）', () {
    test('有合法 cover：原样收下', () {
      final feed = parseDailyFeed(
          '{"date":"2026-12-04","articles":[${_jsonOf(artJson())}]}');
      expect(feed, isNotNull);
      expect(feed!.articles.single.cover, 'https://cdn.example.com/cover.jpg');
    });

    test('无 cover 字段（老格式）：解析成功，cover 为空', () {
      final feed = parseDailyFeed(
          '{"articles":[${_jsonOf(artJson(omitCover: true, omitDate: true))}]}');
      expect(feed, isNotNull);
      expect(feed!.articles.single.cover, '');
      expect(feed.articles.single.date, '');
    });

    test('坏 cover（ftp / 相对路径 / 乱写）：归空，文章照收', () {
      for (final bad in ['ftp://x/y.jpg', '/img/cover.jpg', 'notaurl', '']) {
        final feed =
            parseDailyFeed('{"articles":[${_jsonOf(artJson(cover: bad))}]}');
        expect(feed, isNotNull, reason: 'cover=$bad 时文章应照收');
        expect(feed!.articles.single.cover, '', reason: 'cover=$bad 应归空');
      }
    });

    test('文章没写 date：用整份数据的 date 填充', () {
      final feed = parseDailyFeed(
          '{"date":"2026-12-03","articles":[${_jsonOf(artJson(omitDate: true))}]}');
      expect(feed!.articles.single.date, '2026-12-03');
    });
  });

  group('extractCoverFromHtml（懒补拉提取）', () {
    const page = 'https://example.com/news/story-1';
    test('og:image 标准写法', () {
      const html =
          '<html><head><meta property="og:image" content="https://cdn.example.com/a.jpg"></head></html>';
      expect(extractCoverFromHtml(html, page), 'https://cdn.example.com/a.jpg');
    });
    test('属性顺序反着写也能提', () {
      const html =
          '<meta content="https://cdn.example.com/b.jpg" property="og:image">';
      expect(extractCoverFromHtml(html, page), 'https://cdn.example.com/b.jpg');
    });
    test('没有 og 时退 twitter:image', () {
      const html =
          '<meta name="twitter:image" content="https://cdn.example.com/c.jpg">';
      expect(extractCoverFromHtml(html, page), 'https://cdn.example.com/c.jpg');
    });
    test('相对地址按页面 URL 补全', () {
      const html = '<meta property="og:image" content="/img/d.jpg">';
      expect(extractCoverFromHtml(html, page), 'https://example.com/img/d.jpg');
    });
    test('啥都没有返回空', () {
      expect(extractCoverFromHtml('<html><head></head></html>', page), '');
    });
  });

  group('mergeArticlesIntoLibrary（判重累积）', () {
    test('同链接不同 id：只收一次', () {
      final merged = mergeArticlesIntoLibrary(
        [mk(id: 'old-id', url: 'https://example.com/x', date: '2026-12-01')],
        [mk(id: 'new-id', url: 'https://example.com/x', date: '2026-12-04')],
      );
      expect(merged.length, 1);
      expect(merged.single.id, 'old-id');
    });

    test('没链接时按 id 判重', () {
      final merged = mergeArticlesIntoLibrary(
        [mk(id: 'same', url: '')],
        [mk(id: 'same', url: ''), mk(id: 'other', url: '')],
      );
      expect(merged.length, 2);
    });

    test('追加不替换：新旧都在，新日期排前面', () {
      final merged = mergeArticlesIntoLibrary(
        [mk(id: 'd1', url: 'https://e.com/1', date: '2026-12-01')],
        [mk(id: 'd4', url: 'https://e.com/4', date: '2026-12-04')],
      );
      expect(merged.map((a) => a.id).toList(), ['d4', 'd1']);
    });

    test('同篇再来时补上缺失的封面和日期', () {
      final merged = mergeArticlesIntoLibrary(
        [mk(id: 'x', url: 'https://e.com/x')],
        [
          mk(
              id: 'x2',
              url: 'https://e.com/x',
              cover: 'https://cdn.e.com/x.jpg',
              date: '2026-12-04')
        ],
      );
      expect(merged.single.cover, 'https://cdn.e.com/x.jpg');
      expect(merged.single.date, '2026-12-04');
    });

    test('无日期的垫底', () {
      final merged = mergeArticlesIntoLibrary(
        [mk(id: 'nodate', url: 'https://e.com/n')],
        [mk(id: 'dated', url: 'https://e.com/d', date: '2026-12-02')],
      );
      expect(merged.map((a) => a.id).toList(), ['dated', 'nodate']);
    });
  });

  group('groupArticlesByDate', () {
    test('按日期倒序分组，组内保持原序，无日期垫底', () {
      final groups = groupArticlesByDate([
        mk(id: 'a', date: '2026-12-04'),
        mk(id: 'b', date: '2026-12-01'),
        mk(id: 'c', date: '2026-12-04'),
        mk(id: 'd', date: ''),
      ]);
      expect(
          groups.map((g) => g.key).toList(), ['2026-12-04', '2026-12-01', '']);
      expect(groups.first.value.map((a) => a.id).toList(), ['a', 'c']);
    });
  });

  group('文章库存盘编解码（store）', () {
    test('全字段往返（含 cover/date）', () {
      final arts = [
        mk(
            id: 'x',
            url: 'https://e.com/x',
            cover: 'https://cdn.e.com/x.jpg',
            date: '2026-12-04'),
        mk(id: 'y', url: 'https://e.com/y', date: '2026-12-01'),
      ];
      final back = decodeLibrary(encodeLibrary(arts));
      expect(back.length, 2);
      expect(back.first.cover, 'https://cdn.e.com/x.jpg');
      expect(back.first.date, '2026-12-04');
      expect(back.last.cover, '');
    });

    test('老格式（无 cover/date）兼容读取', () {
      const old =
          '[{"id":"old1","title":"Old","source":"BBC","url":"https://e.com/o",'
          '"band":"中等","score":50,"wordCount":480,"minutes":4,'
          '"paragraphs":["p1","p2"]}]';
      final back = decodeLibrary(old);
      expect(back.single.id, 'old1');
      expect(back.single.cover, '');
      expect(back.single.date, '');
    });

    test('坏 JSON 返回空列表不抛', () {
      expect(decodeLibrary('{oops'), isEmpty);
      expect(decodeLibrary('{"not":"a list"}'), isEmpty);
    });
  });
}

String _jsonOf(Map<String, dynamic> m) {
  // 极简 JSON 编码：测试数据都是受控字符串，够用且不引依赖。
  String enc(Object? v) {
    if (v is String) return '"${v.replaceAll('"', '\\"')}"';
    if (v is num) return '$v';
    if (v is List) return '[${v.map(enc).join(',')}]';
    if (v is Map<String, dynamic>) {
      return '{${v.entries.map((e) => '"${e.key}":${enc(e.value)}').join(',')}}';
    }
    return 'null';
  }

  return enc(m);
}

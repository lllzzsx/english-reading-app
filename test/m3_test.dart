import 'package:english_reading_app/store.dart';
import 'package:english_reading_app/translation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('单词收藏编解码', () {
    test('带出处的一条记录能原样回来', () {
      final favs = [
        const WordFav(
          lemma: 'study',
          articleId: 'a1',
          articleTitle: 'Test Title',
          para: 3,
          date: '2026-12-04',
        ),
        const WordFav(lemma: 'go', date: '2026-12-04'),
      ];
      final back = decodeWordFavs(encodeWordFavs(favs));
      expect(back.length, 2);
      expect(back.first.lemma, 'study');
      expect(back.first.articleTitle, 'Test Title');
      expect(back.first.para, 3);
      expect(back.last.articleId, isNull);
    });

    test('坏掉的 JSON 不炸，返回空列表', () {
      expect(decodeWordFavs('not json'), isEmpty);
      expect(decodeWordFavs(''), isEmpty);
    });

    test('词条全字段快照能原样回来', () {
      final favs = [
        const WordFav(
          lemma: 'study',
          phonetic: 'ˈstʌdi',
          pos: ['n.', 'vt.'],
          gloss: 'n. 学习；研究',
          countability: null,
          forms: {'s': 'studies', 'p': 'studied'},
          derivatives: ['studious'],
          articleId: 'a1',
          articleTitle: 'Test Title',
          para: 2,
          date: '2026-12-04',
        ),
      ];
      final back = decodeWordFavs(encodeWordFavs(favs));
      expect(back.length, 1);
      final f = back.first;
      expect(f.phonetic, 'ˈstʌdi');
      expect(f.pos, ['n.', 'vt.']);
      expect(f.gloss, 'n. 学习；研究');
      expect(f.countability, isNull);
      expect(f.forms['p'], 'studied');
      expect(f.derivatives, ['studious']);
    });

    test('旧格式记录（无快照字段）能读出，快照字段为空', () {
      final back = decodeWordFavs(
          '[{"lemma":"go","articleId":"a9","para":0,"date":"2026-12-01"}]');
      expect(back.length, 1);
      expect(back.first.lemma, 'go');
      expect(back.first.phonetic, isNull);
      expect(back.first.pos, isEmpty);
      expect(back.first.forms, isEmpty);
    });
  });

  group('译文缓存', () {
    test('键是文章 id + 段落号', () {
      expect(translationKey('a1', 3), 'a1#3');
      expect(translationKey('a1', 3) == translationKey('a1', 4), isFalse);
    });

    test('超 200 条只留最新的 200 条', () {
      final cache = <String, Map<String, dynamic>>{};
      for (var i = 0; i < 250; i++) {
        cache['a#$i'] = {'text': 't$i', 'ts': i};
      }
      final pruned = pruneTranslationCache(cache);
      expect(pruned.length, 200);
      expect(pruned.containsKey('a#0'), isFalse);
      expect(pruned.containsKey('a#249'), isTrue);
    });
  });

  group('DeepSeek 响应解析', () {
    test('正常响应取出译文并去空白', () {
      const json = {
        'choices': [
          {
            'message': {'content': '  这是译文。  '},
          },
        ],
      };
      expect(parseDeepSeekResponse(json), '这是译文。');
    });

    test('带 error 的响应抛中文说明', () {
      const json = {
        'error': {'message': 'Incorrect API key provided.'},
      };
      expect(
        () => parseDeepSeekResponse(json),
        throwsA(isA<TranslationError>().having(
          (e) => e.message,
          'message',
          contains('Incorrect API key'),
        )),
      );
    });

    test('空 choices 抛错，不返回空串', () {
      expect(() => parseDeepSeekResponse({'choices': []}),
          throwsA(isA<TranslationError>()));
    });
  });

  group('DeepSeek 翻译调用', () {
    test('请求体里带 deepseek-chat，返回译文', () async {
      String? capturedBody;
      final client = DeepSeekClient(
        postOverride: (url, headers, body) async {
          capturedBody = body;
          expect(url.host, 'api.deepseek.com');
          expect(headers['Authorization'], startsWith('Bearer '));
          return {
            'choices': [
              {
                'message': {'content': '测试译文'},
              },
            ],
          };
        },
      );
      final out = await client.translate('sk-test', 'Hello world.');
      expect(out, '测试译文');
      expect(capturedBody, contains('deepseek-chat'));
      expect(capturedBody, contains('Hello world.'));
    });
  });
}

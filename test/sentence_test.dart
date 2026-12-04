import 'dart:convert';

import 'package:english_reading_app/export.dart';
import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/sentence.dart';
import 'package:english_reading_app/store.dart';
import 'package:english_reading_app/translation.dart';
import 'package:flutter_test/flutter_test.dart';

Article _article(String id, String title, String source) => Article(
      id: id,
      title: title,
      source: source,
      url: 'https://example.com/$id',
      band: '中等',
      score: 50,
      wordCount: 500,
      minutes: 4,
      paragraphs: const ['Body text here.'],
    );

void main() {
  group('选句范围与原文截取', () {
    const para =
        'The rapid growth of cities has changed how people live and work.';

    test('tokenize 与阅读页口径一致：单词与标点分开', () {
      final tokens = tokenizeParagraph(para);
      expect(tokens.first, 'The');
      expect(tokens.last, '.');
      expect(wordOrdinalsOf(tokens).where((o) => o >= 0).length, 12);
    });

    test('extractSentenceText：整段范围截出完整句（不带首尾空白）', () {
      expect(extractSentenceText(para, const WordRange(0, 11)), para);
    });

    test('extractSentenceText：子范围只截词与中间标点', () {
// 词序号：The0 rapid1 growth2 of3 cities4 has5 changed6 how7 people8 live9 and10 work11
      expect(
          extractSentenceText(para, const WordRange(2, 4)), 'growth of cities');
      expect(
          extractSentenceText(para, const WordRange(7, 9)), 'how people live');
    });

    test('extractSentenceText：越界范围夹紧，不炸；句末标点带上', () {
      expect(extractSentenceText(para, const WordRange(10, 99)), 'and work.');
      expect(extractSentenceText('', const WordRange(0, 3)), '');
      expect(extractSentenceText('...', const WordRange(0, 0)), '');
    });

    test('WordRange.fromAnchor：反向拖动自动排正', () {
      expect(WordRange.fromAnchor(5, 2), const WordRange(2, 5));
      expect(WordRange.fromAnchor(2, 5), const WordRange(2, 5));
      expect(const WordRange(2, 5).contains(3), isTrue);
      expect(const WordRange(2, 5).contains(6), isFalse);
    });

    test('wordOrdinalAtCharOffset：落在词上取该词，落在空隙取最近词', () {
      final tokens = tokenizeParagraph('Hello brave world');
// 'Hello' 占 0..5，空格 5..6，'brave' 6..11，空格 11..12，'world' 12..17
      expect(wordOrdinalAtCharOffset(tokens, 0), 0);
      expect(wordOrdinalAtCharOffset(tokens, 7), 1);
      expect(wordOrdinalAtCharOffset(tokens, 16), 2);
      expect(wordOrdinalAtCharOffset(tokens, 999), 2); // 越界夹到最后一个词
    });
  });

  group('句子收藏编解码', () {
    test('全字段往返', () {
      final favs = [
        const SentenceFav(
          text: 'Some sentence here.',
          articleId: 'a1',
          articleTitle: 'Title One',
          para: 2,
          startWord: 3,
          endWord: 9,
          date: '2026-12-04',
        ),
      ];
      final back = decodeSentenceFavs(encodeSentenceFavs(favs));
      expect(back.length, 1);
      expect(back.first.text, 'Some sentence here.');
      expect(back.first.articleId, 'a1');
      expect(back.first.para, 2);
      expect(back.first.startWord, 3);
      expect(back.first.endWord, 9);
      expect(back.first.date, '2026-12-04');
    });

    test('坏 JSON 返回空、坏条目跳过、空文本条目不要', () {
      expect(decodeSentenceFavs('not json'), isEmpty);
      expect(decodeSentenceFavs('{"a":1}'), isEmpty);
      final mixed = jsonEncode([
        {'text': '', 'articleId': 'x'},
        {
          'text': 'Good one.',
          'articleId': 'a',
          'articleTitle': 'T',
          'para': 0,
          'startWord': 0,
          'endWord': 1,
          'date': '2026-12-04',
        },
      ]);
      final back = decodeSentenceFavs(mixed);
      expect(back.length, 1);
      expect(back.first.text, 'Good one.');
    });

    test('sameSpot：同位置算同一条，不同范围不算', () {
      const a = SentenceFav(
          text: 'x',
          articleId: 'a1',
          articleTitle: 'T',
          para: 1,
          startWord: 0,
          endWord: 2,
          date: '2026-12-04');
      const b = SentenceFav(
          text: 'x',
          articleId: 'a1',
          articleTitle: 'T',
          para: 1,
          startWord: 0,
          endWord: 2,
          date: '2026-12-05');
      const c = SentenceFav(
          text: 'x',
          articleId: 'a1',
          articleTitle: 'T',
          para: 1,
          startWord: 0,
          endWord: 3,
          date: '2026-12-04');
      expect(a.sameSpot(b), isTrue); // 日期不同也算同位置
      expect(a.sameSpot(c), isFalse);
    });
  });

  group('句子分析：缓存键与拆块', () {
    test('缓存键：同句同键、异句异键、跨调用稳定', () {
      const s = 'What matters is how we respond.';
      expect(sentenceAnalysisKey(s), sentenceAnalysisKey(s));
      expect(sentenceAnalysisKey(s),
          isNot(sentenceAnalysisKey('What matters is how we react.')));
      expect(sentenceAnalysisKey(s).startsWith('sa_'), isTrue);
    });

    test('parseSentenceAnalysis：五块齐全各归各位', () {
      const lb = '\u3010';
      const rb = '\u3011';
      const raw = '$lb中文翻译$rb\n重要的是我们的回应方式。\n'
          '$lb句子主干$rb\nWhat matters is how we respond.\n'
          '$lb从句与修饰成分$rb\nWhat matters 是主语从句；how we respond 是表语从句。\n'
          '$lb重点词汇$rb\nrespond：回应（文中义）。\n'
          '$lb语法点$rb\n主语从句 + 表语从句的复合结构。';
      final a = parseSentenceAnalysis(raw, engineId: 'deepseek');
      expect(a.hasSections, isTrue);
      expect(a.translation, '重要的是我们的回应方式。');
      expect(a.trunk, contains('What matters'));
      expect(a.clauses, contains('主语从句'));
      expect(a.vocab, contains('respond'));
      expect(a.grammar, contains('表语从句'));
      expect(a.engineId, 'deepseek');
    });

    test('parseSentenceAnalysis：缺一块不炸，其余照收', () {
      const raw = '\u3010中文翻译\u3011\n译文。\n\u3010语法点\u3011\n虚拟语气。';
      final a = parseSentenceAnalysis(raw);
      expect(a.hasSections, isTrue);
      expect(a.translation, '译文。');
      expect(a.grammar, '虚拟语气。');
      expect(a.trunk, '');
    });

    test('parseSentenceAnalysis：没按格式返回 → hasSections=false，原文保留', () {
      const raw = '这是一个没有小标题的自由发挥分析。';
      final a = parseSentenceAnalysis(raw);
      expect(a.hasSections, isFalse);
      expect(a.raw, raw);
    });
  });

  group('句子分析：双引擎服务（假客户端）', () {
    Map<String, dynamic> ok(String text) => {
          'choices': [
            {
              'message': {'content': text},
            },
          ],
        };

    test('请求带分析提示词和原句，主引擎成功不调备用', () async {
      String? capturedBody;
      var zhipuCalls = 0;
      final service = TranslationService(
        deepseek: DeepSeekClient(postOverride: (url, headers, body) async {
          capturedBody = body;
          return ok('\n译文');
        }),
        zhipu: ZhipuClient(postOverride: (url, headers, body) async {
          zhipuCalls++;
          return ok('不该出现');
        }),
      );
      final outcome = await service.analyzeSentence(
        sentence: 'A hard sentence.',
        primary: TranslationEngine.deepseek,
        deepseekKey: 'sk-x',
        zhipuKey: 'zp-x',
      );
      expect(outcome.engine, TranslationEngine.deepseek);
      expect(zhipuCalls, 0);
      final decoded = jsonDecode(capturedBody!) as Map<String, dynamic>;
      final messages = decoded['messages'] as List;
      expect((messages.first as Map)['content'], contains('句子主干'));
      expect((messages.first as Map)['content'], sentenceAnalysisSystemPrompt);
      expect((messages.last as Map)['content'], 'A hard sentence.');
      expect(decoded['max_tokens'], 2000);
    });

    test('主引擎失败 → 切备用，标注备用引擎', () async {
      final service = TranslationService(
        deepseek: DeepSeekClient(
            postOverride: (url, headers, body) async => {
                  'error': {'message': 'down'},
                }),
        zhipu:
            ZhipuClient(postOverride: (url, headers, body) async => ok('智谱分析')),
      );
      final outcome = await service.analyzeSentence(
        sentence: 'Another sentence.',
        primary: TranslationEngine.deepseek,
        deepseekKey: 'sk-x',
        zhipuKey: 'zp-x',
      );
      expect(outcome.text, '智谱分析');
      expect(outcome.engine, TranslationEngine.zhipu);
    });

    test('两个 Key 都没填 → 不发请求，提示填 Key', () async {
      var calls = 0;
      final service = TranslationService(
        deepseek: DeepSeekClient(postOverride: (url, headers, body) async {
          calls++;
          return ok('x');
        }),
        zhipu: ZhipuClient(postOverride: (url, headers, body) async {
          calls++;
          return ok('x');
        }),
      );
      expect(
        () => service.analyzeSentence(
          sentence: 'S.',
          primary: TranslationEngine.deepseek,
          deepseekKey: '',
          zhipuKey: '',
        ),
        throwsA(isA<TranslationError>()
            .having((e) => e.message, 'message', contains('API Key'))),
      );
      expect(calls, 0);
    });
  });

  group('文章库搜索', () {
    final arts = [
      _article('1', 'The Future of Cities', 'The Guardian'),
      _article('2', 'Ocean Life', 'BBC'),
      _article('3', 'City Gardens', 'Aeon'),
    ];

    test('按标题匹配（不区分大小写，子串口径）', () {
// 'city' 命中 'City Gardens'；'Cities' 是 citi- 开头，不算命中。
      final r = filterArticlesByQuery(arts, 'city');
      expect(r.map((a) => a.id).toList(), ['3']);
      expect(filterArticlesByQuery(arts, 'CITY').length, 1);
      expect(filterArticlesByQuery(arts, 'cities').single.id, '1');
    });

    test('按来源匹配', () {
      final r = filterArticlesByQuery(arts, 'guardian');
      expect(r.length, 1);
      expect(r.first.id, '1');
    });

    test('空查询返回全部、原顺序', () {
      expect(filterArticlesByQuery(arts, ' ').length, 3);
      expect(filterArticlesByQuery(arts, '').map((a) => a.id).toList(),
          ['1', '2', '3']);
    });

    test('没匹配返回空列表', () {
      expect(filterArticlesByQuery(arts, 'zzzz'), isEmpty);
    });
  });

  group('导出 Markdown', () {
    test('三区齐全：标题/原文/出处/日期都在', () {
      final md = buildFavoritesMarkdown(
        favArticles: [_article('1', 'The Future of Cities', 'The Guardian')],
        favWords: const [
          WordFav(
            lemma: 'rapid',
            phonetic: 'ˈræpɪd',
            pos: ['adj'],
            gloss: 'adj. 迅速的',
            articleId: '1',
            articleTitle: 'The Future of Cities',
            para: 0,
            date: '2026-12-03',
          ),
        ],
        favSentences: const [
          SentenceFav(
            text: 'Cities are changing fast.',
            articleId: '1',
            articleTitle: 'The Future of Cities',
            para: 1,
            startWord: 0,
            endWord: 4,
            date: '2026-12-04',
          ),
        ],
        exportedDate: '2026-12-04',
      );
      expect(md, contains('# 考研阅读 · 收藏导出'));
      expect(md, contains('## 文章收藏（1 篇）'));
      expect(md, contains('The Future of Cities'));
      expect(md, contains('## 单词收藏（1 个）'));
      expect(md, contains('rapid'));
      expect(md, contains('/ˈræpɪd/'));
      expect(md, contains('## 句子收藏（1 句）'));
      expect(md, contains('> Cities are changing fast.'));
      expect(md, contains('第 2 段'));
      expect(md, contains('2026-12-04'));
    });

    test('全空也是一份结构完整的文档', () {
      final md = buildFavoritesMarkdown(
        favArticles: const [],
        favWords: const [],
        favSentences: const [],
        exportedDate: '2026-12-04',
      );
      expect(md, contains('## 文章收藏（0 篇）'));
      expect(md, contains('## 单词收藏（0 个）'));
      expect(md, contains('## 句子收藏（0 句）'));
      expect(md, contains('（无）'));
    });
  });
}

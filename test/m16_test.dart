import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:english_reading_app/feed.dart';
import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/phrases.dart';
import 'package:english_reading_app/services.dart';
import 'package:english_reading_app/store.dart';
import 'package:english_reading_app/word_meaning_ai.dart';

// 标题括号用转义拼，避免字面字符在写入时被吞（M15 的教训）。
const _lb = '\u3010';
const _rb = '\u3011';
String _h(String name) => '$_lb$name$_rb';

void main() {
  group('M16 AI 补全：成分作用段', () {
    test('四段齐全时解析出 role，sections 顺序正确', () {
      final raw = [
        _h('音标词性'),
        '/kəˈmɪt/ v.',
        _h('基本义'),
        '致力于；承诺',
        _h('语境义'),
        '在这句里指全身心投入备考。',
        _h('成分作用'),
        '作谓语，是句子的核心动作，说明主语的状态。',
      ].join('\n');
      final m = parseAiWordMeaning(raw);
      expect(m.hasSections, isTrue);
      expect(m.role, '作谓语，是句子的核心动作，说明主语的状态。');
      final titles = m.sections.map((s) => s.$1).toList();
      expect(titles, ['音标词性', '基本义', '在本句中', '成分作用']);
    });

    test('成分作用为「无句子语境」时不展示', () {
      final raw = [
        _h('基本义'),
        '承诺',
        _h('语境义'),
        '无句子语境',
        _h('成分作用'),
        '无句子语境',
      ].join('\n');
      final m = parseAiWordMeaning(raw);
      expect(m.role, '无句子语境');
      expect(m.sections.map((s) => s.$1).toList(), ['基本义']);
    });

    test('M15 三段旧格式照样解析，role 为空', () {
      final raw = [
        _h('音标词性'),
        'n.',
        _h('基本义'),
        '基础',
        _h('语境义'),
        '指根基。',
      ].join('\n');
      final m = parseAiWordMeaning(raw);
      expect(m.hasSections, isTrue);
      expect(m.role, '');
      expect(m.basic, '基础');
    });
  });

  group('M16 短语索引与段落备忘', () {
    final table = parsePhrasesJson({
      'phrases': {
        'take into account': '考虑到',
        'take up': '开始从事',
        'winnipeg-based': '位于温尼伯的',
      }
    });

    test('预建索引与现建索引结果一致', () {
      final lemmas = ['we', 'take', 'into', 'account', 'the', 'cost'];
      final a = matchPhraseSpans(lemmas, table);
      final b = matchPhraseSpansWithIndex(lemmas, buildPhraseIndex(table));
      expect(b.length, a.length);
      expect(b.single.start, 1);
      expect(b.single.end, 3);
      expect(b.single.entry.phrase, 'take into account');
    });

    test('连字符短语不入序列索引', () {
      final index = buildPhraseIndex(table);
      expect(index.byFirst.containsKey('winnipeg-based'), isFalse);
      expect(index.byFirst.containsKey('winnipeg'), isFalse);
    });

    test('DictionaryService.phraseSpansFor 同段第二次返回同一对象（备忘生效）', () {
      final data = DataService();
      data.phrases = table;
      final svc = DictionaryService(data);
      const text = 'We take into account the cost.';
      final first = svc.phraseSpansFor(text);
      final second = svc.phraseSpansFor(text);
      expect(first.length, 1);
      expect(identical(first, second), isTrue);
    });
  });

  group('M16 archiveUrlFor', () {
    test('同目录替换文件名', () {
      expect(
        archiveUrlFor(
            'https://raw.githubusercontent.com/lllzzsx/english-reading-app/daily-data/daily.json'),
        'https://raw.githubusercontent.com/lllzzsx/english-reading-app/daily-data/archive.json',
      );
    });
    test('不以 /daily.json 结尾时返回 null', () {
      expect(archiveUrlFor('https://example.com/feed.json'), isNull);
      expect(archiveUrlFor(''), isNull);
    });
  });

  group('M16 状态文件原子写 + 备份', () {
    test('并发保存后主文件是完整 JSON，且生成 .bak', () async {
      final dir = await Directory.systemTemp.createTemp('m16_store');
      try {
        final file = File('${dir.path}/reading_app_state.json');
        final store = AppStore.forTest(file);
        const article = Article(
          id: 'a1',
          title: 'T',
          source: 'S',
          url: 'https://example.com/a1',
          date: '2026-12-05',
          band: '中等',
          score: 50,
          wordCount: 460,
          minutes: 4,
          paragraphs: ['Hello world.'],
        );
        // 三个保存并发触发（旧实现下并发直写同一文件会互相截断）。
        await Future.wait([
          store.saveLibrary([article]),
          store.saveArticleFavs(['a1']),
          store.saveFeedFetchedDate('2026-12-06'),
        ]);
        final raw = await file.readAsString();
        final doc = jsonDecode(raw) as Map<String, dynamic>;
        expect(doc['feed_fetched_date'], '2026-12-06');
        final lib = decodeLibrary(jsonEncode(doc['library']));
        expect(lib.single.id, 'a1');
        final bak = File('${file.path}.bak');
        expect(await bak.exists(), isTrue);
        final bakDoc =
            jsonDecode(await bak.readAsString()) as Map<String, dynamic>;
        expect(bakDoc, isNotEmpty);
        // 再存一次：主文件仍完整，且 loadLibrary 读得回。
        await store.saveArchiveFetchedDate('2026-12-06');
        final doc2 =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        expect(doc2['archive_fetched_date'], '2026-12-06');
        final store2 = AppStore.forTest(file, doc2);
        expect(store2.loadLibrary().single.date, '2026-12-05');
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });
}

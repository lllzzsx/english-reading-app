import 'package:english_reading_app/ai_search.dart';
import 'package:english_reading_app/dict_search.dart';
import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/phrases.dart';
import 'package:flutter_test/flutter_test.dart';

/// M23 搜索优化：中文反查按义项打分、英文词形命中与短语搜索、
/// AI 找词返回解析。
DictEntry _e(
  String word,
  String translation, {
  Map<String, String> forms = const {},
  String tier = 'ky',
}) =>
    DictEntry(
      word: word,
      phonetic: '',
      pos: const [],
      translation: translation,
      forms: forms,
      derivatives: const [],
      tier: tier,
    );

void main() {
  group('glossSenses', () {
    test('去词性、按标点拆义项', () {
      expect(
        glossSenses('n. 苹果；水果\nvt. 放弃，抛弃；遗弃'),
        ['苹果', '水果', '放弃', '抛弃', '遗弃'],
      );
    });

    test('空译文给空表', () {
      expect(glossSenses(''), isEmpty);
    });
  });

  group('中文反查（义项打分）', () {
    final entries = [
      _e('desert', 'n. 沙漠\nvt. 抛弃；放弃'),
      _e('abandon', 'vt. 放弃；抛弃'),
      _e('relinquish', 'vt. 放弃（权利）；让出'),
      _e('apple', 'n. 苹果；水果'),
    ];

    test('义项全等且主义项的排最前', () {
      final r = searchDict(entries, '放弃');
      expect(r.map((e) => e.word).toList(),
          ['abandon', 'desert', 'relinquish']);
    });

    test('查询带尾巴（放弃了）仍能贴合义项', () {
      final r = searchDict(entries, '放弃了');
      expect(r.first.word, 'abandon');
    });

    test('无关查询无结果', () {
      expect(searchDict(entries, '宇宙飞船'), isEmpty);
    });
  });

  group('英文词形命中', () {
    final entries = [
      _e('abandon', 'vt. 放弃', forms: {'d': 'abandoned', 'i': 'abandoning'}),
      _e('band', 'n. 带子；乐队'),
      _e('abandonment', 'n. 放弃'),
    ];

    test('输过去式直达原形', () {
      final r = searchDict(entries, 'abandoned');
      expect(r.first.word, 'abandon');
    });

    test('输现在分词直达原形', () {
      final r = searchDict(entries, 'abandoning');
      expect(r.first.word, 'abandon');
    });
  });

  group('searchPhrases', () {
    final table = parsePhrasesJson({
      'phrases': {
        'take into account': '考虑到',
        'take off': '脱下；起飞',
        'account for': '解释；说明',
      }
    });

    test('多词查询：前缀短语优先', () {
      final r = searchPhrases(table, 'take into');
      expect(r.first.phrase, 'take into account');
    });

    test('单词查询：以该词开头的短语优先、同头短的在前', () {
      final r = searchPhrases(table, 'take');
      expect(r.map((e) => e.phrase).toList(),
          ['take off', 'take into account']);
    });

    test('单词查询：非首词命中排在首词命中之后', () {
      final r = searchPhrases(table, 'account');
      expect(r.map((e) => e.phrase).toList(),
          ['account for', 'take into account']);
    });

    test('中文查询：义项全等命中', () {
      final r = searchPhrases(table, '考虑到');
      expect(r.first.phrase, 'take into account');
    });

    test('中文查询：义项包含也能命中', () {
      final r = searchPhrases(table, '起飞');
      expect(r.first.phrase, 'take off');
    });
  });

  group('parseAiWordSuggestions', () {
    test('标准 JSON 数组', () {
      final r = parseAiWordSuggestions(
          '[{"w":"crucial","zh":"至关重要的"},{"w":"vital","zh":"重要的"}]');
      expect(r.length, 2);
      expect(r.first.word, 'crucial');
      expect(r.first.zh, '至关重要的');
    });

    test('带代码块围栏与废话也能抠出数组', () {
      final r = parseAiWordSuggestions(
          '好的：\n```json\n[{"w":"key","zh":"关键的"}]\n```');
      expect(r.length, 1);
      expect(r.single.word, 'key');
    });

    test('垃圾返回给空表、重复词去重', () {
      expect(parseAiWordSuggestions('我不知道'), isEmpty);
      expect(parseAiWordSuggestions('[]'), isEmpty);
      final r = parseAiWordSuggestions(
          '[{"w":"key","zh":"关键"},{"w":"Key","zh":"钥匙"},{"w":"","zh":"x"}]');
      expect(r.length, 1);
    });
  });
}

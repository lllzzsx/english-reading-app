// M11：两层词典（ky 考研 / ext 非考研常用 / prop 专名）合并的回归测试。
// 覆盖：tier/kind 字段解析、三层查词路径（大写 prop 命中、ext 变形词
// 命中、普通词大小写不回归）、收藏 tier 快照与老数据兼容、搜索排序
// 考研优先、徽标组件渲染。
// 真实资产的计数是数据验收结论（见 M11 报告）：
//   全表 34,819 = ky 7,415 + ext 23,617 + prop 3,787（含手补 5）。
import 'dart:convert';
import 'dart:io';

import 'package:english_reading_app/dict_search.dart';
import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/services.dart';
import 'package:english_reading_app/store.dart';
import 'package:english_reading_app/widgets/tier_badge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

DictEntry _entry(String word, {String tier = 'ky', String tr = ''}) =>
    DictEntry(
      word: word,
      phonetic: '',
      pos: const [],
      translation: tr,
      forms: const {},
      derivatives: const [],
      tier: tier,
    );

void main() {
  group('M11 · DictEntry tier/kind 解析', () {
    test('tier 与 kind 正常读入', () {
      final e = DictEntry.fromJson('Newton', {
        'w': 'Newton',
        'ph': '',
        'pos': <String>[],
        'tr': 'n. 牛顿',
        'forms': <String, String>{},
        'tier': 'prop',
        'kind': '人名',
      });
      expect(e.tier, 'prop');
      expect(e.isProp, isTrue);
      expect(e.isKy, isFalse);
      expect(e.kind, '人名');
    });

    test('无 tier 键的老数据按 ky 读（合并前资产兼容）', () {
      final e = DictEntry.fromJson('abandon', {
        'w': 'abandon',
        'ph': '',
        'pos': <String>[],
        'tr': 'vt. 放弃',
        'forms': <String, String>{},
      });
      expect(e.tier, 'ky');
      expect(e.isKy, isTrue);
      expect(e.kind, isNull);
    });

    test('ext 条目与空 kind 的处理', () {
      final e = DictEntry.fromJson('informal', {
        'w': 'informal',
        'ph': '',
        'pos': <String>[],
        'tr': 'a. 非正式的',
        'forms': <String, String>{},
        'tier': 'ext',
        'kind': '',
      });
      expect(e.tier, 'ext');
      expect(e.isKy, isFalse);
      expect(e.kind, isNull);
    });
  });

  group('M11 · 真实资产（137 片合并）', () {
    late DataService data;
    late DictionaryService svc;

    setUpAll(() {
      Map<String, dynamic> loadSplit(List<String> paths) => {
            for (final path in paths)
              ...jsonDecode(File(path).readAsStringSync())
                  as Map<String, dynamic>,
          };
      data = DataService();
      final dictJson = loadSplit([
        for (var i = 0; i < 137; i++)
          'assets/dict_${i.toString().padLeft(3, '0')}.json',
      ]);
      data.dict = dictJson.map((k, v) =>
          MapEntry(k, DictEntry.fromJson(k, v as Map<String, dynamic>)));
      data.lemmaIndex = loadSplit([
        for (final c in ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'])
          'assets/lemma_index_$c.json',
      ]).map((k, v) => MapEntry(k, v.toString()));
      data.ownLemma = loadSplit([
        for (var i = 0; i < 16; i++)
          'assets/own_lemma_${i.toString().padLeft(2, '0')}.json',
      ]).map((k, v) => MapEntry(k, v.toString()));
      svc = DictionaryService(data);
    });

    test('总数与三层计数与验收结论一致', () {
      expect(data.dict.length, 34819);
      final byTier = <String, int>{};
      for (final e in data.dict.values) {
        byTier[e.tier] = (byTier[e.tier] ?? 0) + 1;
      }
      expect(byTier, {'ky': 7415, 'ext': 23617, 'prop': 3787});
    });

    test('informal 在 ext 层且带释义，informals 能还原命中', () {
      final e = data.dict['informal']!;
      expect(e.tier, 'ext');
      expect(e.translation, contains('非正式'));
      expect(e.forms['s'], 'informals');
      final r = svc.lookup('informals');
      expect(r.lemma, 'informal');
      expect(r.entry?.tier, 'ext');
    });

    test('doodle 在 ext 层（30,000 扩围点名项），doodles 能还原命中', () {
      final e = data.dict['doodle']!;
      expect(e.tier, 'ext');
      expect(e.translation, contains('涂鸦'));
      final r = svc.lookup('doodles');
      expect(r.lemma, 'doodle');
      expect(r.entry, isNotNull);
    });

    test('大写 prop 命中：China 带 kind，Newton / Pokemon 手补在册', () {
      final china = svc.lookup('China');
      expect(china.via, 'prop');
      expect(china.entry?.tier, 'prop');
      expect(china.entry?.kind, '地名');
      expect(china.surface, 'China');
      final newton = svc.lookup('Newton');
      expect(newton.entry?.tier, 'prop');
      expect(newton.entry?.kind, '人名');
      final pokemon = svc.lookup('Pokemon');
      expect(pokemon.entry?.tier, 'prop');
      expect(pokemon.entry?.kind, '专名');
      expect(pokemon.entry?.translation, contains('口袋妖怪'));
    });

    test('普通词大小写不回归：china 走 ky、The 句首大写照常命中', () {
      final lower = svc.lookup('china');
      expect(lower.entry?.tier, 'ky');
      final the = svc.lookup('The');
      expect(the.lemma, 'the');
      expect(the.entry, isNotNull);
      // own-lemma 优先于直查的旧次序不能被原样直查打乱。
      expect(svc.lookup('leaves').lemma, 'leave');
      expect(svc.lookup('studies').lemma, 'study');
    });

    test('known_forms 含补充层词形（doodles / informals）', () {
      final known = <String>[];
      for (final c in ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i']) {
        known.addAll(
            (jsonDecode(File('assets/known_forms_$c.json').readAsStringSync())
                    as List)
                .cast<String>());
      }
      expect(known, contains('doodles'));
      expect(known, contains('informals'));
      expect(known.length, 62521);
    });
  });

  group('M11 · WordFav tier 快照与老数据兼容', () {
    test('带 tier 的收藏编解码不丢', () {
      const fav = WordFav(lemma: 'doodle', tier: 'ext', date: '2026-12-05');
      final back = decodeWordFavs(encodeWordFavs([fav]));
      expect(back.single.tier, 'ext');
      expect(back.single.lemma, 'doodle');
    });

    test('老记录无 tier：解码为 null，resolvedTier 回填/兜底不崩', () {
      final back = decodeWordFavs(
          '[{"lemma":"informal","date":"2026-12-01"},'
          '{"lemma":"abandon","date":"2026-12-01"}]');
      expect(back, hasLength(2));
      expect(back.first.tier, isNull);
      final dict = {
        'informal': _entry('informal', tier: 'ext'),
        'abandon': _entry('abandon'),
      };
      expect(back[0].resolvedTier(dict), 'ext');
      expect(back[1].resolvedTier(dict), 'ky');
      // 词典里也没有的老词：兜底 ky（M11 前收藏的本来就只有考研词）。
      expect(back[0].resolvedTier(const {}), 'ky');
    });

    test('tierGroupOf：ky 进考研组，ext/prop 进非考研组', () {
      expect(tierGroupOf('ky'), 'ky');
      expect(tierGroupOf('ext'), 'nonKy');
      expect(tierGroupOf('prop'), 'nonKy');
    });
  });

  group('M11 · 搜索排序考研优先', () {
    test('英文前缀档：ky 在前，档内原有顺序保持', () {
      final entries = [
        _entry('applepie', tier: 'ext'),
        _entry('applesauce', tier: 'ext'),
        _entry('apply'),
        _entry('apple'),
      ];
      final r = searchDict(entries, 'app');
      expect(r.map((e) => e.word).toList(),
          ['apple', 'apply', 'applepie', 'applesauce']);
    });

    test('中文反查：同位置命中时 ky 在前', () {
      final entries = [
        _entry('waive', tier: 'ext', tr: 'vt. 放弃'),
        _entry('abandon', tr: 'vt. 放弃'),
      ];
      final r = searchDict(entries, '放弃');
      expect(r.first.word, 'abandon');
    });

    test('全 ky 时结果与旧行为一致（不重排）', () {
      final entries = [_entry('apply'), _entry('apple')];
      final r = searchDict(entries, 'app');
      expect(r.map((e) => e.word).toList(), ['apple', 'apply']);
    });
  });

  group('M11 · 徽标组件', () {
    testWidgets('TierBadge 显示「考研」，PropKindLabel 显示 kind', (t) async {
      await t.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: Row(children: [TierBadge(), PropKindLabel(kind: '人名')]),
        ),
      ));
      expect(find.text('考研'), findsOneWidget);
      expect(find.text('人名'), findsOneWidget);
    });
  });
}

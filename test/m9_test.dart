// M9：geminiNero 例句 + 词根词缀数据（worddata/merged.tsv，经
// qa-report-2 全量校验 + 抽查）已并入真实词典资产的回归测试。
// 覆盖数是数据的验收结论，不是随手写的期望值：
//   ex 7,415 / 7,415（每词 1 条，中译全有）；root 4,910 / 7,415。
import 'dart:convert';
import 'dart:io';

import 'package:english_reading_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('M9 真实资产 ex/root', () {
    late Map<String, DictEntry> dict;

    setUpAll(() {
      final merged = <String, dynamic>{};
      for (var i = 0; i < 137; i++) {
        final name = 'assets/dict_${i.toString().padLeft(3, '0')}.json';
        merged.addAll(
            jsonDecode(File(name).readAsStringSync()) as Map<String, dynamic>);
      }
      dict = merged.map((k, v) =>
          MapEntry(k, DictEntry.fromJson(k, v as Map<String, dynamic>)));
    });

    test('词条总数与 ex/root 覆盖数与验收结论一致', () {
      expect(dict.length, 34819); // M11 合并两层后的全表（ky 7415 + ext/prop）
      final withEx = dict.values.where((e) => e.examples.isNotEmpty).length;
      final withRoot = dict.values.where((e) => e.rootAffix.isNotEmpty).length;
      expect(withEx, 7415);
      expect(withRoot, 4910);
    });

    test('每条例句英中都不为空', () {
      for (final e in dict.values) {
        for (final ex in e.examples) {
          expect(ex.text, isNotEmpty, reason: e.word);
          expect(ex.translation, isNotEmpty, reason: e.word);
        }
      }
    });

    test('prevent 的 root 是词根+拆分拼合串，例句带中译', () {
      final e = dict['prevent']!;
      expect(e.examples, hasLength(1));
      expect(e.examples.single.text, contains('prevent'));
      expect(e.examples.single.translation, contains('防止'));
      expect(e.rootAffix,
          'pre-（预先）、vent（来）；pre-（预先）+ vent（来）→ 预先阻挡；预防；阻止');
    });

    test('Sheets 布尔化的 false / true 两行已还原并带例句', () {
      final f = dict['false']!;
      expect(f.examples.single.text, contains('false'));
      expect(f.rootAffix, 'fals（假，错）+ -e');
      final t = dict['true']!;
      expect(t.examples.single.text, contains('true'));
      expect(t.rootAffix, isEmpty);
    });

    test('无词根数据的词 rootAffix 为空、例句照常', () {
      final e = dict['a']!;
      expect(e.examples, hasLength(1));
      expect(e.rootAffix, isEmpty);
    });

    test('老字段未受影响：advice 的 cnt/def 仍在', () {
      final n = dict['advice']!;
      expect(n.countability, isNotNull);
      expect(n.definition, isNotEmpty);
      expect(n.examples, hasLength(1));
    });
  });
}

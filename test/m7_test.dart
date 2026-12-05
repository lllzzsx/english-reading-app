import 'dart:convert';
import 'dart:io';

import 'package:english_reading_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

/// M7：可数性数据集合并（geminiNero 标注 + QA/抽查校验）。
///
/// 覆盖口径：
/// - cnt 编码解析（'C' / 'U' / 'C,U'，存疑带 '?' 后缀，老数据无此键）；
/// - 真实资产：5,329 个名词带可数性、624 个存疑、复数修正/补全已落盘；
/// - 展示文案 countabilityLabel：确切才给文案，存疑恒为 null——弹窗、
///   详情页与生词本快照（state.toggleWord 存的正是这个文案）共用同一口径，
///   所以这里测准它就等于测准三处展示。
void main() {
  group('M7 · cnt 编码解析', () {
    DictEntry entry(Map<String, dynamic> extra) => DictEntry.fromJson('x', {
          'w': 'x',
          'ph': '',
          'pos': ['n.'],
          'tr': 'n. 测试',
          'forms': <String, String>{},
          'der': <String>[],
          ...extra,
        });

    test('C,U 确切结论：解析出结论且不存疑', () {
      final e = entry({'cnt': 'C,U'});
      expect(e.countability, 'C,U');
      expect(e.countabilityUncertain, isFalse);
    });

    test('带 ? 后缀：结论照存，但标存疑', () {
      final e = entry({'cnt': 'U?'});
      expect(e.countability, 'U');
      expect(e.countabilityUncertain, isTrue);
    });

    test('老数据无 cnt 键：countability 为 null（与 M6 以前一致）', () {
      final e = entry({});
      expect(e.countability, isNull);
      expect(e.countabilityUncertain, isFalse);
      expect(e.countabilityLabel, isNull);
    });
  });

  group('M7 · 展示文案 countabilityLabel', () {
    DictEntry entry(String? cnt, [Map<String, String> forms = const {}]) =>
        DictEntry(
          word: 'x',
          phonetic: '',
          pos: const ['n.'],
          translation: 'n. 测试',
          forms: forms,
          derivatives: const [],
          countability: cnt == null
              ? null
              : cnt.replaceAll('?', ''),
          countabilityUncertain: cnt?.endsWith('?') ?? false,
        );

    test('可数：带复数', () {
      expect(entry('C', {'s': 'apples'}).countabilityLabel, '可数名词 · 复数 apples');
    });

    test('可数·不可数：带复数', () {
      expect(entry('C,U', {'s': 'removes'}).countabilityLabel,
          '可数·不可数 · 复数 removes');
    });

    test('不可数：不带复数', () {
      expect(entry('U', {'s': 'informations'}).countabilityLabel, '不可数名词');
    });

    test('存疑：文案恒为 null，不展示', () {
      expect(entry('U?').countabilityLabel, isNull);
      expect(entry('C?', {'s': 'xs'}).countabilityLabel, isNull);
    });

    test('无数据：文案为 null', () {
      expect(entry(null).countabilityLabel, isNull);
    });
  });

  group('M7 · 真实资产（137 片合并）', () {
    final merged = <String, dynamic>{};
    for (var i = 0; i < 137; i++) {
      final path = 'assets/dict_${i.toString().padLeft(3, '0')}.json';
      merged.addAll(
          jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>);
    }
    final dict = merged.map(
        (k, v) => MapEntry(k, DictEntry.fromJson(k, v as Map<String, dynamic>)));

    test('覆盖：5329 词带可数性，624 存疑，4705 可展示', () {
      final withCnt = dict.values.where((e) => e.countability != null);
      expect(withCnt.length, 5329);
      expect(withCnt.where((e) => e.countabilityUncertain).length, 624);
      expect(dict.values.where((e) => e.countabilityLabel != null).length,
          5329 - 624);
    });

    test('remove：抽查修正已落盘（C,U / removes）', () {
      final e = dict['remove']!;
      expect(e.countability, 'C,U');
      expect(e.countabilityUncertain, isFalse);
      expect(e.forms['s'], 'removes');
      expect(e.countabilityLabel, '可数·不可数 · 复数 removes');
    });

    test('apple：已知可数名词，文案带复数', () {
      final e = dict['apple']!;
      expect(e.countability, 'C');
      expect(e.countabilityLabel, '可数名词 · 复数 apples');
    });

    test('abandon：存疑词，数据在但不展示', () {
      final e = dict['abandon']!;
      expect(e.countability, 'U');
      expect(e.countabilityUncertain, isTrue);
      expect(e.countabilityLabel, isNull);
    });

    test('information：不可数，文案不带复数', () {
      final e = dict['information']!;
      expect(e.countability, 'U');
      expect(e.countabilityLabel, '不可数名词');
    });

    test('复数修正已落盘：sheep / person', () {
      expect(dict['sheep']!.forms['s'], 'sheep');
      expect(dict['person']!.forms['s'], 'people');
      expect(dict['person']!.countabilityLabel, '可数名词 · 复数 people');
    });
  });
}

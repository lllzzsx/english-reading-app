import 'dart:convert';
import 'dart:io';

import 'package:english_reading_app/models.dart';
import 'package:english_reading_app/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// 词形还原单元测试：与 tools/test_lemma.py 同一测试集、同一期望。
/// 注：leaves 在 ECDICT 里被断言为 leave 的三单形式（0:leave），
/// leaf 的复数读法该词典未给映射，故期望值按实际数据修正为 leave 并注明。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final cases = <String, String>{
    'studies': 'study',
    'went': 'go',
    'children': 'child',
    'better': 'good',
    'running': 'run',
    'stopped': 'stop',
    'analyses': 'analysis',
    'leaves': 'leave', // ECDICT 数据断言（见上注），非 leaf
    'played': 'play',
    'bigger': 'big',
    'happiest': 'happy',
    'tries': 'try',
    'watches': 'watch',
    'carried': 'carry',
    'swimming': 'swim',
    'making': 'make',
    'took': 'take',
    'mice': 'mouse',
    'feet': 'foot',
    'heroes': 'hero',
  };

  test('词形还原 20 例', () async {
    // dict / own_lemma 已拆成每片 < 84KB 的两位序号分片，lemma_index
    // 已拆成 *_a / *_b / *_c 三片（单片 < 85KB），测试里合并回一张表。
    Map<String, dynamic> loadSplit(List<String> paths) => {
          for (final path in paths)
            ...jsonDecode(File(path).readAsStringSync())
                as Map<String, dynamic>,
        };

    final data = DataService();
    final dictJson = loadSplit([
      'assets/dict_00.json',
      'assets/dict_01.json',
      'assets/dict_02.json',
      'assets/dict_03.json',
      'assets/dict_04.json',
      'assets/dict_05.json',
      'assets/dict_06.json',
      'assets/dict_07.json',
      'assets/dict_08.json',
      'assets/dict_09.json',
      'assets/dict_10.json',
      'assets/dict_11.json',
      'assets/dict_12.json',
      'assets/dict_13.json',
      'assets/dict_14.json',
      'assets/dict_15.json',
      'assets/dict_16.json',
      'assets/dict_17.json',
      'assets/dict_18.json',
      'assets/dict_19.json',
      'assets/dict_20.json',
      'assets/dict_21.json',
      'assets/dict_22.json',
      'assets/dict_23.json',
      'assets/dict_24.json',
      'assets/dict_25.json',
      'assets/dict_26.json',
      'assets/dict_27.json',
      'assets/dict_28.json',
      'assets/dict_29.json',
      'assets/dict_30.json',
      'assets/dict_31.json',
      'assets/dict_32.json',
      'assets/dict_33.json',
      'assets/dict_34.json',
      'assets/dict_35.json',
      'assets/dict_36.json',
      'assets/dict_37.json',
      'assets/dict_38.json',
      'assets/dict_39.json',
      'assets/dict_40.json',
      'assets/dict_41.json',
      'assets/dict_42.json',
      'assets/dict_43.json',
      'assets/dict_44.json',
      'assets/dict_45.json',
      'assets/dict_46.json',
      'assets/dict_47.json',
      'assets/dict_48.json',
      'assets/dict_49.json',
      'assets/dict_50.json',
      'assets/dict_51.json',
      'assets/dict_52.json',
      'assets/dict_53.json',
      'assets/dict_54.json',
      'assets/dict_55.json',
      'assets/dict_56.json',
      'assets/dict_57.json',
      'assets/dict_58.json',
    ]);
    data.dict = dictJson.map((k, v) =>
        MapEntry(k, DictEntry.fromJson(k, v as Map<String, dynamic>)));
    data.lemmaIndex = loadSplit([
      'assets/lemma_index_a.json',
      'assets/lemma_index_b.json',
      'assets/lemma_index_c.json',
    ]).map((k, v) => MapEntry(k, v.toString()));
    data.ownLemma = loadSplit([
      'assets/own_lemma_00.json',
      'assets/own_lemma_01.json',
      'assets/own_lemma_02.json',
      'assets/own_lemma_03.json',
      'assets/own_lemma_04.json',
      'assets/own_lemma_05.json',
      'assets/own_lemma_06.json',
      'assets/own_lemma_07.json',
      'assets/own_lemma_08.json',
      'assets/own_lemma_09.json',
      'assets/own_lemma_10.json',
      'assets/own_lemma_11.json',
      'assets/own_lemma_12.json',
      'assets/own_lemma_13.json',
      'assets/own_lemma_14.json',
      'assets/own_lemma_15.json',
    ]).map((k, v) => MapEntry(k, v.toString()));

    final svc = DictionaryService(data);
    var ok = 0;
    cases.forEach((surface, expected) {
      final got = svc.lookup(surface).lemma;
      if (got == expected) ok++;
      expect(got, expected, reason: '$surface 应还原为 $expected');
    });
    // ignore: avoid_print
    print('lemma: $ok/${cases.length}');
  });
}

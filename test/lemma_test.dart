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
      'assets/dict_000.json',
      'assets/dict_001.json',
      'assets/dict_002.json',
      'assets/dict_003.json',
      'assets/dict_004.json',
      'assets/dict_005.json',
      'assets/dict_006.json',
      'assets/dict_007.json',
      'assets/dict_008.json',
      'assets/dict_009.json',
      'assets/dict_010.json',
      'assets/dict_011.json',
      'assets/dict_012.json',
      'assets/dict_013.json',
      'assets/dict_014.json',
      'assets/dict_015.json',
      'assets/dict_016.json',
      'assets/dict_017.json',
      'assets/dict_018.json',
      'assets/dict_019.json',
      'assets/dict_020.json',
      'assets/dict_021.json',
      'assets/dict_022.json',
      'assets/dict_023.json',
      'assets/dict_024.json',
      'assets/dict_025.json',
      'assets/dict_026.json',
      'assets/dict_027.json',
      'assets/dict_028.json',
      'assets/dict_029.json',
      'assets/dict_030.json',
      'assets/dict_031.json',
      'assets/dict_032.json',
      'assets/dict_033.json',
      'assets/dict_034.json',
      'assets/dict_035.json',
      'assets/dict_036.json',
      'assets/dict_037.json',
      'assets/dict_038.json',
      'assets/dict_039.json',
      'assets/dict_040.json',
      'assets/dict_041.json',
      'assets/dict_042.json',
      'assets/dict_043.json',
      'assets/dict_044.json',
      'assets/dict_045.json',
      'assets/dict_046.json',
      'assets/dict_047.json',
      'assets/dict_048.json',
      'assets/dict_049.json',
      'assets/dict_050.json',
      'assets/dict_051.json',
      'assets/dict_052.json',
      'assets/dict_053.json',
      'assets/dict_054.json',
      'assets/dict_055.json',
      'assets/dict_056.json',
      'assets/dict_057.json',
      'assets/dict_058.json',
      'assets/dict_059.json',
      'assets/dict_060.json',
      'assets/dict_061.json',
      'assets/dict_062.json',
      'assets/dict_063.json',
      'assets/dict_064.json',
      'assets/dict_065.json',
      'assets/dict_066.json',
      'assets/dict_067.json',
      'assets/dict_068.json',
      'assets/dict_069.json',
      'assets/dict_070.json',
      'assets/dict_071.json',
      'assets/dict_072.json',
      'assets/dict_073.json',
      'assets/dict_074.json',
      'assets/dict_075.json',
      'assets/dict_076.json',
      'assets/dict_077.json',
      'assets/dict_078.json',
      'assets/dict_079.json',
      'assets/dict_080.json',
      'assets/dict_081.json',
      'assets/dict_082.json',
      'assets/dict_083.json',
      'assets/dict_084.json',
      'assets/dict_085.json',
      'assets/dict_086.json',
      'assets/dict_087.json',
      'assets/dict_088.json',
      'assets/dict_089.json',
      'assets/dict_090.json',
      'assets/dict_091.json',
      'assets/dict_092.json',
      'assets/dict_093.json',
      'assets/dict_094.json',
      'assets/dict_095.json',
      'assets/dict_096.json',
      'assets/dict_097.json',
      'assets/dict_098.json',
      'assets/dict_099.json',
      'assets/dict_100.json',
      'assets/dict_101.json',
      'assets/dict_102.json',
      'assets/dict_103.json',
      'assets/dict_104.json',
      'assets/dict_105.json',
      'assets/dict_106.json',
      'assets/dict_107.json',
      'assets/dict_108.json',
      'assets/dict_109.json',
      'assets/dict_110.json',
      'assets/dict_111.json',
      'assets/dict_112.json',
      'assets/dict_113.json',
      'assets/dict_114.json',
      'assets/dict_115.json',
      'assets/dict_116.json',
      'assets/dict_117.json',
      'assets/dict_118.json',
      'assets/dict_119.json',
      'assets/dict_120.json',
      'assets/dict_121.json',
      'assets/dict_122.json',
      'assets/dict_123.json',
      'assets/dict_124.json',
      'assets/dict_125.json',
      'assets/dict_126.json',
      'assets/dict_127.json',
      'assets/dict_128.json',
      'assets/dict_129.json',
      'assets/dict_130.json',
      'assets/dict_131.json',
      'assets/dict_132.json',
      'assets/dict_133.json',
      'assets/dict_134.json',
      'assets/dict_135.json',
      'assets/dict_136.json',
    ]);
    data.dict = dictJson.map((k, v) =>
        MapEntry(k, DictEntry.fromJson(k, v as Map<String, dynamic>)));
    data.lemmaIndex = loadSplit([
      'assets/lemma_index_a.json',
      'assets/lemma_index_b.json',
      'assets/lemma_index_c.json',
      'assets/lemma_index_d.json',
      'assets/lemma_index_e.json',
      'assets/lemma_index_f.json',
      'assets/lemma_index_g.json',
      'assets/lemma_index_h.json',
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

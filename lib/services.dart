import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import 'derivatives.dart';
import 'models.dart';

/// 数据层：从 assets 加载文章与词典，全部离线可用。
class DataService {
  List<Article> articles = [];
  Map<String, DictEntry> dict = {};
  Map<String, String> lemmaIndex = {}; // 词形 -> 原形（原形词条 exchange 展开）
  Map<String, String> ownLemma = {}; // 词形 -> 原形（词形行自身 0: 断言，优先级最高）
  bool loaded = false;

  /// 读一个顶层为 JSON 对象的 asset 文件。
  static Future<Map<String, dynamic>> _loadJsonObject(String path) async =>
      jsonDecode(await rootBundle.loadString(path)) as Map<String, dynamic>;

  /// dict / own_lemma 因推送命令的单参数长度限制，已拆成每片 < 84KB 的
  /// 两位序号分片（tools/split_assets_tiny.py）；lemma_index 也因同一限制
  /// 拆成 *_a / *_b / *_c 三片（tools/split_assets_small.py）。
  /// 这里把任意多片合并回同一张表，上层无感知。
  static Future<Map<String, dynamic>> _loadSplitObject(
      List<String> paths) async {
    final merged = <String, dynamic>{};
    for (final path in paths) {
      merged.addAll(await _loadJsonObject(path));
    }
    return merged;
  }

  Future<void> load() async {
    final artRaw = await rootBundle.loadString('assets/articles.json');
    articles = (jsonDecode(artRaw) as List)
        .map((e) => Article.fromJson(e as Map<String, dynamic>))
        .toList();

    final dictJson = await _loadSplitObject([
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
    dict = dictJson.map(
      (k, v) => MapEntry(k, DictEntry.fromJson(k, v as Map<String, dynamic>)),
    );

    final idxJson = await _loadSplitObject([
      'assets/lemma_index_a.json',
      'assets/lemma_index_b.json',
      'assets/lemma_index_c.json',
    ]);
    lemmaIndex = idxJson.map((k, v) => MapEntry(k, v.toString()));

    final ownJson = await _loadSplitObject([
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
    ]);
    ownLemma = ownJson.map((k, v) => MapEntry(k, v.toString()));

    loaded = true;
  }
}

/// 查词服务：还原顺序与 tools/test_lemma.py 完全一致（验证正确率 19/20）。
/// own-lemma（ECDICT 词形行自身断言）-> 词条直查 -> 索引 -> 规则兜底。
class DictionaryService {
  final DataService data;
  DictionaryService(this.data);

  /// 离线同族衍生词（合并词典自带 der + 词族表 + 双向构词法，全部保证词典内可跳转）。
  List<String> derivativesFor(DictEntry entry) =>
      resolveDerivatives(entry, data.dict);

  /// 离线同族衍生词（附规范化词性与精简核心释义，用于结构化列表展示）。
  List<DerivativeItem> derivativeItemsFor(DictEntry entry) =>
      resolveDerivativeItems(entry, data.dict);

  LookupResult lookup(String surfaceRaw) {
    final surface =
        surfaceRaw.toLowerCase().replaceAll(RegExp(r"^[^a-z']+|[^a-z']+$"), '');
    if (surface.isEmpty) {
      return LookupResult(
          surface: surfaceRaw, lemma: surfaceRaw, entry: null, via: 'miss');
    }
    final own = data.ownLemma[surface];
    if (own != null && data.dict.containsKey(own)) {
      return LookupResult(
          surface: surface,
          lemma: own,
          entry: data.dict[own],
          via: 'own-lemma');
    }
    if (data.dict.containsKey(surface)) {
      return LookupResult(
          surface: surface,
          lemma: surface,
          entry: data.dict[surface],
          via: 'direct');
    }
    final idx = data.lemmaIndex[surface];
    if (idx != null && data.dict.containsKey(idx)) {
      return LookupResult(
          surface: surface, lemma: idx, entry: data.dict[idx], via: 'index');
    }
    for (final cand in _ruleCandidates(surface)) {
      if (data.dict.containsKey(cand)) {
        return LookupResult(
            surface: surface, lemma: cand, entry: data.dict[cand], via: 'rule');
      }
    }
    return LookupResult(
        surface: surface, lemma: surface, entry: null, via: 'miss');
  }

  String? _undouble(String w) {
    if (w.length >= 2 &&
        w[w.length - 1] == w[w.length - 2] &&
        !'aeiou'.contains(w[w.length - 1])) {
      return w.substring(0, w.length - 1);
    }
    return null;
  }

  List<String> _ruleCandidates(String w) {
    final cands = <String?>[];
    if (w.endsWith('ied') && w.length > 4) {
      cands.add('${w.substring(0, w.length - 3)}y');
    }
    if (w.endsWith('ies') && w.length > 4) {
      cands.add('${w.substring(0, w.length - 3)}y');
    }
    if (w.endsWith('ing') && w.length > 5) {
      final base = w.substring(0, w.length - 3);
      cands.addAll([base, '${base}e', _undouble(base)]);
    }
    if (w.endsWith('ed') && w.length > 4) {
      final base = w.substring(0, w.length - 2);
      cands.addAll(
          [base, '${base}e', _undouble(base), w.substring(0, w.length - 1)]);
    }
    if (RegExp(r'(ches|shes|sses|xes|zes|oes)$').hasMatch(w)) {
      cands.add(w.substring(0, w.length - 2));
    }
    if (w.endsWith('es') && w.length > 3) {
      cands.add(w.substring(0, w.length - 2));
    }
    if (w.endsWith('s') && !w.endsWith('ss') && w.length > 3) {
      cands.add(w.substring(0, w.length - 1));
    }
    if (w.endsWith('ier') && w.length > 4) {
      cands.add('${w.substring(0, w.length - 3)}y');
    }
    if (w.endsWith('iest') && w.length > 5) {
      cands.add('${w.substring(0, w.length - 4)}y');
    }
    if (w.endsWith('er') && w.length > 4) {
      final base = w.substring(0, w.length - 2);
      cands.addAll([base, '${base}e', _undouble(base)]);
    }
    if (w.endsWith('est') && w.length > 5) {
      final base = w.substring(0, w.length - 3);
      cands.addAll([base, '${base}e', _undouble(base)]);
    }
    if (w.endsWith('ves')) {
      cands.addAll([
        '${w.substring(0, w.length - 3)}f',
        '${w.substring(0, w.length - 3)}fe'
      ]);
    }
    return cands.whereType<String>().toList();
  }
}

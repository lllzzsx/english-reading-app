import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import 'derivatives.dart';
import 'models.dart';
import 'phrases.dart';
import 'sentence.dart';

/// 数据层：从 assets 加载文章与词典，全部离线可用。
class DataService {
  List<Article> articles = [];
  Map<String, DictEntry> dict = {};
  Map<String, String> lemmaIndex = {}; // 词形 -> 原形（原形词条 exchange 展开）
  Map<String, String> ownLemma = {}; // 词形 -> 原形（词形行自身 0: 断言，优先级最高）
  Map<String, PhraseEntry> phrases = {}; // 短语表（M15）：原形短语 -> 条目
  Map<String, List<PhraseEntry>> phrasesByWord = {}; // 组成词原形 -> 含它的短语
  bool loaded = false;

  /// 读一个顶层为 JSON 对象的 asset 文件。
  static Future<Map<String, dynamic>> _loadJsonObject(String path) async =>
      jsonDecode(await rootBundle.loadString(path)) as Map<String, dynamic>;

  /// dict / own_lemma 因推送命令的单参数长度限制，已拆成每片 < 84KB 的
  /// 序号分片（tools/split_assets_tiny.py；dict 在 M11 合并两层后片数
  /// 过百，序号改三位）；lemma_index / known_forms 也因同一限制拆成
  /// 字母分片（tools/split_assets_small.py）。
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
    dict = dictJson.map(
      (k, v) => MapEntry(k, DictEntry.fromJson(k, v as Map<String, dynamic>)),
    );

    final idxJson = await _loadSplitObject([
      'assets/lemma_index_a.json',
      'assets/lemma_index_b.json',
      'assets/lemma_index_c.json',
      'assets/lemma_index_d.json',
      'assets/lemma_index_e.json',
      'assets/lemma_index_f.json',
      'assets/lemma_index_g.json',
      'assets/lemma_index_h.json',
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

    // 短语表（M15）：增益数据，文件缺失/损坏时静默降级为空表，
    // 不能拖垮词典主数据加载。
    try {
      final phrasesRaw =
          jsonDecode(await rootBundle.loadString('assets/phrases.json'));
      phrases = parsePhrasesJson(phrasesRaw);
      phrasesByWord = indexPhrasesByWord(phrases);
    } catch (_) {
      phrases = {};
      phrasesByWord = {};
    }

    loaded = true;
  }
}

/// 查词服务：还原顺序与 tools/test_lemma.py 完全一致（验证正确率 19/20）。
/// M11 起在最前面加一步大小写感知：含大写的点词先按原样直查（prop 层
/// 专名以原始大小写为键）；其余仍是 own-lemma（ECDICT 词形行自身断言）
/// -> 词条直查 -> 索引 -> 规则兜底。
/// 拉丁重音字母 → 基础字母的折叠表（小写预组合字符为键；大写形在
/// [_accentFold] 构建时自动补，值同步大写）。æ/œ/ß/þ 是整体字母，
/// 按常见转写展开。覆盖 Latin-1 补充与 Latin Extended-A 的常用部分，
/// 加越南语声调组合字的主要预组合形。
const _accentFoldBase = <String, String>{
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a',
  'ā': 'a', 'ă': 'a', 'ą': 'a', 'ǎ': 'a', 'ạ': 'a', 'ả': 'a',
  'ấ': 'a', 'ầ': 'a', 'ẩ': 'a', 'ẫ': 'a', 'ậ': 'a',
  'ắ': 'a', 'ằ': 'a', 'ẳ': 'a', 'ẵ': 'a', 'ặ': 'a',
  'æ': 'ae',
  'ç': 'c', 'ć': 'c', 'ĉ': 'c', 'ċ': 'c', 'č': 'c',
  'ď': 'd', 'đ': 'd', 'ð': 'd',
  'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e',
  'ē': 'e', 'ĕ': 'e', 'ė': 'e', 'ę': 'e', 'ě': 'e',
  'ẹ': 'e', 'ẻ': 'e', 'ẽ': 'e',
  'ế': 'e', 'ề': 'e', 'ể': 'e', 'ễ': 'e', 'ệ': 'e',
  'ĝ': 'g', 'ğ': 'g', 'ġ': 'g', 'ģ': 'g',
  'ĥ': 'h', 'ħ': 'h',
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i',
  'ĩ': 'i', 'ī': 'i', 'ĭ': 'i', 'į': 'i', 'ı': 'i', 'ỉ': 'i', 'ị': 'i',
  'ĵ': 'j',
  'ķ': 'k',
  'ĺ': 'l', 'ļ': 'l', 'ľ': 'l', 'ŀ': 'l', 'ł': 'l',
  'ñ': 'n', 'ń': 'n', 'ņ': 'n', 'ň': 'n',
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o',
  'ō': 'o', 'ŏ': 'o', 'ő': 'o', 'ơ': 'o',
  'ọ': 'o', 'ỏ': 'o',
  'ố': 'o', 'ồ': 'o', 'ổ': 'o', 'ỗ': 'o', 'ộ': 'o',
  'ớ': 'o', 'ờ': 'o', 'ở': 'o', 'ỡ': 'o', 'ợ': 'o',
  'œ': 'oe',
  'ŕ': 'r', 'ŗ': 'r', 'ř': 'r', // ŕ = U+0155（上一行首键即此字小写形）
  'ś': 's', 'ŝ': 's', 'ş': 's', 'š': 's', 'ș': 's',
  'ß': 'ss',
  'ţ': 't', 'ť': 't', 'ŧ': 't', 'ț': 't',
  'þ': 'th',
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u',
  'ũ': 'u', 'ū': 'u', 'ŭ': 'u', 'ů': 'u', 'ű': 'u', 'ų': 'u', 'ư': 'u',
  'ụ': 'u', 'ủ': 'u',
  'ứ': 'u', 'ừ': 'u', 'ử': 'u', 'ữ': 'u', 'ự': 'u',
  'ý': 'y', 'ÿ': 'y', 'ŷ': 'y', 'ỳ': 'y', 'ỵ': 'y', 'ỷ': 'y', 'ỹ': 'y',
  'ź': 'z', 'ż': 'z', 'ž': 'z',
};

final Map<String, String> _accentFold = () {
  final m = <String, String>{};
  _accentFoldBase.forEach((k, v) {
    m[k] = v;
    final up = k.toUpperCase();
    if (up.length == 1 && up != k) m[up] = v.toUpperCase();
  });
  m['\u1E9E'] = 'SS'; // ẞ：ß 的大写单字形（toUpperCase 给的是 SS 两字，上面补不到）
  return m;
}();

/// 口音归一化（M13）：剥掉拉丁字母的重音/附加符——预组合字符查
/// [_accentFold]（é→e、ü→u、ñ→n、ç→c），组合附加符
/// （U+0300–U+036F）直接去掉（兼容 é 的分解写法）。查词在原样未
/// 命中时用它兜底再查一次（Pokémon → Pokemon）。纯函数。
String stripAccents(String input) {
  final b = StringBuffer();
  for (final r in input.runes) {
    if (r >= 0x0300 && r <= 0x036F) continue;
    final ch = String.fromCharCode(r);
    b.write(_accentFold[ch] ?? ch);
  }
  return b.toString();
}

class DictionaryService {
  final DataService data;
  DictionaryService(this.data);

  /// 离线同族衍生词（合并词典自带 der + 词族表 + 双向构词法，全部保证词典内可跳转）。
  List<String> derivativesFor(DictEntry entry) =>
      resolveDerivatives(entry, data.dict);

  /// 离线同族衍生词（附规范化词性与精简核心释义，用于结构化列表展示）。
  List<DerivativeItem> derivativeItemsFor(DictEntry entry) =>
      resolveDerivativeItems(entry, data.dict);

  /// 只取还原后的原形（M13 收藏标注用：正文词形 → 生词本收藏的键）。
  String resolveLemma(String token) => lookup(token).lemma;

  /// 这个词（原形）的常用短语（M15）：短语数据未到位时为空表，
  /// 界面整栏不显示。
  List<PhraseEntry> phrasesForWord(String word) =>
      data.phrasesByWord[word.toLowerCase()] ?? const [];

  /// 短语匹配索引（M16）：全 App 只建一次。M15 时每段每次重建都现建
  /// 1 万条索引 + 逐词查原形，滚动时疯狂重算，是页面变卡的主因。
  PhraseIndex? _phraseIndex;

  /// 段落短语命中的备忘（M16）：同一段正文（标题/段落文本作键）只算
  /// 一次，之后阅读页怎么重建都是直接取结果。上限 300 段，超了整表
  /// 清空重来（文章切换频繁时不让它无限涨）。
  final Map<String, List<PhraseSpan>> _spanCache = {};

  /// 一段正文里的短语命中（M15）：逐词还原原形后做最长匹配，
  /// 返回单词序号口径的命中段（与点词/选句共用同一序号空间）。
  List<PhraseSpan> phraseSpansFor(String text) {
    if (data.phrases.isEmpty) return const [];
    final cached = _spanCache[text];
    if (cached != null) return cached;
    final index = _phraseIndex ??= buildPhraseIndex(data.phrases);
    final tokens = tokenizeParagraph(text);
    final ordinals = wordOrdinalsOf(tokens);
    final lemmas = <String>[];
    for (var i = 0; i < tokens.length; i++) {
      if (ordinals[i] < 0) continue;
      lemmas.add(resolveLemma(tokens[i]).toLowerCase());
    }
    final spans = matchPhraseSpansWithIndex(lemmas, index);
    if (_spanCache.length >= 300) _spanCache.clear();
    _spanCache[text] = spans;
    return spans;
  }

  /// 查词（三段式）：
  /// 1) 大小写感知（M11）：点到的词含大写时先按原样直查（prop 层
  ///    专名，via='prop'）；普通小写词不启这一步——own-lemma 优先于
  ///    直查的次序不能动（leaves 词典里有自己的条目，但应先还原
  ///    到 leave）。
  /// 2) 口音归一化（M13）：含重音字母时剥口音再直查一次
  ///    （Pokémon → Pokemon，含大写 prop 路径与小写直查）。
  /// 3) 原有小写还原流程（_lowerFlow）：own-lemma → 直查 → 词形
  ///    索引 → 规则候选；第 2 步剥过口音且本步未命中时，再对剥口音
  ///    形重试一遍本步。纯 ASCII 词只走 1)/3)，行为与旧版一致。
  LookupResult lookup(String surfaceRaw) {
    final cleaned = surfaceRaw.replaceAll(
        RegExp(r"^[^\p{L}']+|[^\p{L}']+$", unicode: true), '');
    if (cleaned.isEmpty) {
      return LookupResult(
          surface: surfaceRaw, lemma: surfaceRaw, entry: null, via: 'miss');
    }
    final exact = _exactHit(cleaned);
    if (exact != null) return exact;
    final stripped = stripAccents(cleaned);
    if (stripped != cleaned && stripped.isNotEmpty) {
      final hit = _exactHit(stripped, surfaceOverride: cleaned) ??
          _directLowerHit(stripped, surfaceOverride: cleaned);
      if (hit != null) return hit;
    }
    var result = _lowerFlow(cleaned);
    if (result.entry == null && stripped != cleaned && stripped.isNotEmpty) {
      final retry =
          _lowerFlow(stripped, surfaceOverride: cleaned.toLowerCase());
      if (retry.entry != null) result = retry;
    }
    return result;
  }

  /// 含大写时按原样直查（prop/direct）；全小写直接跳过（见 lookup
  /// 第 1 步的次序说明）。[surfaceOverride] 供剥口音路径保留所点原词
  /// 作弹窗标题。
  LookupResult? _exactHit(String word, {String? surfaceOverride}) {
    if (word == word.toLowerCase()) return null;
    final exact = data.dict[word];
    if (exact == null) return null;
    return LookupResult(
        surface: surfaceOverride ?? word,
        lemma: word,
        entry: exact,
        via: exact.isProp ? 'prop' : 'direct');
  }

  /// 小写直查（只在剥口音路径里用：café → cafe 这类原词在旧分词下
  /// 根本成不了词，任何命中都是净收益，不碰 leaves 的次序问题）。
  LookupResult? _directLowerHit(String word, {String? surfaceOverride}) {
    final lw = word.toLowerCase();
    final entry = data.dict[lw];
    if (entry == null) return null;
    return LookupResult(
        surface: surfaceOverride ?? word,
        lemma: lw,
        entry: entry,
        via: 'direct');
  }

  /// 小写还原流程（旧 lookup 的主体，口径一字未动）：own-lemma →
  /// 直查 → 词形索引 → 规则候选。[surfaceOverride] 只改结果里带回
  /// 的所点词显示，不改查询键。
  LookupResult _lowerFlow(String word, {String? surfaceOverride}) {
    final surface = word.toLowerCase();
    final display = surfaceOverride ?? surface;
    if (surface.isEmpty) {
      return LookupResult(
          surface: display, lemma: display, entry: null, via: 'miss');
    }
    final own = data.ownLemma[surface];
    if (own != null && data.dict.containsKey(own)) {
      return LookupResult(
          surface: display,
          lemma: own,
          entry: data.dict[own],
          via: 'own-lemma');
    }
    if (data.dict.containsKey(surface)) {
      return LookupResult(
          surface: display,
          lemma: surface,
          entry: data.dict[surface],
          via: 'direct');
    }
    final idx = data.lemmaIndex[surface];
    if (idx != null && data.dict.containsKey(idx)) {
      return LookupResult(
          surface: display, lemma: idx, entry: data.dict[idx], via: 'index');
    }
    for (final cand in _ruleCandidates(surface)) {
      if (data.dict.containsKey(cand)) {
        return LookupResult(
            surface: display,
            lemma: cand,
            entry: data.dict[cand],
            via: 'rule');
      }
    }
    return LookupResult(
        surface: display, lemma: display, entry: null, via: 'miss');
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

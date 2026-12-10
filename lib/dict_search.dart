import 'models.dart';
import 'phrases.dart';

/// 词典搜索（M5 阶段 D）：查词从「点词/输全词」升级为可搜索。
///
/// 英文匹配分档，档位之间不混排（精确的永远在前面）：
/// 1. 前缀匹配：词以查询开头（短词优先、同长按字母序）；其中与查询
///    完全相等的词本身天然排在最前（前缀里它最短）；
/// 2. 词形命中（M23）：查询等于某词的变形（过去式/复数/分词等，
///    数据来自词条 forms）时，该原形词紧随其后——输 abandoned
///    也能直达 abandon，不再只靠搜索栏外的原形还原兜底；
/// 3. 包含匹配：词中间包含查询（匹配位置靠前优先）；
/// 4. 拼写纠错：编辑距离 ≤2（仅查询长度 ≥3 时启用；距离小优先）——
///    打错一个字母（abanden）也能找到 abandon。
///
/// 中文反查（M23 重做）：旧版是整段译文子串包含 + 按命中位置排，
/// 「放弃」会把所有译文里带这俩字的词一视同仁地捞出来，真正对等的
/// 词沉底。新版先把译文拆成义项（去词性标记、按 ；，、 切开），
/// 按「义项全等 > 义项贴合 > 义项包含 > 整段包含」分档，档内先看
/// 是不是主义项（义项序号小优先）、再看贴合度（义项比查询长出
/// 多少，越短越贴）。另有短语搜索 [searchPhrases] 与 AI 找词兜底。
///
/// M11 起词典扩到三层共 3.4 万多条：每一档内部再按 tier 稳定分区，
/// 考研词（ky）排在非考研词（ext/prop）前面，档与档之间仍不混排。
///
/// 全部纯函数、同步执行：全表扫一遍是毫秒级
/// （编辑距离只对长度接近的词算，见 [searchDict] 里的剪枝）。

/// 标准 Levenshtein 编辑距离（插入/删除/替换各记 1）。
/// 两行滚动数组，O(min) 额外内存。
int editDistance(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  var curr = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    curr[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
      var best = prev[j] + 1; // 删除
      final ins = curr[j - 1] + 1; // 插入
      if (ins < best) best = ins;
      final sub = prev[j - 1] + cost; // 替换/相同
      if (sub < best) best = sub;
      curr[j] = best;
    }
    final tmp = prev;
    prev = curr;
    curr = tmp;
  }
  return prev[b.length];
}

bool _hasCjk(String s) => s.contains(RegExp(r'[\u4e00-\u9fff]'));

/// 纯函数：把 [text] 按与 [query] 的命中切成 (片段, 是否命中) 段，
/// 供搜索候选把命中的子串高亮（M8）。大小写不敏感、全部命中都切；
/// 查询为空或没命中时返回整段一段、命中标记为 false。
/// 英文查询切单词本身、中文查询切译文，逻辑是同一套子串切分。
List<(String, bool)> splitByMatch(String text, String query) {
  final q = query.trim();
  if (q.isEmpty || text.isEmpty) return [(text, false)];
  final lower = text.toLowerCase();
  final needle = q.toLowerCase();
  final out = <(String, bool)>[];
  var from = 0;
  while (true) {
    final at = lower.indexOf(needle, from);
    if (at < 0) break;
    if (at > from) out.add((text.substring(from, at), false));
    out.add((text.substring(at, at + needle.length), true));
    from = at + needle.length;
  }
  if (out.isEmpty) return [(text, false)];
  if (from < text.length) out.add((text.substring(from), false));
  return out;
}

/// 稳定分区：考研词（tier 'ky'）整体提到前面，其余保持原有相对顺序
/// （M11：搜索覆盖三层词典后，同一档内考研词优先展示）。
List<DictEntry> _kyFirst(List<DictEntry> list) {
  if (!list.any((e) => !e.isKy)) return list;
  return [
    ...list.where((e) => e.isKy),
    ...list.where((e) => !e.isKy),
  ];
}

/// 在 [entries] 里按查询搜词，返回至多 [limit] 条（顺序即推荐顺序）。
/// 英文查询大小写不敏感、自动去首尾空白；含中文字符走中文反查。
List<DictEntry> searchDict(
  Iterable<DictEntry> entries,
  String query, {
  int limit = 8,
}) {
  final q = query.trim();
  if (q.isEmpty) return const [];
  if (_hasCjk(q)) return _searchByChinese(entries, q, limit);

  final needle = q.toLowerCase();
  final prefix = <DictEntry>[];
  final formHits = <DictEntry>[];
  final contains = <DictEntry>[];
  final fuzzy = <(int, DictEntry)>[]; // (距离, 词条)
  for (final e in entries) {
    final w = e.word.toLowerCase();
    if (w.startsWith(needle)) {
      prefix.add(e);
    } else if (e.forms.values.any((f) => f
        .toLowerCase()
        .split(RegExp(r'[/\s]+'))
        .contains(needle))) {
      // 词形命中：查询正是这个词的某种变形（abandoned → abandon）。
      formHits.add(e);
    } else if (w.contains(needle)) {
      contains.add(e);
    } else if (needle.length >= 3 &&
        (w.length - needle.length).abs() <= 2) {
      // 编辑距离剪枝：长度差超过 2 的词距离必然 >2，不必算。
      final d = editDistance(w, needle);
      if (d >= 1 && d <= 2) fuzzy.add((d, e));
    }
  }
  prefix.sort((a, b) {
    final byLen = a.word.length.compareTo(b.word.length);
    return byLen != 0 ? byLen : a.word.compareTo(b.word);
  });
  contains.sort((a, b) {
    final byPos = a.word
        .toLowerCase()
        .indexOf(needle)
        .compareTo(b.word.toLowerCase().indexOf(needle));
    return byPos != 0 ? byPos : a.word.compareTo(b.word);
  });
  formHits.sort((a, b) {
    final byLen = a.word.length.compareTo(b.word.length);
    return byLen != 0 ? byLen : a.word.compareTo(b.word);
  });
  fuzzy.sort((a, b) {
    final byDist = a.$1.compareTo(b.$1);
    return byDist != 0 ? byDist : a.$2.word.compareTo(b.$2.word);
  });
  return [
    ..._kyFirst(prefix),
    ..._kyFirst(formHits),
    ..._kyFirst(contains),
    ..._kyFirst(fuzzy.map((f) => f.$2).toList()),
  ].take(limit).toList();
}

/// 把 ECDICT 风格的译文拆成干净的中文义项（M23，纯函数）。
///
/// 译文长这样：「n. 苹果；水果\nvt. 放弃，抛弃；遗弃」——先按行、
/// 再按 ；; 切段，去掉段首的词性标记（n. / vt. / adj. …），最后按
/// ，、/ 把并列的近义说法拆开。拆义项是中文反查打分的地基：只有
/// 拆开后，「某个义项恰好等于查询」这种强信号才看得见。
List<String> glossSenses(String translation) {
  final out = <String>[];
  for (final line in translation.split('\n')) {
    for (final seg in line.split(RegExp(r'[；;]'))) {
      var s = seg.trim();
      s = s.replaceFirst(RegExp(r'^[a-zA-Z]{1,5}\.\s*'), '');
      for (final sub in s.split(RegExp(r'[，、/]'))) {
        final t = sub.trim();
        if (t.isNotEmpty) out.add(t);
      }
    }
  }
  return out;
}

/// 中文反查（M23 重做）：按义项打分，不再整段子串一锅烩。
///
/// 分档（档间不混排）：0 义项与查询全等（这就是要找的对等词）；
/// 1 义项贴合（义项以查询开头，或查询以义项开头——如查询「放弃了」
/// 命中义项「放弃」）；2 义项包含查询（义项越短越贴合）；3 只有整段
/// 译文包含查询（跨义项的弱命中，兜底）。档内排序：主义项优先
/// （义项序号小）、贴合度高优先（义项比查询长出的字数少）、
/// 词短优先；每档内考研词整体在前（[_kyFirst]）。
List<DictEntry> _searchByChinese(
  Iterable<DictEntry> entries,
  String q,
  int limit,
) {
  final query = q.replaceAll(RegExp(r'[\s，。、；：·…—]'), '');
  if (query.isEmpty) return const [];
  // (档, 义项序号, 长出字数, 词条)
  final hits = <(int, int, int, DictEntry)>[];
  for (final e in entries) {
    var bestTier = 99;
    var bestIdx = 0;
    var bestSurplus = 0;
    final senses = glossSenses(e.translation);
    for (var i = 0; i < senses.length; i++) {
      final s = senses[i];
      int? tier;
      var surplus = 0;
      if (s == query) {
        tier = 0;
      } else if (s.startsWith(query)) {
        tier = 1;
        surplus = s.length - query.length;
      } else if (query.startsWith(s) && s.length >= 2) {
        tier = 1;
        surplus = query.length - s.length;
      } else if (s.contains(query)) {
        tier = 2;
        surplus = s.length - query.length;
      }
      if (tier != null && tier < bestTier) {
        bestTier = tier;
        bestIdx = i;
        bestSurplus = surplus;
      }
    }
    if (bestTier == 99 && e.translation.contains(query)) {
      bestTier = 3;
      bestIdx = 1 << 30;
      bestSurplus = e.translation.length;
    }
    if (bestTier != 99) hits.add((bestTier, bestIdx, bestSurplus, e));
  }
  final out = <DictEntry>[];
  for (var tier = 0; tier <= 3; tier++) {
    final inTier = hits.where((h) => h.$1 == tier).toList();
    inTier.sort((a, b) {
      final byIdx = a.$2.compareTo(b.$2);
      if (byIdx != 0) return byIdx;
      final bySurplus = a.$3.compareTo(b.$3);
      if (bySurplus != 0) return bySurplus;
      final byLen = a.$4.word.length.compareTo(b.$4.word.length);
      return byLen != 0 ? byLen : a.$4.word.compareTo(b.$4.word);
    });
    out.addAll(_kyFirst(inTier.map((h) => h.$4).toList()));
  }
  return out.take(limit).toList();
}

/// 短语搜索（M23 新增）：在短语表里按查询找短语，与单词搜索并列展示。
///
/// 英文多词查询：短语全等 > 短语以查询开头 > 短语包含查询（连续）
/// > 组成词全包含（词序不限）；英文单词查询：组成词含该词的短语，
/// 以该词开头的短语优先、短语越短越优先。中文查询：短语的中文义
/// 按义项全等 > 包含打分（短语的 zh 同样先拆义项）。
/// 查询里的连字符按空格处理（短语表里两种写法都有）。
List<PhraseEntry> searchPhrases(
  Map<String, PhraseEntry> table,
  String query, {
  int limit = 6,
}) {
  final raw = query.trim();
  if (raw.isEmpty || table.isEmpty) return const [];

  if (_hasCjk(raw)) {
    final q = raw.replaceAll(RegExp(r'[\s，。、；：·…—]'), '');
    if (q.isEmpty) return const [];
    final hits = <(int, int, PhraseEntry)>[]; // (档, 长出字数, 短语)
    for (final e in table.values) {
      var tier = 99;
      var surplus = 0;
      for (final s in glossSenses(e.zh)) {
        if (s == q) {
          tier = 0;
          surplus = 0;
          break;
        }
        if (s.contains(q) && tier > 1) {
          tier = 1;
          surplus = s.length - q.length;
        }
      }
      if (tier == 99 && e.zh.contains(q)) tier = 2;
      if (tier != 99) hits.add((tier, surplus, e));
    }
    hits.sort((a, b) {
      final byTier = a.$1.compareTo(b.$1);
      if (byTier != 0) return byTier;
      final bySurplus = a.$2.compareTo(b.$2);
      return bySurplus != 0
          ? bySurplus
          : a.$3.phrase.compareTo(b.$3.phrase);
    });
    return hits.take(limit).map((h) => h.$3).toList();
  }

  final q = raw.toLowerCase().replaceAll('-', ' ').replaceAll(RegExp(r'\s+'), ' ');
  final qWords = q.split(' ').where((w) => w.isNotEmpty).toList();
  if (qWords.isEmpty) return const [];

  if (qWords.length >= 2) {
    final hits = <(int, PhraseEntry)>[];
    for (final e in table.values) {
      final p = e.phrase.toLowerCase().replaceAll('-', ' ');
      int? tier;
      if (p == q) {
        tier = 0;
      } else if (p.startsWith(q)) {
        tier = 1;
      } else if (p.contains(q)) {
        tier = 2;
      } else if (qWords.every((w) => e.words.contains(w))) {
        tier = 3;
      }
      if (tier != null) hits.add((tier, e));
    }
    hits.sort((a, b) {
      final byTier = a.$1.compareTo(b.$1);
      if (byTier != 0) return byTier;
      final byWords = a.$2.words.length.compareTo(b.$2.words.length);
      return byWords != 0 ? byWords : a.$2.phrase.compareTo(b.$2.phrase);
    });
    return hits.take(limit).map((h) => h.$2).toList();
  }

  final word = qWords.single;
  final hits = table.values.where((e) => e.words.contains(word)).toList();
  hits.sort((a, b) {
    final aFirst = a.words.first == word ? 0 : 1;
    final bFirst = b.words.first == word ? 0 : 1;
    if (aFirst != bFirst) return aFirst.compareTo(bFirst);
    final byWords = a.words.length.compareTo(b.words.length);
    return byWords != 0 ? byWords : a.phrase.compareTo(b.phrase);
  });
  return hits.take(limit).toList();
}

final _similarCache = <String, List<String>>{};

/// 形近词：与 [word] 编辑距离 1–2 的词（排除自身），距离小优先、
/// 同距离按字母序。结果按词缓存——词表不变，算过一次就复用
/// （详情页每次打开都算全表太浪费）。
List<String> similarWords(
  String word,
  Iterable<String> allWords, {
  int limit = 6,
}) {
  final key = word.toLowerCase();
  final cached = _similarCache[key];
  if (cached != null) return cached;
  final scored = <(int, String)>[];
  for (final w in allWords) {
    final lw = w.toLowerCase();
    if (lw == key) continue;
    if ((lw.length - key.length).abs() > 2) continue;
    final d = editDistance(lw, key);
    if (d >= 1 && d <= 2) scored.add((d, w));
  }
  scored.sort((a, b) {
    final byDist = a.$1.compareTo(b.$1);
    return byDist != 0 ? byDist : a.$2.compareTo(b.$2);
  });
  final result = scored.take(limit).map((s) => s.$2).toList();
  _similarCache[key] = result;
  return result;
}

/// 有道词典发音 URL：type=2 美音、type=1 英音（M5 阶段 D 发音来源；
/// 播放在原生侧 MediaPlayer，见 MainActivity 的 playUrl）。
String dictVoiceUrl(String word, {required bool american}) =>
    'https://dict.youdao.com/dictvoice?audio=${Uri.encodeComponent(word)}'
    '&type=${american ? 2 : 1}';

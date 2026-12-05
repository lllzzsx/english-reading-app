import 'models.dart';

/// 词典搜索（M5 阶段 D）：查词从「点词/输全词」升级为可搜索。
///
/// 匹配分四档，档位之间不混排（精确的永远在前面）：
/// 1. 前缀匹配：词以查询开头（短词优先、同长按字母序）；
/// 2. 包含匹配：词中间包含查询（匹配位置靠前优先）；
/// 3. 拼写纠错：编辑距离 ≤2（仅查询长度 ≥3 时启用；距离小优先）——
///    打错一个字母（abanden）也能找到 abandon；
/// 4. 查询含中文时走中文反查：译文包含查询（考研词典的译文是中文，
///    「放弃」→ abandon），按译文中命中位置靠前、同位置按词长排。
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
  final contains = <DictEntry>[];
  final fuzzy = <(int, DictEntry)>[]; // (距离, 词条)
  for (final e in entries) {
    final w = e.word.toLowerCase();
    if (w.startsWith(needle)) {
      prefix.add(e);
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
  fuzzy.sort((a, b) {
    final byDist = a.$1.compareTo(b.$1);
    return byDist != 0 ? byDist : a.$2.word.compareTo(b.$2.word);
  });
  return [
    ..._kyFirst(prefix),
    ..._kyFirst(contains),
    ..._kyFirst(fuzzy.map((f) => f.$2).toList()),
  ].take(limit).toList();
}

/// 中文反查：译文里包含查询中文的词条，命中位置越靠前越优先。
List<DictEntry> _searchByChinese(
  Iterable<DictEntry> entries,
  String q,
  int limit,
) {
  final hits = <(int, DictEntry)>[]; // (命中位置, 词条)
  for (final e in entries) {
    final pos = e.translation.indexOf(q);
    if (pos >= 0) hits.add((pos, e));
  }
  hits.sort((a, b) {
    final byPos = a.$1.compareTo(b.$1);
    if (byPos != 0) return byPos;
    final byLen = a.$2.word.length.compareTo(b.$2.word.length);
    return byLen != 0 ? byLen : a.$2.word.compareTo(b.$2.word);
  });
  return _kyFirst(hits.map((h) => h.$2).toList()).take(limit).toList();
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

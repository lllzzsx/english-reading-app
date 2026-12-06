/// 短语/搭配（M15）：阅读里整段点查 + 单词页/词卡的「常用短语」栏。
///
/// 数据来自 assets/phrases.json（geminiNero 生成、Muse 抽查合并）：
/// 顶层 {"phrases": {"take into account": "考虑到", ...}}，键是短语的
/// **原形小写形**（动词原形、名词单数，空格分隔；连字符短语保留连字符
/// 如 "winnipeg-based" 这类不在表里，走词卡的连字符拆分兜底）。
///
/// 阅读匹配走**原形序列最长匹配**：正文每个词先经查词服务还原成原形
/// （took → take、is → be），再与表里的短语原形序列比对，最长优先、
/// 不重叠。这样时态/单复数变形都能命中同一条短语。
library;

/// 一条短语：[phrase] 是原形小写形，[zh] 是中文义。
class PhraseEntry {
  final String phrase;
  final String zh;

  const PhraseEntry({required this.phrase, required this.zh});

  /// 组成单词（按空格/连字符切，连字符短语也拆得开）。
  List<String> get words => phrase
      .split(RegExp(r'[\s-]+'))
      .where((w) => w.isNotEmpty)
      .toList();
}

/// 解析 phrases.json 的内容（纯函数，可测）。格式不对时返回空表，
/// 不抛——短语数据是增益项，坏数据不能拖垮词典加载。
Map<String, PhraseEntry> parsePhrasesJson(Object? raw) {
  final out = <String, PhraseEntry>{};
  if (raw is! Map) return out;
  final table = raw['phrases'];
  if (table is! Map) return out;
  table.forEach((k, v) {
    final phrase = k.toString().trim().toLowerCase();
    final zh = v?.toString().trim() ?? '';
    if (phrase.isEmpty || zh.isEmpty) return;
    out[phrase] = PhraseEntry(phrase: phrase, zh: zh);
  });
  return out;
}

/// 把短语表按「组成词的原形」建索引：单词页/词卡查「这个词的常用
/// 短语」时用。短语里的每个词都挂一份（短语必含目标词原形，见数据
/// 规范；其余组成词挂上也无妨，查到的是真含该词的短语）。
Map<String, List<PhraseEntry>> indexPhrasesByWord(
    Map<String, PhraseEntry> table) {
  final out = <String, List<PhraseEntry>>{};
  for (final e in table.values) {
    for (final w in e.words) {
      out.putIfAbsent(w, () => []).add(e);
    }
  }
  for (final list in out.values) {
    list.sort((a, b) => a.phrase.compareTo(b.phrase));
  }
  return out;
}

/// 一处命中：单词序号 [start]..[end]（含两端，与阅读页的词序号口径
/// 一致）对应短语 [entry]。
class PhraseSpan {
  final int start;
  final int end;
  final PhraseEntry entry;

  const PhraseSpan(
      {required this.start, required this.end, required this.entry});

  bool contains(int ordinal) => ordinal >= start && ordinal <= end;
}

/// 短语匹配索引（M16）：按首词分组、组内按词数降序的表。
/// M15 时每次匹配都现建这张 1 万条的索引，阅读页一重建就全段重算，
/// 是页面变卡的主因；现在全 App 只建一次、复用。
class PhraseIndex {
  final Map<String, List<(PhraseEntry, List<String>)>> byFirst;
  const PhraseIndex(this.byFirst);

  bool get isEmpty => byFirst.isEmpty;
}

/// 从短语表建索引（纯函数）。含连字符的短语不入序列索引：正文里它
/// 是一个 token（如 winnipeg-based），不会以多个词的形式出现，按
/// 空格序列匹配只会误报；这类短语走词卡的连字符拆分兜底。单词页的
/// 「含某词的短语」索引用 indexPhrasesByWord，与这里无关。
PhraseIndex buildPhraseIndex(Map<String, PhraseEntry> table) {
  final byFirst = <String, List<(PhraseEntry, List<String>)>>{};
  for (final e in table.values) {
    if (e.phrase.contains('-')) continue;
    final ws = e.words;
    if (ws.length < 2) continue;
    byFirst.putIfAbsent(ws.first, () => []).add((e, ws));
  }
  for (final list in byFirst.values) {
    list.sort((a, b) => b.$2.length.compareTo(a.$2.length));
  }
  return PhraseIndex(byFirst);
}

/// 用预建索引在一原形序列里找短语命中（纯函数，可测）：从每个位置
/// 起只试首词对得上的短语、长优先，命中即占下整段并跳过（不重叠）。
List<PhraseSpan> matchPhraseSpansWithIndex(
    List<String> lemmas, PhraseIndex index) {
  if (lemmas.isEmpty || index.isEmpty) return const [];
  final spans = <PhraseSpan>[];
  var i = 0;
  while (i < lemmas.length) {
    final cands = index.byFirst[lemmas[i]];
    var hit = false;
    if (cands != null) {
      for (final (entry, ws) in cands) {
        final n = ws.length;
        if (i + n > lemmas.length) continue;
        var ok = true;
        for (var j = 1; j < n; j++) {
          if (lemmas[i + j] != ws[j]) {
            ok = false;
            break;
          }
        }
        if (ok) {
          spans.add(PhraseSpan(start: i, end: i + n - 1, entry: entry));
          i += n;
          hit = true;
          break;
        }
      }
    }
    if (!hit) i++;
  }
  return spans;
}

/// 在一段正文的原形序列里找短语命中（纯函数，可测）。每次现建索引，
/// 只适合单测/一次性调用；阅读页热路径走 [matchPhraseSpansWithIndex]。
List<PhraseSpan> matchPhraseSpans(
    List<String> lemmas, Map<String, PhraseEntry> table) {
  if (lemmas.isEmpty || table.isEmpty) return const [];
  return matchPhraseSpansWithIndex(lemmas, buildPhraseIndex(table));
}

/// 连字符复合词的组成（纯函数）：winnipeg-based → [winnipeg, based]。
/// 不是连字符词时返回空表。词卡未收录分支用它展示组成单词。
List<String> hyphenParts(String word) {
  if (!word.contains('-')) return const [];
  return word
      .split('-')
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty)
      .toList();
}

/// 包含某单词序号的短语命中（没有返回 null）；阅读页逐词查用。
PhraseSpan? phraseSpanAt(List<PhraseSpan> spans, int ordinal) {
  for (final s in spans) {
    if (s.contains(ordinal)) return s;
  }
  return null;
}

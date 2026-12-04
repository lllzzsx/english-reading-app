import 'sentence.dart';

/// 朗读模式的纯逻辑（M10）：把整篇文章的段落切成「词索引」——
/// 每个词带它在本段内的字符起止偏移，全文再按字符数累计，
/// 供词级高亮（onRangeStart 的字符范围 → 词）、进度滑条
/// （字符偏移 ↔ 全文比例）、双击跳转（词 → 起读位置）共用同一套口径。
///
/// TTS 不能真 seek：跳转 = 停掉当前句、从目标词所在的字符偏移处
/// 截取本段后半段重新起读。原生回传的字符范围是相对「本次朗读
/// 文本」的，所以起读偏移要随 utterance 一起记下来再相加。

/// 一个词在朗读索引里的位置。
class ListenWord {
  /// 段序号（0 起）。
  final int para;

  /// 段内单词序号（与 sentence.dart 的单词序号口径一致）。
  final int ordinal;

  /// 在本段原文里的字符起止偏移（[start, end)）。
  final int start;
  final int end;

  const ListenWord({
    required this.para,
    required this.ordinal,
    required this.start,
    required this.end,
  });

  @override
  bool operator ==(Object other) =>
      other is ListenWord &&
      other.para == para &&
      other.ordinal == ordinal &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(para, ordinal, start, end);

  @override
  String toString() => 'ListenWord(p$para w$ordinal $start..$end)';
}

/// 整篇文章的朗读索引：按段分组的词表 + 每段的字符长度。
class ListenIndex {
  /// words[para] = 该段的词（按出现顺序）。
  final List<List<ListenWord>> words;

  /// 每段原文的字符长度（算全文累计偏移用）。
  final List<int> paraLengths;

  const ListenIndex({required this.words, required this.paraLengths});

  int get paraCount => words.length;

  /// 全文总字符数（段与段之间的分隔不计，与「按段朗读」的口径一致：
  /// 进度 = 已读字符 / 全文字符，段界不产生额外字符）。
  int get totalChars => paraLengths.fold(0, (a, b) => a + b);

  int get totalWords => words.fold(0, (a, l) => a + l.length);

  /// 第 [para] 段开始之前累计的字符数。
  int charsBeforePara(int para) {
    var sum = 0;
    for (var i = 0; i < para && i < paraLengths.length; i++) {
      sum += paraLengths[i];
    }
    return sum;
  }

  /// 某个词的全局字符偏移（它在本段的起始 + 段前累计）。
  int globalCharOf(ListenWord w) => charsBeforePara(w.para) + w.start;

  /// 全局进度比例（0.0–1.0）：读到 [para] 段内 [charInPara] 处。
  double progressAt(int para, int charInPara) {
    final total = totalChars;
    if (total <= 0) return 0;
    final g = charsBeforePara(para) + charInPara.clamp(0, paraLengths[para]);
    return (g / total).clamp(0.0, 1.0);
  }

  /// 按全局进度比例反查落点（滑条拖动用）：返回 (段序号, 段内词)——
  /// 落在段中间时取该字符处/之后的第一个词；比例越界夹紧。
  (int, ListenWord?) wordAtProgress(double ratio) {
    if (totalWords == 0) return (0, null);
    final target = (ratio.clamp(0.0, 1.0) * totalChars).floor();
    var acc = 0;
    for (var p = 0; p < words.length; p++) {
      final end = acc + paraLengths[p];
      if (target < end || p == words.length - 1) {
        final inPara = target - acc;
        final ws = words[p];
        for (final w in ws) {
          if (w.end > inPara) return (p, w);
        }
        return (p, ws.isEmpty ? null : ws.last);
      }
      acc = end;
    }
    return (words.length - 1, words.last.isEmpty ? null : words.last.last);
  }

  /// 段内字符偏移 → 单词序号（复用 sentence.dart 的口径：
  /// 落在词上取该词，落在空隙取最近的词）。段内无词返回 -1。
  int wordOrdinalAt(int para, int charOffset) {
    if (para < 0 || para >= words.length) return -1;
    final ws = words[para];
    if (ws.isEmpty) return -1;
    // ListenWord 已按顺序排好，直接线性找（段内词数有限）。
    ListenWord? prev;
    for (final w in ws) {
      if (charOffset < w.start) {
        if (prev == null) return w.ordinal;
        final dPrev = charOffset - prev.end;
        final dNext = w.start - charOffset;
        return dNext < dPrev ? w.ordinal : prev.ordinal;
      }
      if (charOffset < w.end) return w.ordinal;
      prev = w;
    }
    return ws.last.ordinal;
  }

  /// 按 (段, 单词序号) 取词；越界返回 null。
  ListenWord? wordAt(int para, int ordinal) {
    if (para < 0 || para >= words.length) return null;
    final ws = words[para];
    if (ordinal < 0 || ordinal >= ws.length) return null;
    return ws[ordinal];
  }
}

/// 建索引：逐段 tokenize，单词 token 记字符起止。
ListenIndex buildListenIndex(List<String> paragraphs) {
  final allWords = <List<ListenWord>>[];
  final lengths = <int>[];
  for (var p = 0; p < paragraphs.length; p++) {
    final text = paragraphs[p];
    lengths.add(text.length);
    final tokens = tokenizeParagraph(text);
    final ordinals = wordOrdinalsOf(tokens);
    final ws = <ListenWord>[];
    var pos = 0;
    for (var i = 0; i < tokens.length; i++) {
      final start = pos;
      pos += tokens[i].length;
      final ord = ordinals[i];
      if (ord >= 0) {
        ws.add(ListenWord(para: p, ordinal: ord, start: start, end: pos));
      }
    }
    allWords.add(ws);
  }
  return ListenIndex(words: allWords, paraLengths: lengths);
}

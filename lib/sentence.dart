import 'models.dart';

/// 选句 / 句子分析 / 搜索 / 导出的纯逻辑（全部可单测，不依赖 UI 与存储）。
///
/// 词级口径：段落先按 [tokenizeParagraph] 切成 token（单词与空白/标点交替），
/// 「第几个词」一律指**单词序号**（只数单词 token，从 0 起），标点空白不计数。
/// 选句范围、收藏记录里的起止位置、跳回高亮都用这个口径，全 App 一致。

/// 单词字符集（M13 扩）：ASCII 字母 + 拉丁重音字母（Latin-1 补充
/// U+00C0–U+00FF 去掉乘号/除号、Latin Extended-A U+0100–U+017F，
/// 即 é è ü ñ ç 等）+ 组合附加符（U+0300–U+036F，兼容 é 的分解
/// 写法 e + ́）。Pokémon 这类词整体成词，不再被 é 从中间切断；
/// 缩约 's、连字符、数字的处理与旧版一致（数字仍是分隔 token，
/// 数字可点是 M14 的事）。
const wordLettersClass =
    'A-Za-z\\u00C0-\\u00D6\\u00D8-\\u00F6\\u00F8-\\u00FF\\u0100-\\u017F'
    '\\u0300-\\u036F';
final _tokenRe = RegExp(
    "[$wordLettersClass]+(?:['’-][$wordLettersClass]+)*"
    // 数字 token（M14）：千分位 → 序数 → 普通整数/小数/百分数，
    // 次序不能换（普通形会先咬掉序数的前半截）。畸形写法（如
    // 12,34）兜底：整数部分仍成 token，逗号后进分隔段。
    r"|\d{1,3}(?:,\d{3})+(?:\.\d+)?%?"
    r"|\d+(?:[sS][tT]|[nN][dD]|[rR][dD]|[tT][hH])"
    r"|\d+(?:\.\d+)?%?"
    // 分隔段排除数字：否则空格起头会把后面的数字整段吞成
    // 「不可点」区域（M14 首跑实测 ' 1,000 ' 成了一个 token）。
    "|[^$wordLettersClass\\d]+");
final _wordRe = RegExp('^[$wordLettersClass]');

/// 数字 token 的完整形态（与分词正则的数字分支同口径）：整数、
/// 千分位逗号、小数、百分数、序数后缀。
final _numberTokenRe = RegExp(
    r'^(?:\d{1,3}(?:,\d{3})+(?:\.\d+)?%?|\d+(?:\.\d+)?%?|\d+(?:st|nd|rd|th))$',
    caseSensitive: false);

/// 是否数字 token（M14）：数字与字母词一样可点、可选（见
/// wordOrdinalsOf），点中走数字卡而非词典。
bool isNumberToken(String tok) => _numberTokenRe.hasMatch(tok);

/// 把段落切成 token 列表（与阅读页渲染用的切法完全一致）。
List<String> tokenizeParagraph(String text) =>
    _tokenRe.allMatches(text).map((m) => m.group(0)!).toList();

/// 是不是单词 token（空白、标点不是）。
bool isWordToken(String tok) => _wordRe.hasMatch(tok);

/// 每个 token 对应的单词序号；非单词 token 为 -1。
/// 数字 token（M14）与字母词同等计序号——点词、选句、朗读索引
/// 共用这一个序号空间，数字因此也可点可选。注意：含数字的段落
/// 序号口径自 M14 起变化，此前存的句子收藏范围在含数字段落里
/// 可能偏移（无数字段落不受影响）。
List<int> wordOrdinalsOf(List<String> tokens) {
  final out = <int>[];
  var w = 0;
  for (final t in tokens) {
    if (isWordToken(t) || isNumberToken(t)) {
      out.add(w++);
    } else {
      out.add(-1);
    }
  }
  return out;
}

/// 词级选区：[start] 与 [end] 都是单词序号，保证 start <= end。
class WordRange {
  final int start;
  final int end;
  const WordRange(this.start, this.end);

  /// 以长按的词为锚点、另一个词为另一端，自动排正方向。
  factory WordRange.fromAnchor(int anchor, int other) =>
      other >= anchor ? WordRange(anchor, other) : WordRange(other, anchor);

  bool contains(int wordOrdinal) => wordOrdinal >= start && wordOrdinal <= end;

  int get length => end - start + 1;

  @override
  bool operator ==(Object other) =>
      other is WordRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'WordRange($start, $end)';
}

/// 纯函数：每个 token 在原文里的字符跨度（token 顺序拼接即原文，
/// 逐个累加长度即可），与 [tokenizeParagraph] 配套。
List<(int, int)> tokenCharSpans(List<String> tokens) {
  final spans = <(int, int)>[];
  var pos = 0;
  for (final tok in tokens) {
    spans.add((pos, pos + tok.length));
    pos += tok.length;
  }
  return spans;
}

/// 纯函数：词序号范围 -> 字符范围（选句/跳回高亮的「整片连续覆盖」
/// 用，M18）：从起始词首字符到结束词尾字符，两端紧贴的纯标点
/// token（句号、引号、括号这类句子的「衣服」）一并纳入，空白
/// token 止步——这样高亮从头到尾是一整片，词间空格也在覆盖内，
/// 不再是一个词一个方块、中间漏缝。范围内没有词时返回 null。
(int, int)? wordRangeToCharRange(
  List<String> tokens,
  List<int> ordinals,
  WordRange range,
) {
  final spans = tokenCharSpans(tokens);
  int? start;
  var end = -1;
  for (var i = 0; i < tokens.length; i++) {
    final ord = ordinals[i];
    if (ord >= 0 && range.contains(ord)) {
      start ??= spans[i].$1;
      end = spans[i].$2;
    }
  }
  if (start == null) return null;
  // 分隔 token 是「标点+空白」的整段（如 '. '、' "'),吞的时候要
  // 切在标点那一截上：向后取 token 开头的非空白段，向前取结尾的
  // 非空白段，空白部分不外扩（免得高亮糊到下一句的地盘）。
  var s = start;
  var first = -1;
  for (var i = 0; i < tokens.length; i++) {
    if (spans[i].$1 == start) {
      first = i;
      break;
    }
  }
  if (first > 0 && ordinals[first - 1] < 0) {
    final prev = tokens[first - 1];
    final suffix = RegExp(r'\S+$').firstMatch(prev);
    if (suffix != null) s = spans[first - 1].$2 - suffix.group(0)!.length;
  }
  var e = end;
  var last = -1;
  for (var i = 0; i < tokens.length; i++) {
    if (spans[i].$2 == end) last = i;
  }
  if (last >= 0 && last + 1 < tokens.length && ordinals[last + 1] < 0) {
    final next = tokens[last + 1];
    final prefix = RegExp(r'^\S+').firstMatch(next);
    if (prefix != null) e = spans[last + 1].$1 + prefix.group(0)!.length;
  }
  return (s, e);
}
/// 最后一个字符，中间的标点/空白原样保留；两端紧贴词的标点（句末的句号、
/// 包裹的引号/括号）算这句的衣服，一起带上——收藏一句不能把句号丢了。
/// 范围越界时夹紧到有效词数；段落没有词时返回空串。
String extractSentenceText(String paragraph, WordRange range) {
  final tokens = tokenizeParagraph(paragraph);
  final ordinals = wordOrdinalsOf(tokens);
  final wordCount = ordinals.where((o) => o >= 0).length;
  if (wordCount == 0) return '';
  final s = range.start.clamp(0, wordCount - 1);
  final e = range.end.clamp(s, wordCount - 1);
  var startTok = ordinals.indexOf(s);
  var endTok = ordinals.indexOf(e);
  if (startTok < 0 || endTok < 0) return '';
  final ws = RegExp(r'\s');
  bool startsWithWs(String s) => s.isNotEmpty && ws.hasMatch(s[0]);
  bool endsWithWs(String s) => s.isNotEmpty && ws.hasMatch(s[s.length - 1]);
  // 向外扩一小步：相邻 token 不以空白开头/结尾 = 紧贴的标点，带上。
  while (startTok > 0 && !endsWithWs(tokens[startTok - 1])) {
    startTok--;
  }
  while (endTok < tokens.length - 1 && !startsWithWs(tokens[endTok + 1])) {
    endTok++;
  }
  return tokens.sublist(startTok, endTok + 1).join().trim();
}

/// 把段落内的字符偏移（渲染层命中测试给出）映射到单词序号：
/// 落在单词上取该词；落在标点/空白上取最近的词（同距取前一个）；
/// 越界夹紧。段落没有词返回 -1。
int wordOrdinalAtCharOffset(List<String> tokens, int charOffset) {
  final ordinals = wordOrdinalsOf(tokens);
  var pos = 0;
  int? lastWordEnd; // 上一个单词 token 的结束偏移与序号
  int? lastWordOrd;
  for (var i = 0; i < tokens.length; i++) {
    final start = pos;
    final end = pos + tokens[i].length;
    pos = end;
    if (ordinals[i] >= 0) {
      if (charOffset >= start && charOffset < end) return ordinals[i];
      if (charOffset < start) {
// 落在这个词之前的空隙：比较与前后词的距离。
        if (lastWordOrd == null) return ordinals[i];
        final dPrev = charOffset - (lastWordEnd ?? start);
        final dNext = start - charOffset;
        return dNext < dPrev ? ordinals[i] : lastWordOrd;
      }
      lastWordEnd = end;
      lastWordOrd = ordinals[i];
    }
  }
  return lastWordOrd ?? -1;
}

/// 某个词所在的整句范围（M15，纯函数）：AI 查词要把「本句」喂给
/// 引擎，先得知道点中的词在哪句话里。句子边界 = 紧跟在词后的
/// 句末标点 token（. ! ? ，可带收尾引号/括号）。小数点（如 3.5）
/// 在分词时是数字 token 的一部分、缩写（U.S.）会误切——前者天然
/// 安全，后者可接受（语境多给/少给半句不影响理解）。段里没有词
/// 或序号越界时返回整段范围。
WordRange sentenceRangeForWord(String paragraph, int wordOrdinal) {
  final tokens = tokenizeParagraph(paragraph);
  final ordinals = wordOrdinalsOf(tokens);
  final wordCount = ordinals.where((o) => o >= 0).length;
  if (wordCount == 0) return const WordRange(0, 0);
  final target = wordOrdinal.clamp(0, wordCount - 1);
  final ender = RegExp(r'''^[.!?]["'”’)\]]*$''');
  var start = 0;
  var end = wordCount - 1;
  var prevBoundary = -1; // 上一个句末词的序号
  for (var i = 0; i < tokens.length; i++) {
    final ord = ordinals[i];
    if (ord < 0) continue;
    // 本词之后紧贴的非空白 token 是句末标点 → 本词是一句的末词。
    var j = i + 1;
    var isEnd = false;
    while (j < tokens.length && ordinals[j] < 0) {
      final t = tokens[j].trim();
      if (t.isEmpty) {
        j++;
        continue;
      }
      isEnd = ender.hasMatch(t);
      break;
    }
    if (isEnd) {
      if (ord < target) prevBoundary = ord;
      if (ord >= target && end == wordCount - 1) end = ord;
    }
  }
  start = prevBoundary + 1;
  if (target < start) start = target;
  if (end < target) end = target;
  return WordRange(start, end);
}

/// 按词序号范围精确提取原文（M15）：与 [extractSentenceText] 的
/// 区别在结尾处理——分隔 token 会把句末标点与空格并成一段
/// （如 ". "），旧函数的「不以空白开头就带上」会因此多吞下一个
/// 词。本函数结尾只带紧贴的纯标点 token，短语原文与本句语境
/// 提取要求精确停在句末，用它。
String extractRangeText(String paragraph, WordRange range) {
  final tokens = tokenizeParagraph(paragraph);
  final ordinals = wordOrdinalsOf(tokens);
  final wordCount = ordinals.where((o) => o >= 0).length;
  if (wordCount == 0) return '';
  final s = range.start.clamp(0, wordCount - 1);
  final e = range.end.clamp(s, wordCount - 1);
  var startTok = ordinals.indexOf(s);
  var endTok = ordinals.indexOf(e);
  if (startTok < 0 || endTok < 0) return '';
  final punct = RegExp(r'''^[.!?,;:"'“”‘’()\[\]…—-]+$''');
  // 起点只带「贴着本词的开引号/括号」类标点；含句末标点的分隔段
  // （". " 之类）是上一句的尾巴，不能吞进来。
  final openPunct = RegExp(r'''^[:"'“‘(\[\{—-]+$''');
  while (startTok > 0) {
    final t = tokens[startTok - 1].trim();
    if (t.isEmpty || !openPunct.hasMatch(t)) break;
    startTok--;
  }
  while (endTok < tokens.length - 1) {
    final t = tokens[endTok + 1].trim();
    if (t.isEmpty || !punct.hasMatch(t)) break;
    endTok++;
  }
  return tokens.sublist(startTok, endTok + 1).join().trim();
}

/// 句子分析的缓存键：对句子原文做 FNV-1a 32 位哈希（实现简单、无依赖、
/// 跨运行稳定，不像 String.hashCode 那样只保证进程内一致）。
/// 同一句（文本相同）永远同一个键，改一个词就是另一条。
String sentenceAnalysisKey(String sentence) {
  var hash = 0x811c9dc5;
  for (final unit in sentence.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return 'sa_${hash.toRadixString(16).padLeft(8, '0')}';
}

/// 句子分析的系统提示词：要求模型按五个固定小标题输出，
/// [parseSentenceAnalysis] 按同一组标题拆块，两边必须同步改。
// 注意：标题用的全角方括号以 \u3010 / \u3011 转义写，避免字面字符
// 在某些编辑/传输环节丢失；运行时拼出的字符串与字面写法完全一致。
const _lb = '\u3010';
const _rb = '\u3011';

const sentenceAnalysisSystemPrompt = '你是一名考研英语一的长难句讲师。'
    '请分析用户给出的英文句子，严格按下面五个小标题分块输出，每个标题单独一行、原样照抄，不要加其他标题、不要加开场白和总结：\n'
    '$_lb中文翻译$_rb\n'
    '$_lb句子主干$_rb\n'
    '$_lb从句与修饰成分$_rb\n'
    '$_lb重点词汇$_rb\n'
    '$_lb语法点$_rb\n'
    '要求：句子主干只写主谓宾骨架；从句与修饰成分逐个点明类型和修饰对象；'
    '重点词汇挑对考研生最有价值的 3-6 个，给出文中义；语法点只讲这句真正用到的。';

const _analysisHeaders = ['中文翻译', '句子主干', '从句与修饰成分', '重点词汇', '语法点'];

/// 一次句子分析的结构化结果。模型没按标题输出时 [hasSections] 为 false，
/// 五块全空、原文整段放在 [raw] 里，界面整段展示，不假装拆好了。
class SentenceAnalysis {
  final String translation;
  final String trunk;
  final String clauses;
  final String vocab;
  final String grammar;

  /// 模型返回的原文（整段）。
  final String raw;

  /// 实际干活的引擎 id（deepseek / zhipu）；缓存里没记时为空。
  final String engineId;

  const SentenceAnalysis({
    this.translation = '',
    this.trunk = '',
    this.clauses = '',
    this.vocab = '',
    this.grammar = '',
    required this.raw,
    this.engineId = '',
  });

  bool get hasSections =>
      translation.isNotEmpty ||
      trunk.isNotEmpty ||
      clauses.isNotEmpty ||
      vocab.isNotEmpty ||
      grammar.isNotEmpty;

  SentenceAnalysis withEngine(String id) => SentenceAnalysis(
        translation: translation,
        trunk: trunk,
        clauses: clauses,
        vocab: vocab,
        grammar: grammar,
        raw: raw,
        engineId: id,
      );
}

/// 纯函数：把模型返回的分析文本按五个固定标题拆块。
/// 标题行写法容忍全角/半角括号与标题后跟冒号；一个标题都没认出来时
/// 返回 hasSections=false 的结果（raw 保留整段）。
SentenceAnalysis parseSentenceAnalysis(String raw, {String engineId = ''}) {
  final headerRe = RegExp('^\\s*[$_lb\\[]\\s*(' +
      _analysisHeaders.join('|') +
      ')\\s*[$_rb\\]]\\s*[:：]?\\s*\$');
  final sections = <String, List<String>>{};
  String? current;
  var found = false;
  for (final line in raw.split('\n')) {
    final m = headerRe.firstMatch(line);
    if (m != null) {
      current = m.group(1)!;
      sections.putIfAbsent(current, () => []);
      found = true;
    } else if (current != null) {
      sections[current]!.add(line);
    }
  }
  if (!found) return SentenceAnalysis(raw: raw, engineId: engineId);
  String take(String name) => (sections[name] ?? []).join('\n').trim();
  return SentenceAnalysis(
    translation: take('中文翻译'),
    trunk: take('句子主干'),
    clauses: take('从句与修饰成分'),
    vocab: take('重点词汇'),
    grammar: take('语法点'),
    raw: raw,
    engineId: engineId,
  );
}

/// 纯函数：文章库搜索——按标题或来源做不区分大小写的包含匹配；
/// 空查询返回全部（保持原顺序）。
List<Article> filterArticlesByQuery(List<Article> articles, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return List.of(articles);
  return articles
      .where((a) =>
          a.title.toLowerCase().contains(q) ||
          a.source.toLowerCase().contains(q))
      .toList();
}

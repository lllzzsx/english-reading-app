/// AI 未收录词查询（M15）：词典里没有的词/短语（如连字符复合词、
/// 生僻词），按需向双引擎问基本义 + 在当前句子里的语境义，结果缓存
/// 复用。与 word_ai.dart 的补全同构：固定小标题提示词 + 纯函数拆块 +
/// 缓存（缓存在 state/store，键 = 词的小写形，另存当时用的句子，
/// 句子对不上时语境义不算数、只认基本义）。
///
/// 内容明确标注「AI 生成」，不冒充词典数据。
library;

// 标题用的全角方括号以 \u3010 / \u3011 转义写，与 word_ai.dart 同因。
const _lb = '\u3010';
const _rb = '\u3011';

const wordMeaningSystemPrompt = '你是一名考研英语词汇讲师。'
    '用户会给你一个词典里没收录的英文单词或短语，可能附带它所在的英文句子。'
    '请严格按下面三个小标题分块输出，每个标题单独一行、原样照抄，不要加其他标题、不要加开场白和总结：\n'
    '$_lb音标词性$_rb\n'
    '$_lb基本义$_rb\n'
    '$_lb语境义$_rb\n'
    '要求：音标词性给国际音标和词性（如 n. / adj. / 短语），查不准就写「不详」，不要编造音标；'
    '基本义给这个词/短语最常用的中文意思，1-3 个，用「；」隔开；'
    '语境义结合给出的句子，说明它在这句话里的具体意思（一句中文）；'
    '没给句子时语境义写「无句子语境」。'
    '如果是连字符复合词，先按组成部分推断整体意思，并在基本义里注明是复合词。';

const _meaningHeaders = ['音标词性', '基本义', '语境义'];

/// 一次 AI 查词的结构化结果。模型没按标题输出时 [hasSections] 为
/// false，三块全空、原文整段放在 [raw] 里，界面整段展示。
class AiWordMeaning {
  final String phonPos;
  final String basic;
  final String contextual;

  /// 模型返回的原文（整段）。
  final String raw;

  /// 实际干活的引擎 id（deepseek / zhipu）；缓存里没记时为空。
  final String engineId;

  const AiWordMeaning({
    this.phonPos = '',
    this.basic = '',
    this.contextual = '',
    required this.raw,
    this.engineId = '',
  });

  bool get hasSections =>
      phonPos.isNotEmpty || basic.isNotEmpty || contextual.isNotEmpty;

  /// 按标题顺序给出非空块（界面渲染用）：(标题, 内容)。
  /// 语境义为「无句子语境」时不展示这一块。
  List<(String, String)> get sections => [
        if (phonPos.isNotEmpty && phonPos != '不详') ('音标词性', phonPos),
        if (basic.isNotEmpty) ('基本义', basic),
        if (contextual.isNotEmpty && contextual != '无句子语境')
          ('在本句中', contextual),
      ];
}

/// 纯函数：把模型返回文本按三个固定标题拆块（与 parseWordCompletion
/// 同一套容忍规则）。一个标题都没认出来时返回 hasSections=false。
AiWordMeaning parseAiWordMeaning(String raw, {String engineId = ''}) {
  final headerRe = RegExp('^\\s*[$_lb\\[]\\s*(' +
      _meaningHeaders.join('|') +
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
  if (!found) return AiWordMeaning(raw: raw, engineId: engineId);
  String take(String name) => (sections[name] ?? []).join('\n').trim();
  return AiWordMeaning(
    phonPos: take('音标词性'),
    basic: take('基本义'),
    contextual: take('语境义'),
    raw: raw,
    engineId: engineId,
  );
}

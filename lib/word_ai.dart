/// AI 单词补全（M5 阶段 D）：离线词典缺的栏（可数性、更全的衍生词、
/// 例句、词根词缀）由 AI 按需补，生成内容明确标注「AI 生成」，
/// 与词典自带内容分开——词典没有的数据绝不假装是词典的。
///
/// 结构与 sentence.dart 的句子分析同构：固定小标题提示词 +
/// [parseWordCompletion] 纯函数拆块 + 缓存（缓存在 state/store，
/// 键 = 原形）。两边的标题组必须同步改。
library;

// 标题用的全角方括号以 \u3010 / \u3011 转义写，与 sentence.dart 同因。
const _lb = '\u3010';
const _rb = '\u3011';

const wordCompletionSystemPrompt = '你是一名考研英语词汇讲师。'
    '请为用户给出的英文单词补全下面四块内容，严格按四个小标题分块输出，每个标题单独一行、原样照抄，不要加其他标题、不要加开场白和总结：\n'
    '$_lb可数性$_rb\n'
    '$_lb衍生词$_rb\n'
    '$_lb例句$_rb\n'
    '$_lb词根词缀$_rb\n'
    '要求：可数性用 [C]（可数）/[U]（不可数）/[C,U] 标注并用一句中文说明；'
    '衍生词列同词族的常见词（词 + 词性 + 中文义），最多 6 个；'
    '例句给 1-2 个考研阅读风格的英文例句并附中文翻译；'
    '词根词缀拆出词根/前缀/后缀并解释来源含义，拆不出的就直说无明显词根词缀，不要编造。';

const _completionHeaders = ['可数性', '衍生词', '例句', '词根词缀'];

/// 一次 AI 补全的结构化结果。模型没按标题输出时 [hasSections] 为 false，
/// 四块全空、原文整段放在 [raw] 里，界面整段展示。
class WordCompletion {
  final String countability;
  final String derivatives;
  final String examples;
  final String roots;

  /// 模型返回的原文（整段）。
  final String raw;

  /// 实际干活的引擎 id（deepseek / zhipu）；缓存里没记时为空。
  final String engineId;

  const WordCompletion({
    this.countability = '',
    this.derivatives = '',
    this.examples = '',
    this.roots = '',
    required this.raw,
    this.engineId = '',
  });

  bool get hasSections =>
      countability.isNotEmpty ||
      derivatives.isNotEmpty ||
      examples.isNotEmpty ||
      roots.isNotEmpty;

  WordCompletion withEngine(String id) => WordCompletion(
        countability: countability,
        derivatives: derivatives,
        examples: examples,
        roots: roots,
        raw: raw,
        engineId: id,
      );

  /// 按标题顺序给出非空块（界面渲染用）：(标题, 内容)。
  List<(String, String)> get sections => [
        if (countability.isNotEmpty) ('可数性', countability),
        if (derivatives.isNotEmpty) ('衍生词', derivatives),
        if (examples.isNotEmpty) ('例句', examples),
        if (roots.isNotEmpty) ('词根词缀', roots),
      ];
}

/// 纯函数：把模型返回的补全文本按四个固定标题拆块。
/// 标题行写法容忍全角/半角括号与标题后跟冒号；一个标题都没认出来时
/// 返回 hasSections=false 的结果（raw 保留整段）。
WordCompletion parseWordCompletion(String raw, {String engineId = ''}) {
  final headerRe = RegExp('^\\s*[$_lb\\[]\\s*(' +
      _completionHeaders.join('|') +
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
  if (!found) return WordCompletion(raw: raw, engineId: engineId);
  String take(String name) => (sections[name] ?? []).join('\n').trim();
  return WordCompletion(
    countability: take('可数性'),
    derivatives: take('衍生词'),
    examples: take('例句'),
    roots: take('词根词缀'),
    raw: raw,
    engineId: engineId,
  );
}

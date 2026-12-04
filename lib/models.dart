/// 数据模型：文章与词典词条（字段与 tools/build_assets.py 的输出一致）。
class Article {
  final String id;
  final String title;
  final String source;
  final String url;

  /// 封面图 URL（管线从原文页面 og:image 提取）；空 = 数据里没有封面，
  /// 展示时先按原文链接懒补拉（state.ensureCover），补不到才用占位图。
  final String cover;

  /// 文章归属日期 yyyy-MM-dd（文章库按日期分组用）；
  /// 老数据没有这个字段时为空字符串，分组时归到「内置样例 / 日期未知」一组。
  final String date;

  final String band; // 简单 / 中等 / 困难
  final double score;
  final int wordCount;
  final int minutes;
  final List<String> paragraphs;

  const Article({
    required this.id,
    required this.title,
    required this.source,
    required this.url,
    this.cover = '',
    this.date = '',
    required this.band,
    required this.score,
    required this.wordCount,
    required this.minutes,
    required this.paragraphs,
  });

  /// 全字段可选读：老格式 JSON（无 cover / date，词数是 num）也能读进来，
  /// 缺什么补什么，不让一篇老文章把整个列表读炸。
  factory Article.fromJson(Map<String, dynamic> j) => Article(
        id: (j['id'] as String?) ?? '',
        title: (j['title'] as String?) ?? '',
        source: (j['source'] as String?) ?? '',
        url: (j['url'] as String?) ?? '',
        cover: (j['cover'] as String?) ?? '',
        date: (j['date'] as String?) ?? '',
        band: (j['band'] as String?) ?? '',
        score: ((j['score'] as num?) ?? 0).toDouble(),
        wordCount: ((j['wordCount'] as num?) ?? 0).toInt(),
        minutes: ((j['minutes'] as num?) ?? 0).toInt(),
        paragraphs:
            ((j['paragraphs'] as List?) ?? []).whereType<String>().toList(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'source': source,
        'url': url,
        if (cover.isNotEmpty) 'cover': cover,
        if (date.isNotEmpty) 'date': date,
        'band': band,
        'score': score,
        'wordCount': wordCount,
        'minutes': minutes,
        'paragraphs': paragraphs,
      };

  /// 文章库累积判重键：有原文链接用链接（同一篇换个 id 也是同一篇），
  /// 没链接才退回 id。
  String get dedupeKey => url.isNotEmpty ? url : id;

  Article copyWith({String? cover, String? date}) => Article(
        id: id,
        title: title,
        source: source,
        url: url,
        cover: cover ?? this.cover,
        date: date ?? this.date,
        band: band,
        score: score,
        wordCount: wordCount,
        minutes: minutes,
        paragraphs: paragraphs,
      );

  String get preview => paragraphs.isEmpty ? '' : paragraphs.first;
}

/// 词形角色 → 中文名（词条 forms 的键）：点词弹窗与查词详情页共用
/// （M5 阶段 D 从 word_sheet 提升为共享常量，两边别再各写一份）。
const formRoleLabels = <String, String>{
  's': '复数',
  'p': '过去式',
  'd': '过去分词',
  'i': '现在分词',
  'third': '第三人称单数',
  'r': '比较级',
  't': '最高级',
};

class DictEntry {
  final String word;
  final String phonetic;
  final List<String> pos;
  final String translation;

  /// 英文释义（ECDICT definition，M6 新增）：多义项以 \n 分行，
  /// 每行自带词性前缀（如 "v. forsake, leave behind"）。
  /// ECDICT 没给释义的词为 ''，界面不显示这一栏（不编造）。
  final String definition;

  /// 词形: s 复数 / p 过去式 / d 过去分词 / i 现在分词 / third 三单 / r 比较级 / t 最高级
  final Map<String, String> forms;

  /// 启发式词族（非权威衍生词表，覆盖率约 10%，见 M2-report）
  final List<String> derivatives;

  /// 可数性（M7）：来自 geminiNero 标注、经 QA 全量校验 + 抽查的数据集
  /// （countability/merged.tsv，5,329 个名词），值为 'C' / 'U' / 'C,U'。
  /// ECDICT 本身无此数据；不在数据集里的词为 null，UI 不显示（不编造）。
  final String? countability;

  /// 可数性结论是否存疑：标注者在备注里打了 '?' 的词（624 个）结论只存
  /// 不用——[countabilityLabel] 恒为 null，弹窗/详情页/生词本都不展示，
  /// 绝不拿猜测冒充事实。
  final bool countabilityUncertain;

  const DictEntry({
    required this.word,
    required this.phonetic,
    required this.pos,
    required this.translation,
    this.definition = '',
    required this.forms,
    required this.derivatives,
    this.countability,
    this.countabilityUncertain = false,
  });

  /// 展示用可数性文案：无数据或存疑时为 null（调用方据此不展示这一栏）。
  /// 可数时带上复数（如「可数名词 · 复数 apples」；复数取 forms 的 's' 形，
  /// 已按校验数据集修正/补全）。
  String? get countabilityLabel {
    final c = countability;
    if (c == null || countabilityUncertain) return null;
    final plural = forms['s'];
    final pluralPart = (c != 'U' && plural != null && plural.isNotEmpty)
        ? ' · 复数 $plural'
        : '';
    switch (c) {
      case 'C':
        return '可数名词$pluralPart';
      case 'C,U':
        return '可数·不可数$pluralPart';
      case 'U':
        return '不可数名词';
      default:
        return null;
    }
  }

  factory DictEntry.fromJson(String word, Map<String, dynamic> j) {
    // cnt 编码（M7）：'C' / 'U' / 'C,U'，存疑的带 '?' 后缀（如 'U?'）；
    // 老数据无 cnt 键时 countability 为 null，与 M6 以前行为一致。
    final cntRaw = (j['cnt'] as String?) ?? '';
    final uncertain = cntRaw.endsWith('?');
    final cnt = uncertain ? cntRaw.substring(0, cntRaw.length - 1) : cntRaw;
    return DictEntry(
      word: word,
      phonetic: (j['ph'] as String?) ?? '',
      pos: ((j['pos'] as List?) ?? []).cast<String>(),
      translation: (j['tr'] as String?) ?? '',
      definition: (j['def'] as String?) ?? '',
      forms: ((j['forms'] as Map?) ?? {}).map(
        (k, v) => MapEntry(k.toString(), v.toString()),
      ),
      derivatives: ((j['der'] as List?) ?? []).cast<String>(),
      countability: cnt.isEmpty ? null : cnt,
      countabilityUncertain: uncertain,
    );
  }
}

/// 一次查词的结果：所点词 + 还原出的原形 + 原形词条（可能未收录）。
class LookupResult {
  final String surface; // 所点的词本身（弹窗标题，永不替换）
  final String lemma; // 原形栏显示的词
  final DictEntry? entry; // 原形的词条；null = 未收录
  final String via; // own-lemma / direct / index / rule / miss（调试与验证用）

  const LookupResult({
    required this.surface,
    required this.lemma,
    required this.entry,
    required this.via,
  });
}

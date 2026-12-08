import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'listen.dart';
import 'models.dart';
import 'review.dart';

/// 单词收藏的一条记录：词条全字段快照 + 出处（文章与段落）+ 收藏日期。
/// 全字段（音标/词性/释义/可数性/词形/衍生词）在收藏那一刻从词典条目快照下来，
/// 生词本不依赖词典资产也能完整展示；可数性存的是展示文案（M7），没确切
/// 数据或标注存疑时为 null（不编造）。
/// 出处可能为空（例如从生词本里直接收藏的衍生词），按规范只记录已知信息。
/// 旧版本（M3 前半）存的记录没有快照字段，fromJson 全部按可选读，老数据不炸。
class WordFav {
  final String lemma;
  final String? phonetic;
  final List<String> pos;
  final String? gloss;
  final String? countability;
  final Map<String, String> forms;
  final List<String> derivatives;

  /// 分层快照（M11）：收藏那一刻词条的 tier（'ky' / 'ext' / 'prop'），
  /// 生词本与复习按它分类。M11 之前收藏的老记录没有此字段（null），
  /// 分类时用 [resolvedTier] 按现词典回填、再兜底 'ky'，不丢数据。
  final String? tier;

  final String? articleId;
  final String? articleTitle;
  final int? para;
  final String date; // yyyy-MM-dd

  const WordFav({
    required this.lemma,
    this.phonetic,
    this.pos = const [],
    this.gloss,
    this.countability,
    this.forms = const {},
    this.derivatives = const [],
    this.tier,
    this.articleId,
    this.articleTitle,
    this.para,
    required this.date,
  });

  /// 本条收藏实际所属层：快照优先；老记录无快照时按现词典回填；
  /// 词典里也查不到（极老数据）时兜底 'ky'（M11 前收藏的本来就全是
  /// 考研词——那时词典只有这一层）。
  String resolvedTier(Map<String, DictEntry> dict) =>
      tier ?? dict[lemma]?.tier ?? 'ky';

  Map<String, dynamic> toJson() => {
        'lemma': lemma,
        if (phonetic != null) 'phonetic': phonetic,
        if (pos.isNotEmpty) 'pos': pos,
        if (gloss != null) 'gloss': gloss,
        if (countability != null) 'countability': countability,
        if (forms.isNotEmpty) 'forms': forms,
        if (derivatives.isNotEmpty) 'derivatives': derivatives,
        if (tier != null) 'tier': tier,
        if (articleId != null) 'articleId': articleId,
        if (articleTitle != null) 'articleTitle': articleTitle,
        if (para != null) 'para': para,
        'date': date,
      };

  factory WordFav.fromJson(Map<String, dynamic> j) => WordFav(
        lemma: j['lemma'] as String,
        phonetic: j['phonetic'] as String?,
        pos: ((j['pos'] as List?) ?? []).whereType<String>().toList(),
        gloss: j['gloss'] as String?,
        countability: j['countability'] as String?,
        forms: ((j['forms'] as Map?) ?? {})
            .map((k, v) => MapEntry(k.toString(), v.toString())),
        derivatives:
            ((j['derivatives'] as List?) ?? []).whereType<String>().toList(),
        tier: j['tier'] as String?,
        articleId: j['articleId'] as String?,
        articleTitle: j['articleTitle'] as String?,
        para: (j['para'] as num?)?.toInt(),
        date: (j['date'] as String?) ?? '',
      );
}

/// 收藏分类的分组键（M11）：'ky' = 考研组；'ext' / 'prop' 都归非考研组
/// 'nonKy'（生词本与复习的筛选 chips 用：全部 / 考研 / 非考研）。
String tierGroupOf(String tier) => tier == 'ky' ? 'ky' : 'nonKy';

/// 句子收藏的一条记录：句子原文 + 出处（文章 id/标题、段落序号）+
/// 句中起止词位置（单词序号口径，见 sentence.dart）+ 收藏日期。
/// 起止位置是为「跳回原文并高亮该句」存的：阅读页按段落 + 词序号重绘高亮。
/// 同一篇文章同一段同一范围视为同一条（[sameSpot]），重复收藏不叠加。
class SentenceFav {
  final String text;
  final String articleId;
  final String articleTitle;
  final int para;
  final int startWord;
  final int endWord;
  final String date; // yyyy-MM-dd

  const SentenceFav({
    required this.text,
    required this.articleId,
    required this.articleTitle,
    required this.para,
    required this.startWord,
    required this.endWord,
    required this.date,
  });

  /// 是不是同一个位置的同一句（收藏去重/切换收藏状态用）。
  bool sameSpot(SentenceFav other) =>
      articleId == other.articleId &&
      para == other.para &&
      startWord == other.startWord &&
      endWord == other.endWord;

  Map<String, dynamic> toJson() => {
        'text': text,
        'articleId': articleId,
        'articleTitle': articleTitle,
        'para': para,
        'startWord': startWord,
        'endWord': endWord,
        'date': date,
      };

  factory SentenceFav.fromJson(Map<String, dynamic> j) => SentenceFav(
        text: (j['text'] as String?) ?? '',
        articleId: (j['articleId'] as String?) ?? '',
        articleTitle: (j['articleTitle'] as String?) ?? '',
        para: ((j['para'] as num?) ?? 0).toInt(),
        startWord: ((j['startWord'] as num?) ?? 0).toInt(),
        endWord: ((j['endWord'] as num?) ?? 0).toInt(),
        date: (j['date'] as String?) ?? '',
      );
}

/// 纯函数：句子收藏列表 <-> JSON 字符串（可单测，不依赖存储）。
/// 坏条目跳过、整份坏了返回空列表，老数据不炸。
String encodeSentenceFavs(List<SentenceFav> favs) =>
    jsonEncode(favs.map((f) => f.toJson()).toList());

List<SentenceFav> decodeSentenceFavs(String raw) {
  try {
    final list = jsonDecode(raw);
    if (list is! List) return [];
    final out = <SentenceFav>[];
    for (final item in list) {
      if (item is Map<String, dynamic>) {
        try {
          final f = SentenceFav.fromJson(item);
          if (f.text.isNotEmpty) out.add(f);
        } catch (_) {
          // 单条坏了跳过。
        }
      }
    }
    return out;
  } catch (_) {
    return [];
  }
}

/// 点词时的出处上下文（阅读页传入）：弹窗里收藏单词时一并记下出处。
class WordOrigin {
  final String articleId;
  final String articleTitle;

  /// 出处段落序号；标题里点的词没有段落（M10 标题可取词），为 null，
  /// 生词本出处行只显示文章名、不显示段号。
  final int? para;
  const WordOrigin({
    required this.articleId,
    required this.articleTitle,
    required this.para,
  });
}

/// 纯函数：单词收藏列表 <-> JSON 字符串（可单元测试，不依赖存储）。
String encodeWordFavs(List<WordFav> favs) =>
    jsonEncode(favs.map((f) => f.toJson()).toList());

List<WordFav> decodeWordFavs(String raw) {
  try {
    final list = jsonDecode(raw) as List;
    return list
        .whereType<Map<String, dynamic>>()
        .map(WordFav.fromJson)
        .toList();
  } catch (_) {
    return [];
  }
}

/// 纯函数：文章库列表 <-> JSON（可单测）。老格式（无 cover/date）照常读，
/// 单篇坏了跳过该篇，其余照收，整份坏了返回空列表。
String encodeLibrary(List<Article> articles) =>
    jsonEncode(articles.map((a) => a.toJson()).toList());

List<Article> decodeLibrary(String raw) {
  try {
    final list = jsonDecode(raw);
    if (list is! List) return [];
    final out = <Article>[];
    for (final item in list) {
      if (item is Map<String, dynamic>) {
        try {
          final a = Article.fromJson(item);
          if (a.id.isNotEmpty) out.add(a);
        } catch (_) {
          // 单篇坏了跳过。
        }
      }
    }
    return out;
  } catch (_) {
    return [];
  }
}

/// 纯函数：译文缓存键。
String translationKey(String articleId, int para) => '$articleId#$para';

/// 纯函数：阅读进度表 <-> JSON 对象（M10）。键 = 文章 dedupeKey
/// （原文链接或 id，见 progress.dart），值 = 进度百分比 0–100。
/// 坏值（非数字、越界）夹紧或跳过，老数据无此表时按空表处理。
Map<String, int> decodeReadProgress(Object? raw) {
  if (raw is! Map) return {};
  final out = <String, int>{};
  for (final e in raw.entries) {
    final v = e.value;
    if (v is num) {
      out[e.key.toString()] = v.toInt().clamp(0, 100);
    }
  }
  return out;
}

Map<String, int> encodeReadProgress(Map<String, int> progress) =>
    Map.of(progress);

/// 纯函数：阅读滚动位置表 <-> JSON 对象（M10b）。键与进度表同口径
/// （dedupeKey），值 = 像素偏移（>= 0 的整数，**不夹到 100**——它不是
/// 百分比）。坏值（非数字、负数）跳过/归零，老数据无此表按空表处理。
/// 用途：重进文章时按像素精确回到上次位置（见 progress.dart 的
/// restoreScrollOffset 与阅读页恢复逻辑）。
Map<String, int> decodeReadOffsets(Object? raw) {
  if (raw is! Map) return {};
  final out = <String, int>{};
  for (final e in raw.entries) {
    final v = e.value;
    if (v is num) {
      final px = v.toInt();
      out[e.key.toString()] = px < 0 ? 0 : px;
    }
  }
  return out;
}

Map<String, int> encodeReadOffsets(Map<String, int> offsets) =>
    Map.of(offsets);

/// 纯函数：朗读进度表 <-> JSON 对象（M21）。键与阅读进度表同口径
/// （文章 dedupeKey），值 = {p: 段序号, s: 段内句序号, c: 段内字符
/// 偏移}（结构见 listen.dart 的 ListenProgress）。坏条目（非对象）
/// 跳过、坏字段归零、负数归零，老数据无此表按空表处理。
/// 与 read_progress 分开存：阅读进度是「读到几成」（只涨不跌），
/// 朗读进度是「停在哪一句」（可进可退、听完即清），口径完全不同。
Map<String, ListenProgress> decodeListenProgress(Object? raw) {
  if (raw is! Map) return {};
  int nonNeg(Object? v) {
    final n = (v as num?)?.toInt() ?? 0;
    return n < 0 ? 0 : n;
  }

  final out = <String, ListenProgress>{};
  for (final e in raw.entries) {
    final v = e.value;
    if (v is Map) {
      out[e.key.toString()] = ListenProgress(
        para: nonNeg(v['p']),
        sentence: nonNeg(v['s']),
        charOffset: nonNeg(v['c']),
      );
    }
  }
  return out;
}

Map<String, dynamic> encodeListenProgress(
        Map<String, ListenProgress> progress) =>
    progress.map((k, v) => MapEntry(k, {
          'p': v.para,
          's': v.sentence,
          'c': v.charOffset,
        }));

/// 纯函数：译文缓存瘦身——超过上限时按时间戳丢最旧的，保留 [max] 条。
Map<String, Map<String, dynamic>> pruneTranslationCache(
  Map<String, Map<String, dynamic>> cache, [
  int max = 200,
]) {
  if (cache.length <= max) return cache;
  final entries = cache.entries.toList()
    ..sort((a, b) =>
        ((a.value['ts'] as num?) ?? 0).compareTo((b.value['ts'] as num?) ?? 0));
  return Map.fromEntries(entries.sublist(entries.length - max));
}

/// 本地持久化：一个 JSON 文件，存在 App 的私有文档目录
///（`reading_app_state.json`，随 App 卸载而删除；换手机不迁移，规范 v1 已认下）。
/// 存五样东西：单词收藏（含出处）、文章收藏、已读、设置（字号/深色/API Key）、
/// 译文缓存。API Key 只存手机本地，绝不写进代码或上传。
///
/// 选文件而不用 shared_preferences 的原因：本机沙箱拉不到新包，
/// 而 path_provider 已在本地 pub 缓存里；文件方案零网络依赖，
/// 在主人电脑上 `flutter pub get` 也能正常取到 path_provider。
class AppStore {
  static const _fileName = 'reading_app_state.json';

  final File file;
  Map<String, dynamic> _doc;

  AppStore._(this.file, this._doc);

  /// 测试用：直接用内存文档 + 任意文件路径构造（不读盘）。
  factory AppStore.forTest(File file, [Map<String, dynamic>? doc]) =>
      AppStore._(file, doc ?? {});

  /// 备份文件：主文件损坏/被截断时从它恢复（见 load）。
  File get _bakFile => File('${file.path}.bak');
  File get _tmpFile => File('${file.path}.tmp');

  /// 启动时读盘；文件不存在或损坏时从空状态开始（坏文件不炸 App）。
  /// M16：主文件读出空状态时再试 .bak 备份——主文件若曾被写坏，
  /// 不至于把文章库/收藏/设置整批清零。
  static Future<AppStore> load() async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/$_fileName');
    var doc = await _readDoc(file);
    if (doc.isEmpty) {
      final bak = await _readDoc(File('${file.path}.bak'));
      if (bak.isNotEmpty) doc = bak;
    }
    return AppStore._(file, doc);
  }

  static Future<Map<String, dynamic>> _readDoc(File f) async {
    try {
      if (await f.exists()) {
        final parsed = jsonDecode(await f.readAsString());
        if (parsed is Map<String, dynamic>) return parsed;
      }
    } catch (_) {
      // 读不到/解析失败当没有。
    }
    return {};
  }

  /// 落盘串行化（M16）：所有保存排队逐个写。旧实现是多个 _flush 并发
  /// 直写同一文件，互相截断能把整个状态文件写成坏 JSON，下次启动
  /// 读成空状态（12-06 文章库整批消失的疑似主因，M15 后保存更频繁）。
  Future<void> _flushChain = Future.value();

  Future<void> _flush() {
    _flushChain = _flushChain.then((_) => _flushNow());
    return _flushChain;
  }

  /// 原子替换：先写临时文件，再把旧主文件转成 .bak、临时文件转正。
  /// 进程在中途被杀也只会留下旧主文件或临时文件，主文件永远完整。
  Future<void> _flushNow() async {
    try {
      final tmp = _tmpFile;
      await tmp.writeAsString(jsonEncode(_doc), flush: true);
      if (await file.exists()) {
        try {
          await file.rename(_bakFile.path);
        } catch (_) {
          // 旧备份挪不走不阻塞：下面 rename 覆盖主文件照常进行。
        }
      }
      await tmp.rename(file.path);
    } catch (_) {
      // 磁盘写失败不炸界面；内存里的状态照常用，下次启动可能丢这一次改动。
    }
  }

  List<WordFav> loadWordFavs() {
    final raw = _doc['fav_words'];
    if (raw is String) return decodeWordFavs(raw);
    if (raw is List) {
      return raw
          .whereType<Map<String, dynamic>>()
          .map(WordFav.fromJson)
          .toList();
    }
    return [];
  }

  Future<void> saveWordFavs(List<WordFav> favs) async {
    _doc['fav_words'] = favs.map((f) => f.toJson()).toList();
    await _flush();
  }

  List<String> _stringList(String key) {
    final v = _doc[key];
    if (v is List) return v.whereType<String>().toList();
    return <String>[];
  }

  Future<void> _saveStringList(String key, List<String> v) async {
    _doc[key] = v;
    await _flush();
  }

  List<String> get articleFavs => _stringList('fav_articles');
  Future<void> saveArticleFavs(List<String> v) =>
      _saveStringList('fav_articles', v);

  /// 文章库：全部累积文章（含正文）整份存盘。收藏/已读按 id 引用库里
  /// 的文章，所以文章数据改为长期保留——M3 时期「旧收藏被刷新换掉后
  /// 暂时不显示」的问题靠这个解决：文章不随每日刷新被替换掉。
  List<Article> loadLibrary() {
    final raw = _doc['library'];
    if (raw is String) return decodeLibrary(raw);
    if (raw is List) {
      return decodeLibrary(jsonEncode(raw));
    }
    return [];
  }

  Future<void> saveLibrary(List<Article> articles) async {
    _doc['library'] = articles.map((a) => a.toJson()).toList();
    await _flush();
  }

  /// 懒补拉封面缓存：articleId -> 封面 URL；值为空字符串表示
  /// 「补拉过但没拿到」，避免每次展示都重复去抓原文页面。
  Map<String, String> loadCoverCache() {
    final raw = _doc['cover_cache'];
    if (raw is Map) {
      return raw.map((k, v) => MapEntry(k.toString(), v.toString()));
    }
    return {};
  }

  Future<void> saveCoverCache(Map<String, String> cache) async {
    _doc['cover_cache'] = cache;
    await _flush();
  }

  List<String> get readArticles => _stringList('read_articles');
  Future<void> saveReadArticles(List<String> v) =>
      _saveStringList('read_articles', v);

  /// 阅读进度表（M10）：dedupeKey -> 进度百分比（历史最大值，只涨不跌）。
  /// 与已读集合分开存：已读是「滑到底」的终局标记，进度是过程量；
  /// 每日合并文章库时两者都不参与合并、不会被新数据冲掉。
  Map<String, int> loadReadProgress() => decodeReadProgress(_doc['read_progress']);

  Future<void> saveReadProgress(Map<String, int> progress) async {
    _doc['read_progress'] = encodeReadProgress(progress);
    await _flush();
  }

  /// 阅读滚动位置表（M10b）：dedupeKey -> 上次退出时的滚动像素偏移。
  /// 与进度表分开存：进度是比例（跨设备/内容微变也稳），偏移是像素
  /// （同设备同内容时精确）。恢复时两者互相校验，见 progress.dart。
  Map<String, int> loadReadOffsets() => decodeReadOffsets(_doc['read_offsets']);

  Future<void> saveReadOffsets(Map<String, int> offsets) async {
    _doc['read_offsets'] = encodeReadOffsets(offsets);
    await _flush();
  }

  /// 朗读进度表（M21）：dedupeKey -> 朗读存档点。本地独存，
  /// 不进云端同步 payload（朗读位置是本机高频过程量，口径见
  /// state.dart 的 buildSyncPayload 注释）。
  Map<String, ListenProgress> loadListenProgress() =>
      decodeListenProgress(_doc['listen_progress']);

  Future<void> saveListenProgress(
      Map<String, ListenProgress> progress) async {
    _doc['listen_progress'] = encodeListenProgress(progress);
    await _flush();
  }

  /// 朗读设置（M10）：语速（0.5–2.0，默认 1.0）与选定的声音名
  /// （空 = 用引擎默认声音）。只存朗读模式用，查词发音不跟随。
  double get ttsRate {
    final v = _doc['tts_rate'];
    if (v is num) return v.toDouble().clamp(0.5, 2.0);
    return 1.0;
  }

  Future<void> saveTtsRate(double v) async {
    _doc['tts_rate'] = v;
    await _flush();
  }

  /// 朗读音调（M10b）：0.5–2.0，默认 1.0。用户嫌合成音「没人味」，
  /// 音调是除语速/换声音外第三个可调维度（setPitch）。
  double get ttsPitch {
    final v = _doc['tts_pitch'];
    if (v is num) return v.toDouble().clamp(0.5, 2.0);
    return 1.0;
  }

  Future<void> saveTtsPitch(double v) async {
    _doc['tts_pitch'] = v;
    await _flush();
  }

  /// 正文收藏标注开关（M13）：已收藏的词在文章里加虚线下划线，
  /// 默认开；键缺失（老版本数据）按开处理。
  bool get highlightFavs => _doc['highlight_favs'] as bool? ?? true;

  Future<void> saveHighlightFavs(bool v) async {
    _doc['highlight_favs'] = v;
    await _flush();
  }

  /// 查词自动朗读开关（M15）：点词弹窗/查词详情页打开时自动念
  /// 一次单词；默认关，键缺失按关处理。
  bool get autoSpeakWord => _doc['auto_speak_word'] as bool? ?? false;

  Future<void> saveAutoSpeakWord(bool v) async {
    _doc['auto_speak_word'] = v;
    await _flush();
  }

  String get ttsVoiceName => _doc['tts_voice'] as String? ?? '';
  Future<void> saveTtsVoiceName(String v) async {
    _doc['tts_voice'] = v;
    await _flush();
  }

  /// 封面加载诊断计数（M5 阶段 C）：成功/失败各累计多少轮加载。
  Map<String, int> get coverStats {
    final raw = _doc['cover_stats'];
    if (raw is Map) {
      return {
        'ok': (raw['ok'] as num?)?.toInt() ?? 0,
        'fail': (raw['fail'] as num?)?.toInt() ?? 0,
      };
    }
    return {'ok': 0, 'fail': 0};
  }

  Future<void> saveCoverStats(int ok, int fail) async {
    _doc['cover_stats'] = {'ok': ok, 'fail': fail};
    await _flush();
  }

  int get fontTier => (_doc['font_tier'] as num?)?.toInt() ?? 1;
  Future<void> saveFontTier(int v) async {
    _doc['font_tier'] = v;
    await _flush();
  }

  bool get darkMode => _doc['dark_mode'] as bool? ?? false;
  Future<void> saveDarkMode(bool v) async {
    _doc['dark_mode'] = v;
    await _flush();
  }

  /// 外观设置（M5 阶段 B）：主题 + 字体整份 JSON（结构与容错在
  /// appearance.dart 的 AppAppearance.fromJson），这里只管落盘。
  /// 老版本的 font_tier / dark_mode 键保留不动，state 首启时迁移一次。
  Map<String, dynamic>? get appearanceJson {
    final raw = _doc['appearance'];
    if (raw is Map) return raw.cast<String, dynamic>();
    return null;
  }

  Future<void> saveAppearanceJson(Map<String, dynamic> v) async {
    _doc['appearance'] = v;
    await _flush();
  }

  String get apiKey => _doc['deepseek_api_key'] as String? ?? '';
  Future<void> saveApiKey(String v) async {
    _doc['deepseek_api_key'] = v;
    await _flush();
  }

  /// 智谱 GLM 的 API Key（备用引擎用，同样只存手机本地）。
  String get zhipuApiKey => _doc['zhipu_api_key'] as String? ?? '';
  Future<void> saveZhipuApiKey(String v) async {
    _doc['zhipu_api_key'] = v;
    await _flush();
  }

  /// Deepgram 的 API Key（M17 高音质朗读用，同样只存手机本地）。
  /// 空 = 高音质朗读关闭，朗读全部走系统 TTS（原行为）。
  String get deepgramApiKey => _doc['deepgram_api_key'] as String? ?? '';
  Future<void> saveDeepgramApiKey(String v) async {
    _doc['deepgram_api_key'] = v;
    await _flush();
  }

  // ---------- 云端账号（M18） ----------
  // 会话五件套一次写完（少几次整份落盘）：服务器地址、用户名、
  // 令牌、同步密钥派生用的盐与派生密钥（都 base64）。盐与派生
  // 密钥只存本机：加密防的是服务器看到明文，本机存储与上面几个
  // 明文 API Key 是同一信任级别（见 cloud_sync.dart 的口径说明）。
  // 退出登录时整组清空，收藏/设置等本地数据一概不动。

  String get cloudServerUrl => _doc['cloud_server_url'] as String? ?? '';

  /// 只改服务器地址（0.9.15 默认地址迁移用；完整会话仍走
  /// saveCloudSession 一次写完）。
  Future<void> saveCloudServerUrl(String v) async {
    _doc['cloud_server_url'] = v;
    await _flush();
  }
  String get cloudUsername => _doc['cloud_username'] as String? ?? '';
  String get cloudToken => _doc['cloud_token'] as String? ?? '';
  String get cloudSaltB64 => _doc['cloud_salt'] as String? ?? '';
  String get cloudKeyB64 => _doc['cloud_key'] as String? ?? '';

  /// 云端请求的手填代理（原始字符串，如 `127.0.0.1:7890`；空 = 直连）。
  /// 这是本机网络设置、不是会话数据：退出登录不清它（clearCloudSession
  /// 不动这个键），解析在 cloud_sync.dart 的 parseCloudProxy。
  String get cloudProxy => _doc['cloud_proxy'] as String? ?? '';
  Future<void> saveCloudProxy(String v) async {
    _doc['cloud_proxy'] = v;
    await _flush();
  }

  Future<void> saveCloudSession({
    required String serverUrl,
    required String username,
    required String token,
    required String saltB64,
    required String keyB64,
  }) async {
    _doc['cloud_server_url'] = serverUrl;
    _doc['cloud_username'] = username;
    _doc['cloud_token'] = token;
    _doc['cloud_salt'] = saltB64;
    _doc['cloud_key'] = keyB64;
    await _flush();
  }

  Future<void> clearCloudSession() async {
    _doc.remove('cloud_server_url');
    _doc.remove('cloud_username');
    _doc.remove('cloud_token');
    _doc.remove('cloud_salt');
    _doc.remove('cloud_key');
    _doc.remove('cloud_last_sync_at');
    await _flush();
  }

  /// 同步数据的本地版本戳（epoch ms）：同步范围内的任何本地改动
  /// 都会把它顶到当前时间（见 state.dart 的 _markSyncDirty），
  /// 与云端 updated_at 比大小决定同步方向（last-write-wins）。
  int get syncUpdatedAt => (_doc['sync_updated_at'] as num?)?.toInt() ?? 0;
  Future<void> saveSyncUpdatedAt(int v) async {
    _doc['sync_updated_at'] = v;
    await _flush();
  }

  /// 上次成功同步的时刻（epoch ms，0 = 从没同步过），设置页展示用。
  int get cloudLastSyncAt => (_doc['cloud_last_sync_at'] as num?)?.toInt() ?? 0;
  Future<void> saveCloudLastSyncAt(int v) async {
    _doc['cloud_last_sync_at'] = v;
    await _flush();
  }

  /// 主引擎标识：'deepseek'（默认）/ 'zhipu'，存的是 translation.dart 里
  /// TranslationEngine 的 id；解析在 state.dart 做，这里只存字符串。
  String get primaryEngineId => _doc['primary_engine'] as String? ?? 'deepseek';
  Future<void> savePrimaryEngineId(String v) async {
    _doc['primary_engine'] = v;
    await _flush();
  }

  /// 译文缓存：key = translationKey(articleId, para)，
  /// value = {text, ts, engine}（engine 是实际翻译引擎的 id，老缓存没有此字段）。
  Map<String, Map<String, dynamic>> loadTranslations() {
    final raw = _doc['translations'];
    if (raw is Map) {
      return raw.map(
          (k, v) => MapEntry(k.toString(), (v as Map).cast<String, dynamic>()));
    }
    return {};
  }

  Future<void> saveTranslations(Map<String, Map<String, dynamic>> cache) async {
    _doc['translations'] = pruneTranslationCache(cache);
    await _flush();
  }

  Future<void> clearTranslations() async {
    _doc.remove('translations');
    await _flush();
  }

  /// 句子收藏（独立模块，与文章收藏/生词本分开存）。
  List<SentenceFav> loadSentenceFavs() {
    final raw = _doc['fav_sentences'];
    if (raw is String) return decodeSentenceFavs(raw);
    if (raw is List) return decodeSentenceFavs(jsonEncode(raw));
    return [];
  }

  Future<void> saveSentenceFavs(List<SentenceFav> favs) async {
    _doc['fav_sentences'] = favs.map((f) => f.toJson()).toList();
    await _flush();
  }

  /// 句子分析缓存：key = sentenceAnalysisKey(句子原文)，
  /// value = {raw, ts, engine}（raw 是模型返回的整段原文，拆块在读时做；
  /// engine 是实际分析引擎的 id）。与译文缓存同一瘦身策略，上限 100 条。
  Map<String, Map<String, dynamic>> loadSentenceAnalyses() {
    final raw = _doc['sentence_analyses'];
    if (raw is Map) {
      return raw.map(
          (k, v) => MapEntry(k.toString(), (v as Map).cast<String, dynamic>()));
    }
    return {};
  }

  Future<void> saveSentenceAnalyses(
      Map<String, Map<String, dynamic>> cache) async {
    _doc['sentence_analyses'] = pruneTranslationCache(cache, 100);
    await _flush();
  }

  /// AI 单词补全缓存（M5 阶段 D）：lemma -> {raw, ts, engine}，
  /// 上限 300 条（按 ts 淘汰最旧，与译文缓存同一套 prune）。
  Map<String, Map<String, dynamic>> loadWordCompletions() {
    final raw = _doc['word_completions'];
    if (raw is Map) {
      return raw.map(
          (k, v) => MapEntry(k.toString(), (v as Map).cast<String, dynamic>()));
    }
    return {};
  }

  Future<void> saveWordCompletions(
      Map<String, Map<String, dynamic>> cache) async {
    _doc['word_completions'] = pruneTranslationCache(cache, 300);
    await _flush();
  }

  /// AI 未收录词查询缓存（M15）：键 = 词/短语的小写形，值 =
  /// {raw, ts, engine, sentence}；与补全缓存同一套剪枝口径。
  Map<String, Map<String, dynamic>> loadAiWordMeanings() {
    final raw = _doc['ai_word_meanings'];
    if (raw is Map) {
      return raw.map(
          (k, v) => MapEntry(k.toString(), (v as Map).cast<String, dynamic>()));
    }
    return {};
  }

  Future<void> saveAiWordMeanings(
      Map<String, Map<String, dynamic>> cache) async {
    _doc['ai_word_meanings'] = pruneTranslationCache(cache, 300);
    await _flush();
  }

  /// 生词复习状态：lemma -> ReviewRecord（排期规则见 review.dart）。
  Map<String, ReviewRecord> loadReviewRecords() =>
      decodeReviewRecords(_doc['review_records']);

  Future<void> saveReviewRecords(Map<String, ReviewRecord> records) async {
    _doc['review_records'] = encodeReviewRecords(records);
    await _flush();
  }

  /// 阅读时长账：yyyy-MM-dd -> 当天累计秒数（统计口径见 stats.dart）。
  Map<String, int> loadReadingLog() {
    final raw = _doc['reading_log'];
    if (raw is Map) {
      return raw
          .map((k, v) => MapEntry(k.toString(), ((v as num?) ?? 0).toInt()));
    }
    return {};
  }

  Future<void> saveReadingLog(Map<String, int> log) async {
    _doc['reading_log'] = log;
    await _flush();
  }

  /// 每日文章源地址（设置页填写；空 = 只用内置样例）。
  String get feedUrl => _doc['feed_url'] as String? ?? '';
  Future<void> saveFeedUrl(String v) async {
    _doc['feed_url'] = v;
    await _flush();
  }

  /// 上次成功拉到远程每日 JSON 的日期（yyyy-MM-dd）；空 = 从没拉到过。
  String get feedFetchedDate => _doc['feed_fetched_date'] as String? ?? '';
  Future<void> saveFeedFetchedDate(String v) async {
    _doc['feed_fetched_date'] = v;
    await _flush();
  }

  /// 文章归档上次成功合并的日期（M16）：归档是灾备/补库用的，
  /// 一天合一次就够，不必每次打开都拉。
  String get archiveFetchedDate =>
      _doc['archive_fetched_date'] as String? ?? '';
  Future<void> saveArchiveFetchedDate(String v) async {
    _doc['archive_fetched_date'] = v;
    await _flush();
  }

  /// 远程每日 JSON 的原文缓存文件（与状态文件同目录，单独一份，
  /// 这样杀 App 重开能先用上次拉到的文章顶着，再联网补拉今天的）。
  File get _feedCacheFile => File('${file.parent.path}/daily_feed_cache.json');

  Future<String?> loadFeedCacheRaw() async {
    try {
      if (await _feedCacheFile.exists()) {
        return await _feedCacheFile.readAsString();
      }
    } catch (_) {
      // 缓存读不到就当没有，调用方会退回内置样例。
    }
    return null;
  }

  Future<void> saveFeedCacheRaw(String raw) async {
    try {
      await _feedCacheFile.writeAsString(raw);
    } catch (_) {
      // 写失败不炸界面：本次会话内存里的数据照常用。
    }
  }
}

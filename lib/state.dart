import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'ai_search.dart';
import 'appearance.dart';
import 'cloud_sync.dart';
import 'deepgram_tts.dart';
import 'feed.dart';
import 'listen.dart';
import 'models.dart';
import 'progress.dart';
import 'review.dart';
import 'sentence.dart';
import 'services.dart';
import 'stats.dart' as stats;
import 'store.dart';
import 'translation.dart';
import 'tts.dart';
import 'widgets/cover_image.dart';
import 'word_ai.dart';
import 'word_meaning_ai.dart';

/// 全局状态（M3 起持久化：收藏、已读、设置、译文缓存杀 App 重开还在）。
///
/// 持久化策略：每次改动后把相关集合整份写回本地 JSON 文件（见 store.dart），
/// 数据量小（收藏与译文缓存各不超过几百条），写回成本可忽略。
/// 翻译走双引擎（DeepSeek 主 / 智谱 GLM 备，可在设置页换主）：Key 存手机
/// 本地，主引擎失败自动切备用，译文按文章+段落缓存，同一段不重复请求。
/// 每日文章：启动先用上次缓存的远程数据顶着，打开 App 后按日期补拉今天的
///（feed.dart / checkDailyFeed），拉不到就退回缓存或内置样例，绝不白屏。
class AppState extends ChangeNotifier {
  final AppStore store;
  final DeepSeekClient translator;
  final ZhipuClient zhipuTranslator;
  final FeedFetcher feedFetcher;

  AppState({
    required this.store,
    DeepSeekClient? translator,
    ZhipuClient? zhipuTranslator,
    FeedFetcher? feedFetcher,
  })  : translator = translator ?? DeepSeekClient(),
        zhipuTranslator = zhipuTranslator ?? ZhipuClient(),
        feedFetcher = feedFetcher ?? FeedFetcher() {
    // Deepgram 高音质朗读（M17）：引擎挂到 TtsService 的全局注入点
    // （理由见 tts.dart 的 deepgram 字段说明）；Key 现读本对象的
    // deepgramApiKey 字段，设置页改完不用重建引擎、立刻生效。
    // M18 起本对象自己也留一份引用：登录云端账号后要往它上面
    // 挂/摘中转朗读（relayFetch，见 _refreshRelay）。
    final dg = DeepgramTtsService(keyProvider: () => deepgramApiKey);
    deepgramService = dg;
    TtsService.deepgram = dg;
    // 封面加载诊断（M5 阶段 C）：每轮加载结束累计一次并持久化。
    CoverImageLoader.onResult = (ok) {
      if (ok) {
        coverOk++;
      } else {
        coverFail++;
      }
      unawaited(store.saveCoverStats(coverOk, coverFail));
    };
  }

  /// Deepgram 朗读服务本体（构造时建好并挂到 TtsService.deepgram）。
  late final DeepgramTtsService deepgramService;

  /// 封面加载累计：成功轮次 / 失败轮次（设置页「关于」展示）。
  int coverOk = 0;
  int coverFail = 0;

  /// 双引擎翻译服务（主翻不动自动切备用），懒构造，等两个客户端都就位。
  late final TranslationService translationService = TranslationService(
    deepseek: translator,
    zhipu: zhipuTranslator,
  );

  bool ready = false;

  /// 外观设置（M5 阶段 B）：主题四套 + 字体（族/字号/粗细），
  /// 只在设置页调，全 App 共用；旧版的字号档位与深色开关已并入这里
  /// （首启时从老键迁移一次，见 init）。
  AppAppearance appearance = const AppAppearance();

  /// 是否深色（= 选了墨夜主题）；main.dart 决定 ThemeMode 用。
  bool get darkMode => appearance.theme.isDark;

  /// DeepSeek API Key（手机本地，设置页填写）。
  String apiKey = '';

  /// 智谱 GLM API Key（备用引擎，手机本地，设置页填写）。
  String zhipuApiKey = '';

  /// Deepgram API Key（M17 高音质朗读，手机本地，设置页填写）。
  /// 空 = 高音质朗读关闭；非空时朗读/查词发音优先走 Deepgram，
  /// 失败自动回退系统 TTS（路由在 tts.dart）。
  String deepgramApiKey = '';

  // ---------- 云端账号（M18） ----------

  /// 同步/中转服务器地址（预置 Altare 公网地址，设置页可改）。
  String cloudServerUrl = defaultCloudServerUrl;
  String cloudUsername = '';
  String cloudToken = '';
  bool get cloudLoggedIn => cloudToken.isNotEmpty;

  /// 云端请求的手填代理（原始字符串，空 = 直连；设置页填写，
  /// 本地 store 持久化，退出登录不清除——是本机网络设置）。
  String cloudProxy = '';

  /// 同步版本戳（epoch ms）：同步范围内的本地改动会把它顶到
  /// 当前时间，与云端 updated_at 比大小定方向（last-write-wins）。
  int syncUpdatedAt = 0;

  /// 上次成功同步时刻（epoch ms，0 = 从没同步过）。
  int cloudLastSyncAt = 0;

  /// 云端账号最近一次错误（人话，设置页展示）；null = 没错误。
  String? cloudError;

  /// 错误的诊断细节（底层异常原文 + 试过的 URL，0.9.16 加）：
  /// 设置页在 cloudError 下面以小字展示，截图即可定位失败原因。
  String? cloudErrorDetail;

  /// 同步派生密钥与盐（只存内存 + 本地 store，绝不上传明文）。
  List<int>? _cloudKeyBytes;
  List<int>? _cloudSalt;

  /// 正在应用云端数据时置位：各 setter 的 _markSyncDirty 跳过，
  /// 免得「应用云端」反而把版本戳顶过云端、又把旧数据推回去。
  bool _applyingSync = false;
  Timer? _syncPushTimer;

  /// 主引擎（默认 DeepSeek）；主引擎失败自动切另一个，见 translation.dart。
  TranslationEngine primaryEngine = TranslationEngine.deepseek;

  /// 任一引擎填了 Key 就能翻译（主没填会直接用备用的）。
  bool get hasAnyTranslationKey => apiKey.isNotEmpty || zhipuApiKey.isNotEmpty;

  /// 每日文章源地址（手机本地，设置页填写；空 = 只用内置样例）。
  String feedUrl = '';

  /// 当前文章列表的来源：builtin（内置样例）/ remote（远程每日 JSON）。
  String feedSource = 'builtin';

  /// 当前远程数据的日期（源 JSON 里写的 date，没有则用拉取日）。
  String feedLoadedDate = '';

  /// 刷新状态文案（今日页与设置页展示）：最近一次补拉的结果说明。
  String feedMessage = '';

  /// 正在补拉中（防重复触发）。
  bool feedChecking = false;

  /// 单词收藏：key = 原形；另存出处与日期（生词本展示用）。
  final Map<String, WordFav> favWordMap = {};
  Set<String> get favWords => favWordMap.keys.toSet();

  /// 按收藏日期倒序的单词收藏（生词本列表用）。
  List<WordFav> get favWordList {
    final list = favWordMap.values.toList();
    list.sort((a, b) => b.date.compareTo(a.date));
    return list;
  }

  final Set<String> favArticles = {}; // 存文章 id
  final Set<String> readArticles = {};

  /// 阅读进度表（M10）：key = 文章 dedupeKey（链接或 id），
  /// value = 历史最高进度百分比 0–100（只涨不跌，口径见 progress.dart）。
  /// 与文章库分开存：每日合并新文章只动 library，这张表原样保留，
  /// 同一 URL 的文章换 id 供稿也丢不了进度。
  final Map<String, int> readProgress = {};

  /// 阅读滚动位置表（M10b）：key 与 [readProgress] 同口径（dedupeKey），
  /// value = 上次退出阅读页时的滚动像素偏移。进度百分比是「读到几成」，
  /// 这张表是「停在哪个像素」——重进文章自动滑回原位靠它（百分比做
  /// 内容变化时的校验与兜底，见 progress.dart 的 restoreScrollOffset）。
  final Map<String, int> readOffsets = {};

  /// 朗读进度表（M21）：key 与 [readProgress] 同口径（dedupeKey），
  /// value = 上次朗读停在的存档点（段/句/段内字符偏移，见
  /// listen.dart 的 ListenProgress）。与阅读进度分开：朗读位置
  /// 可进可退、听完即清；且只存本机、不进云端同步 payload
  /// （见 [buildSyncPayload]——同步只管设置与收藏）。
  final Map<String, ListenProgress> listenProgress = {};

  /// 朗读设置（M10）：语速 0.5–2.0 与选定的声音名（空 = 引擎默认）。
  /// 音调（M10b）：0.5–2.0，默认 1.0。
  double ttsRate = 1.0;
  double ttsPitch = 1.0;
  String ttsVoiceName = '';

  /// 正文收藏标注开关（M13）：开时已收藏的词（含变形）在阅读页
  /// 带虚线下划线；默认开，设置页可关，随 store 持久化。
  bool highlightFavs = true;

  /// 查词自动朗读开关（M15）：点词弹窗与查词详情页打开时自动
  /// 朗读单词一次；默认关，设置页可开，随 store 持久化。
  bool autoSpeakWord = false;

  /// 句子收藏（独立模块，与文章收藏/生词本分开存、分开展示）。
  final List<SentenceFav> favSentences = [];

  /// 按收藏日期倒序的句子收藏（句子收藏页用；同日保持收藏先后）。
  List<SentenceFav> get favSentenceList {
    final list = [...favSentences];
    list.sort((a, b) => b.date.compareTo(a.date));
    return list;
  }

  /// 句子分析缓存：key = sentenceAnalysisKey(句子原文)，
  /// value = {raw, ts, engine}。同句只分析一次、不重复花钱。
  final Map<String, Map<String, dynamic>> sentenceAnalyses = {};

  /// AI 单词补全缓存：key = 原形 lemma，value = {raw, ts, engine}。
  /// 同词只补一次（M5 阶段 D），补全内容在详情页标注「AI 生成」。
  final Map<String, Map<String, dynamic>> wordCompletions = {};

  /// AI 未收录词查询缓存（M15）：key = 词/短语的小写形，
  /// value = {raw, ts, engine, sentence}。sentence 是查询时用的
  /// 句子：语境义只对那一句算数，句子对不上时只认基本义。
  final Map<String, Map<String, dynamic>> aiWordMeanings = {};

  /// 生词复习状态：lemma -> 复习记录（排期见 review.dart）。
  /// 只对已收藏的词有意义；新收藏的词无记录 = 立即到期，自动入队。
  final Map<String, ReviewRecord> reviewRecords = {};

  /// 阅读时长账：yyyy-MM-dd -> 秒（统计见 stats.dart）。
  final Map<String, int> readingLog = {};

  /// 文章库：全部累积文章（每日刷新只追加不替换，判重见 feed.dart），
  /// 整份存盘长期保留。收藏页、生词本出处、文章库页都从这里找文章，
  /// 所以旧收藏不会再因为「今日列表换新」而找不到原文。
  List<Article> library = [];

  /// 懒补拉封面缓存：articleId -> 封面 URL（空串 = 补拉过没拿到）。
  final Map<String, String> coverCache = {};
  final Set<String> _coverFetching = {};

  /// 按 id 找文章：先查文章库（长期保留），库里没有返回 null。
  Article? articleById(String id) {
    for (final a in library) {
      if (a.id == id) return a;
    }
    return null;
  }

  /// 把一批文章累积合并进文章库并存盘（今日页的文章也走这里进库）。
  void mergeIntoLibrary(List<Article> incoming) {
    if (incoming.isEmpty) return;
    final merged = mergeArticlesIntoLibrary(library, incoming);
    if (merged.length != library.length || !identical(merged, library)) {
      library = merged;
      unawaited(store.saveLibrary(library));
      notifyListeners();
    }
  }

  /// 某篇文章实际可用的封面 URL：数据自带优先，其次懒补拉缓存；
  /// 都没有返回空字符串（展示侧用占位图）。
  String coverFor(Article a) {
    if (a.cover.isNotEmpty) return a.cover;
    return coverCache[a.id] ?? '';
  }

  /// 懒补拉封面：文章数据里没封面时，按原文链接抓一次页面提取 og:image，
  /// 结果（拿到或没拿到）都缓存下来，同一篇不重复抓。展示侧在文章
  /// 出现在列表时调用；失败不抛错，coverFor 仍为空，界面用占位图。
  Future<void> ensureCover(Article a) async {
    if (a.cover.isNotEmpty) return;
    if (coverCache.containsKey(a.id)) return;
    if (!_coverFetching.add(a.id)) return;
    try {
      var found = '';
      if (a.url.isNotEmpty) {
        try {
          final html = await feedFetcher.fetch(Uri.parse(a.url));
          found = extractCoverFromHtml(html, a.url);
        } catch (_) {
          found = ''; // 抓不到就当没封面，占位图顶上，不打扰阅读。
        }
      }
      coverCache[a.id] = found;
      await store.saveCoverCache(coverCache);
      // 补到的封面回写进文章库记录，换设备/重装之外的后续展示直接命中。
      if (found.isNotEmpty) {
        final idx = library.indexWhere((x) => x.id == a.id);
        if (idx >= 0 && library[idx].cover.isEmpty) {
          library = [...library];
          library[idx] = library[idx].copyWith(cover: found);
          unawaited(store.saveLibrary(library));
        }
      }
      notifyListeners();
    } finally {
      _coverFetching.remove(a.id);
    }
  }

  /// 译文缓存：key = translationKey(articleId, para)，value = {text, ts}。
  final Map<String, Map<String, dynamic>> translations = {};

  double get readerFontSize => appearance.fontSize;

  String _today() {
    final n = DateTime.now();
    final m = n.month.toString().padLeft(2, '0');
    final d = n.day.toString().padLeft(2, '0');
    return '${n.year}-$m-$d';
  }

  /// 启动时从本地存储恢复全部状态；main() 里在 runApp 之前 await。
  Future<void> init() async {
    final cs = store.coverStats;
    coverOk = cs['ok'] ?? 0;
    coverFail = cs['fail'] ?? 0;
    final savedAppearance = store.appearanceJson;
    if (savedAppearance != null) {
      appearance = AppAppearance.fromJson(savedAppearance);
    } else {
      // 一次性迁移：老版本只有字号档位（0 小/1 中/2 大）与深色开关，
      // 映射到新外观（档位字号 16/18.5/21；深色开 = 墨夜主题）。
      appearance = AppAppearance(
        theme: store.darkMode ? AppThemeId.night : AppThemeId.paper,
        fontSize: const [16.0, 18.5, 21.0][store.fontTier.clamp(0, 2)],
      );
    }
    apiKey = store.apiKey;
    zhipuApiKey = store.zhipuApiKey;
    deepgramApiKey = store.deepgramApiKey;
    primaryEngine = TranslationEngine.fromId(store.primaryEngineId);
    feedUrl = store.feedUrl;
    for (final f in store.loadWordFavs()) {
      favWordMap[f.lemma] = f;
    }
    favArticles.addAll(store.articleFavs);
    readArticles.addAll(store.readArticles);
    readProgress.addAll(store.loadReadProgress());
    readOffsets.addAll(store.loadReadOffsets());
    listenProgress.addAll(store.loadListenProgress());
    ttsRate = store.ttsRate;
    ttsPitch = store.ttsPitch;
    ttsVoiceName = store.ttsVoiceName;
    highlightFavs = store.highlightFavs;
    autoSpeakWord = store.autoSpeakWord;
    translations.addAll(store.loadTranslations());
    library = store.loadLibrary();
    coverCache.addAll(store.loadCoverCache());
    favSentences.addAll(store.loadSentenceFavs());
    sentenceAnalyses.addAll(store.loadSentenceAnalyses());
    wordCompletions.addAll(store.loadWordCompletions());
    aiWordMeanings.addAll(store.loadAiWordMeanings());
    reviewRecords.addAll(store.loadReviewRecords());
    readingLog.addAll(store.loadReadingLog());
    // 云端账号会话恢复（M18）：地址/用户名/令牌/盐/派生密钥都在
    // 本地 store 里，恢复后中转朗读与同步立刻可用，不必重登。
    // 一次性迁移（0.9.15）：存量地址恰好是 0.9.14 的旧默认（明文
    // HTTP）时换成新默认（HTTPS Funnel）并写回；用户手改过的不动。
    if (store.cloudServerUrl == legacyCloudServerUrl) {
      await store.saveCloudServerUrl(defaultCloudServerUrl);
    }
    cloudServerUrl = store.cloudServerUrl.isEmpty
        ? defaultCloudServerUrl
        : store.cloudServerUrl;
    cloudUsername = store.cloudUsername;
    cloudToken = store.cloudToken;
    cloudProxy = store.cloudProxy;
    if (store.cloudSaltB64.isNotEmpty && store.cloudKeyB64.isNotEmpty) {
      try {
        _cloudSalt = base64Decode(store.cloudSaltB64);
        _cloudKeyBytes = base64Decode(store.cloudKeyB64);
      } catch (_) {
        _cloudSalt = null;
        _cloudKeyBytes = null;
      }
    }
    syncUpdatedAt = store.syncUpdatedAt;
    cloudLastSyncAt = store.cloudLastSyncAt;
    _refreshRelay();
    ready = true;
    notifyListeners();
  }

  void _persistWords() {
    unawaited(store.saveWordFavs(favWordList));
  }

  // ---------- 外观设置（主题 + 字体，只在设置页调） ----------

  void _persistAppearance() {
    unawaited(store.saveAppearanceJson(appearance.toJson()));
    _markSyncDirty();
  }

  void setTheme(AppThemeId theme) {
    appearance = appearance.copyWith(theme: theme);
    _persistAppearance();
    notifyListeners();
  }

  void setFontFamily(ReaderFontFamily family) {
    appearance = appearance.copyWith(fontFamily: family);
    _persistAppearance();
    notifyListeners();
  }

  void setFontWeight(ReaderFontWeight weight) {
    appearance = appearance.copyWith(fontWeight: weight);
    _persistAppearance();
    notifyListeners();
  }

  /// 字号滑杆拖动中只更新内存（即时生效），落盘交给 [persistAppearance]
  /// （滑杆 onChangeEnd 调用），免得拖一下写几十遍整份状态文件。
  void setFontSize(double size) {
    appearance = appearance.copyWith(fontSize: size);
    notifyListeners();
  }

  Future<void> persistAppearance() async {
    await store.saveAppearanceJson(appearance.toJson());
    _markSyncDirty();
  }

  Future<void> setApiKey(String key) async {
    apiKey = key.trim();
    await store.saveApiKey(apiKey);
    _markSyncDirty();
    notifyListeners();
  }

  Future<void> setZhipuApiKey(String key) async {
    zhipuApiKey = key.trim();
    await store.saveZhipuApiKey(zhipuApiKey);
    _markSyncDirty();
    notifyListeners();
  }

  Future<void> setDeepgramApiKey(String key) async {
    deepgramApiKey = key.trim();
    await store.saveDeepgramApiKey(deepgramApiKey);
    _markSyncDirty();
    notifyListeners();
  }

  Future<void> setPrimaryEngine(TranslationEngine engine) async {
    primaryEngine = engine;
    await store.savePrimaryEngineId(engine.id);
    _markSyncDirty();
    notifyListeners();
  }

  // ---------- 云端账号：同步与中转（M18） ----------

  /// 同步范围内的本地改动统一走这里：把版本戳顶到当前时间并
  /// 防抖推送。应用云端数据期间（_applyingSync）跳过，理由见
  /// _applyingSync 字段说明。
  void _markSyncDirty() {
    if (_applyingSync) return;
    syncUpdatedAt = DateTime.now().millisecondsSinceEpoch;
    unawaited(store.saveSyncUpdatedAt(syncUpdatedAt));
    _scheduleSyncPush();
  }

  /// 改动后 2 秒防抖推送：连续改设置只推最后一版。
  void _scheduleSyncPush() {
    if (!cloudLoggedIn || _cloudKeyBytes == null) return;
    _syncPushTimer?.cancel();
    _syncPushTimer = Timer(const Duration(seconds: 2), () {
      unawaited(_pushSync());
    });
  }

  /// 云端客户端的统一构建点：地址/令牌/手填代理一处带齐，
  /// auth/sync/tts 中转所有请求都从这里出（代理对全部生效）。
  CloudClient _cloudClient({String? baseUrl, String token = ''}) =>
      CloudClient(
        baseUrl: baseUrl ?? cloudServerUrl,
        token: token,
        proxy: cloudProxy,
      );

  /// 中转朗读的挂载状态跟登录态走：登录后 Deepgram 路先走自家
  /// 服务器（relayFetch 现读当前地址/令牌/Key），退出即摘掉。
  void _refreshRelay() {
    if (cloudLoggedIn) {
      deepgramService.relayFetch =
          (text) => _cloudClient(token: cloudToken)
              .fetchTtsAudio(text, deepgramApiKey);
    } else {
      deepgramService.relayFetch = null;
    }
  }

  /// 手填代理（云端账号卡片）：原始字符串原样存，解析在请求时做；
  /// 改完立刻对中转朗读生效（同步/登录下次请求自动带上）。
  Future<void> setCloudProxy(String v) async {
    cloudProxy = v.trim();
    await store.saveCloudProxy(cloudProxy);
    _refreshRelay();
    notifyListeners();
  }

  Future<void> setCloudServerUrl(String url) async {
    cloudServerUrl = url.trim().isEmpty ? defaultCloudServerUrl : url.trim();
    await store.saveCloudSession(
      serverUrl: cloudServerUrl,
      username: cloudUsername,
      token: cloudToken,
      saltB64: _cloudSalt == null ? '' : base64Encode(_cloudSalt!),
      keyB64: _cloudKeyBytes == null ? '' : base64Encode(_cloudKeyBytes!),
    );
    _refreshRelay();
    notifyListeners();
  }

  /// 同步 payload 的明文形态（加密在 cloud_sync.dart）：
  /// 设置（含三个 API Key）+ 收藏（生词/文章/句子）。
  Map<String, dynamic> buildSyncPayload() => {
        'settings': {
          'deepseek_api_key': apiKey,
          'zhipu_api_key': zhipuApiKey,
          'deepgram_api_key': deepgramApiKey,
          'primary_engine': primaryEngine.id,
          'appearance': appearance.toJson(),
          'tts_rate': ttsRate,
          'tts_pitch': ttsPitch,
          'tts_voice': ttsVoiceName,
          'highlight_favs': highlightFavs,
          'auto_speak_word': autoSpeakWord,
          'feed_url': feedUrl,
        },
        'favourites': {
          'words': favWordList.map((f) => f.toJson()).toList(),
          'articles': favArticles.toList(),
          'sentences': favSentences.map((f) => f.toJson()).toList(),
        },
      };

  /// 把一份云端 payload 应用到本地：设置逐项走现成 setter 落盘，
  /// 三类收藏整体替换。只在云端版本戳更新时调用。
  Future<void> applySyncPayload(Map<String, dynamic> payload) async {
    _applyingSync = true;
    try {
      final s = payload['settings'];
      if (s is Map) {
        final settings = s.cast<String, dynamic>();
        await setApiKey((settings['deepseek_api_key'] as String?) ?? '');
        await setZhipuApiKey((settings['zhipu_api_key'] as String?) ?? '');
        await setDeepgramApiKey(
            (settings['deepgram_api_key'] as String?) ?? '');
        final engineId = settings['primary_engine'] as String?;
        if (engineId != null) {
          await setPrimaryEngine(TranslationEngine.fromId(engineId));
        }
        final ap = settings['appearance'];
        if (ap is Map) {
          appearance = AppAppearance.fromJson(ap.cast<String, dynamic>());
          _persistAppearance();
        }
        final rate = (settings['tts_rate'] as num?)?.toDouble();
        if (rate != null) await setTtsRate(rate);
        final pitch = (settings['tts_pitch'] as num?)?.toDouble();
        if (pitch != null) await setTtsPitch(pitch);
        await setTtsVoiceName((settings['tts_voice'] as String?) ?? '');
        await setHighlightFavs(settings['highlight_favs'] as bool? ?? true);
        await setAutoSpeakWord(settings['auto_speak_word'] as bool? ?? false);
        await setFeedUrl((settings['feed_url'] as String?) ?? '');
      }
      final f = payload['favourites'];
      if (f is Map) {
        final favs = f.cast<String, dynamic>();
        favWordMap.clear();
        final words = favs['words'];
        if (words is List) {
          for (final w in words.whereType<Map<String, dynamic>>()) {
            try {
              final fav = WordFav.fromJson(w);
              favWordMap[fav.lemma] = fav;
            } catch (_) {
              // 单条坏数据跳过，别拖垮整份收藏。
            }
          }
        }
        _persistWords();
        final articles = favs['articles'];
        favArticles
          ..clear()
          ..addAll(articles is List
              ? articles.whereType<String>()
              : const <String>[]);
        unawaited(store.saveArticleFavs(favArticles.toList()));
        favSentences.clear();
        final sentences = favs['sentences'];
        if (sentences is List) {
          for (final item in sentences.whereType<Map<String, dynamic>>()) {
            try {
              favSentences.add(SentenceFav.fromJson(item));
            } catch (_) {
              // 同上：单条跳过。
            }
          }
        }
        unawaited(store.saveSentenceFavs(favSentences));
      }
    } finally {
      _applyingSync = false;
    }
    notifyListeners();
  }

  Future<void> _noteSyncSuccess() async {
    cloudLastSyncAt = DateTime.now().millisecondsSinceEpoch;
    await store.saveCloudLastSyncAt(cloudLastSyncAt);
  }

  /// 把本地 payload 加密推上云端。失败不回滚本地（本地是主本），
  /// 但把失败细节记进 cloudErrorDetail 给设置页看（0.9.16 诊断）。
  Future<void> _pushSync() async {
    final key = _cloudKeyBytes;
    final salt = _cloudSalt;
    if (!cloudLoggedIn || key == null || salt == null) return;
    try {
      final blob = await SyncCrypto.encryptBytes(key, salt, buildSyncPayload());
      final client = _cloudClient(token: cloudToken);
      final stored = await client.pushSync(blob, syncUpdatedAt);
      if (stored > syncUpdatedAt) {
        // 本地这版被 LWW 拒收（另一台设备先推了更新的）：只对齐
        // 版本戳，内容差异留给下一次拉取按 LWW 裁决，不回滚本地。
        syncUpdatedAt = stored;
        await store.saveSyncUpdatedAt(stored);
      }
      cloudErrorDetail = null;
      await _noteSyncSuccess();
      notifyListeners();
    } on CloudException catch (e) {
      cloudErrorDetail = e.detail;
      notifyListeners();
    } catch (_) {
      // 其他失败同样不打扰使用：下次改动/启动还会再试。
    }
  }

  /// 启动时拉一次 + 设置页「立即同步」：按版本戳裁决方向。
  /// 网络失败不回滚本地，但把失败细节记进 cloudErrorDetail
  /// 给设置页看（0.9.16 诊断）；云端数据解不开时记 cloudError，
  /// 本地数据不动。
  Future<void> cloudSyncNow() async {
    if (!cloudLoggedIn || _cloudKeyBytes == null) return;
    final client = _cloudClient(token: cloudToken);
    try {
      final r = await client.fetchSync();
      cloudErrorDetail = null;
      if (r.blob.isEmpty) {
        if (syncUpdatedAt > 0) await _pushSync();
        return;
      }
      final decision = decideSync(
        localUpdatedAt: syncUpdatedAt,
        remoteUpdatedAt: r.updatedAt,
        hasRemoteBlob: true,
      );
      if (decision == SyncDecision.applyRemote) {
        final payload = await SyncCrypto.decryptBytes(_cloudKeyBytes!, r.blob);
        await applySyncPayload(payload);
        syncUpdatedAt = r.updatedAt;
        await store.saveSyncUpdatedAt(r.updatedAt);
        await _noteSyncSuccess();
        notifyListeners();
      } else if (decision == SyncDecision.pushLocal) {
        await _pushSync();
      } else {
        await _noteSyncSuccess();
        notifyListeners();
      }
    } on SyncDecryptException {
      cloudError = '云端数据解不开（密码与云端数据不匹配），本地数据未改动';
      cloudErrorDetail = null;
      notifyListeners();
    } on CloudException catch (e) {
      // 同步没通：人话 + 诊断细节都记下，设置页能看到真因。
      cloudError = '同步失败，连不上服务器';
      cloudErrorDetail = e.detail;
      notifyListeners();
    } catch (_) {
      // 其他失败不打扰使用：离线优先，本地照常用。
    }
  }

  /// 登录/注册云端账号：成功返回 null，失败返回给用户看的人话。
  /// 服务器口径是首次登录即注册并设密码。这里的顺序是：
  /// /auth 拿令牌 -> 拉云端 blob -> 有 blob 就按信封里的盐用
  /// 输入密码派生密钥试解密（解不开 = 这份云端数据不是这个
  /// 密码加密的：不落会话、本地数据原样不动、明确报错）；
  /// 版本戳更新的一方赢；最后落会话并挂上中转朗读。
  Future<String?> cloudLogin(String username, String password) async {
    final name = username.trim();
    if (name.isEmpty || password.isEmpty) return '用户名和密码都要填';
    cloudError = null;
    cloudErrorDetail = null;
    // 非 final：连接层失败时会在 catch 里换备用地址再赋值一次。
    String token;
    try {
      token = await _cloudClient().auth(name, password);
    } on CloudException catch (e) {
      if (!isConnectionLevelFailure(e)) {
        // 服务器明确回话了（如 401）：换地址也是同一台，没意义。
        cloudError =
            e.statusCode == 401 ? '用户名或密码不对' : '连不上服务器，检查网络或服务器地址';
        cloudErrorDetail = e.detail;
        notifyListeners();
        return cloudError;
      }
      // 连接层失败（压根没连上）：已知地址之间自动换一个重试，
      // 成功就把能通的地址落盘（0.9.16 连通性修复）。
      final alt = alternateCloudServerUrl(cloudServerUrl);
      if (alt == null) {
        cloudError = '连不上服务器，检查网络或服务器地址';
        cloudErrorDetail = e.detail;
        notifyListeners();
        return cloudError;
      }
      try {
        token = await _cloudClient(baseUrl: alt).auth(name, password);
      } on CloudException catch (e2) {
        cloudError = '连不上服务器，检查网络或服务器地址';
        cloudErrorDetail =
            '$cloudServerUrl → ${e.detail ?? e}\n$alt → ${e2.detail ?? e2}';
        notifyListeners();
        return cloudError;
      }
      cloudServerUrl = alt;
    }
    final authed = _cloudClient(token: token);
    var blob = '';
    var remoteAt = 0;
    var hasRemote = false;
    try {
      final r = await authed.fetchSync();
      blob = r.blob;
      remoteAt = r.updatedAt;
      hasRemote = blob.isNotEmpty;
    } catch (_) {
      // 拉不到云端数据：当作云端还没有，登录后把本地推上去。
    }
    final List<int> salt;
    final List<int> keyBytes;
    var appliedRemote = false;
    if (hasRemote) {
      final envSalt = SyncCrypto.envelopeSalt(blob);
      if (envSalt == null) {
        cloudError = '云端数据格式不对，本地数据未改动';
        cloudErrorDetail = null;
        notifyListeners();
        return cloudError;
      }
      salt = envSalt;
      keyBytes = await SyncCrypto.deriveKeyBytes(password, salt);
      final Map<String, dynamic> payload;
      try {
        payload = await SyncCrypto.decryptBytes(keyBytes, blob);
      } on SyncDecryptException {
        cloudError = '云端数据解不开（密码与云端数据不匹配），本地数据未改动';
        cloudErrorDetail = null;
        notifyListeners();
        return cloudError;
      }
      if (decideSync(
            localUpdatedAt: syncUpdatedAt,
            remoteUpdatedAt: remoteAt,
            hasRemoteBlob: true,
          ) ==
          SyncDecision.applyRemote) {
        await applySyncPayload(payload);
        syncUpdatedAt = remoteAt;
        await store.saveSyncUpdatedAt(remoteAt);
        appliedRemote = true;
      }
    } else {
      salt = SyncCrypto.newSalt();
      keyBytes = await SyncCrypto.deriveKeyBytes(password, salt);
    }
    cloudUsername = name;
    cloudToken = token;
    _cloudSalt = salt;
    _cloudKeyBytes = keyBytes;
    await store.saveCloudSession(
      serverUrl: cloudServerUrl,
      username: name,
      token: token,
      saltB64: base64Encode(salt),
      keyB64: base64Encode(keyBytes),
    );
    _refreshRelay();
    if (appliedRemote) {
      await _noteSyncSuccess();
    } else {
      await _pushSync();
    }
    notifyListeners();
    return null;
  }

  /// 退出登录：只清会话五件套，收藏/设置等本地数据一概不动。
  Future<void> cloudLogout() async {
    _syncPushTimer?.cancel();
    cloudToken = '';
    cloudUsername = '';
    _cloudKeyBytes = null;
    _cloudSalt = null;
    cloudLastSyncAt = 0;
    cloudError = null;
    cloudErrorDetail = null;
    await store.clearCloudSession();
    _refreshRelay();
    notifyListeners();
  }

  /// 收藏/取消单词。收藏时把词条全字段（音标/词性/释义/可数性/词形/衍生词）
  /// 从 [entry] 快照进记录，生词本不依赖词典资产也能完整展示；
  /// origin 缺省时只记原形与日期（例如从生词本衍生词点进来）。
  void toggleWord(String lemma, {WordOrigin? origin, DictEntry? entry}) {
    if (favWordMap.containsKey(lemma)) {
      favWordMap.remove(lemma);
    } else {
      favWordMap[lemma] = WordFav(
        lemma: lemma,
        phonetic: entry?.phonetic,
        pos: entry?.pos ?? const [],
        gloss: entry?.translation,
        // 可数性快照的是展示文案（M7）：无确切数据或标注存疑时为 null，
        // 生词本与导出都不会把存疑结论当事实展示（不编造）。
        countability: entry?.countabilityLabel,
        forms: entry?.forms ?? const {},
        derivatives: entry?.derivatives ?? const [],
        // 分层快照（M11）：生词本/复习按它分类；没走词条收藏的
        // （entry 为 null）留空，展示时按现词典回填（见 WordFav）。
        tier: entry?.tier,
        articleId: origin?.articleId,
        articleTitle: origin?.articleTitle,
        para: origin?.para,
        date: _today(),
      );
    }
    _persistWords();
    _markSyncDirty();
    notifyListeners();
  }

  void toggleArticle(String id) {
    favArticles.contains(id) ? favArticles.remove(id) : favArticles.add(id);
    unawaited(store.saveArticleFavs(favArticles.toList()));
    _markSyncDirty();
    notifyListeners();
  }

  void markRead(String id) {
    if (readArticles.add(id)) {
      unawaited(store.saveReadArticles(readArticles.toList()));
      notifyListeners();
    }
  }

  // ---------- 阅读进度（M10） ----------

  /// 某篇文章的历史最高进度百分比（0 = 没读过）。
  int progressFor(Article a) => readProgress[a.dedupeKey] ?? 0;

  /// 某篇文章的阅读状态（推导规则见 progress.dart）。
  ReadingStatus statusFor(Article a) => readingStatusFor(
        markedRead: readArticles.contains(a.id),
        progressPercent: progressFor(a),
      );

  /// 记一次进度（[ratio] = 当前滚动/朗读比例 0.0–1.0）：只涨不跌。
  /// 滚动/朗读过程中高频调用，只改内存不落盘不通知（徽标在页面
  /// 切回来时靠 [persistProgress] 的通知统一刷新）；返回是否有变化。
  bool recordProgress(Article a, double ratio) {
    final pct = progressPercentFromRatio(ratio);
    final key = a.dedupeKey;
    if (pct <= (readProgress[key] ?? 0)) return false;
    readProgress[key] = pct;
    return true;
  }

  /// 把进度表落盘并通知一次（阅读页退出/滚动停止/朗读暂停时调用）。
  /// M10b 起连滚动位置表一起落盘（同一次 flush 时机，口径一致）；
  /// M21 起再连朗读进度表一起（朗读页的暂停/退出走的也是这里）。
  Future<void> persistProgress() async {
    await store.saveReadProgress(readProgress);
    await store.saveReadOffsets(readOffsets);
    await store.saveListenProgress(listenProgress);
    notifyListeners();
  }

  /// 某篇文章的朗读存档点；没存过返回 null（与存了开头区分：
  /// 开头是 ListenProgress(0, 0, 0)，null 是「从没听过这篇」）。
  ListenProgress? listenProgressFor(Article a) =>
      listenProgress[a.dedupeKey];

  /// 记一次朗读位置（朗读页在范围/分段事件、切段、跳转时高频调用）：
  /// 只改内存不落盘不通知，落盘时机与阅读进度一致（[persistProgress]）。
  /// 不调 _markSyncDirty：朗读进度不进云端同步（见 [listenProgress]）。
  void recordListenProgress(Article a, ListenProgress point) {
    listenProgress[a.dedupeKey] = point;
  }

  /// 清掉一篇文章的朗读存档（一篇听到结尾时调用，朗读页收尾处）：
  /// 下次进朗读页从头开始。只改内存，落盘随 [persistProgress]。
  void clearListenProgress(Article a) {
    listenProgress.remove(a.dedupeKey);
  }

  /// 某篇文章上次的滚动像素偏移；没存过返回 null（与存了 0 区分：
  /// 0 是「停在开头」，null 是「从没读过」）。
  int? scrollOffsetFor(Article a) => readOffsets[a.dedupeKey];

  /// 记一次滚动位置（像素）。滚动中高频调用，只改内存，
  /// 落盘时机与进度表一致（[persistProgress]）。
  void recordScrollOffset(Article a, int pixels) {
    readOffsets[a.dedupeKey] = pixels < 0 ? 0 : pixels;
  }

  // ---------- 朗读设置（M10） ----------

  Future<void> setTtsRate(double rate) async {
    ttsRate = rate.clamp(0.5, 2.0);
    await store.saveTtsRate(ttsRate);
    _markSyncDirty();
    notifyListeners();
  }

  Future<void> setTtsPitch(double pitch) async {
    ttsPitch = pitch.clamp(0.5, 2.0);
    await store.saveTtsPitch(ttsPitch);
    _markSyncDirty();
    notifyListeners();
  }

  Future<void> setTtsVoiceName(String name) async {
    ttsVoiceName = name;
    await store.saveTtsVoiceName(name);
    _markSyncDirty();
    notifyListeners();
  }

  // ---------- 收藏标注（M13） ----------

  Future<void> setHighlightFavs(bool v) async {
    highlightFavs = v;
    await store.saveHighlightFavs(v);
    _markSyncDirty();
    notifyListeners();
  }

  // ---------- 查词自动朗读（M15） ----------

  Future<void> setAutoSpeakWord(bool v) async {
    autoSpeakWord = v;
    await store.saveAutoSpeakWord(v);
    _markSyncDirty();
    notifyListeners();
  }

  // ---------- 句子收藏 ----------

  /// 某位置的句子是否已收藏（选句操作条上星标的状态来源）。
  bool isSentenceFaved(String articleId, int para, WordRange range) {
    return favSentences.any((f) =>
        f.articleId == articleId &&
        f.para == para &&
        f.startWord == range.start &&
        f.endWord == range.end);
  }

  /// 收藏/取消一句：已在同一位置收藏过就移除，没有就新增（日期记今天）。
  /// 返回操作后这句是否处于已收藏状态。
  bool toggleSentenceFav(SentenceFav fav) {
    final idx = favSentences.indexWhere((f) => f.sameSpot(fav));
    if (idx >= 0) {
      favSentences.removeAt(idx);
      unawaited(store.saveSentenceFavs(favSentences));
      _markSyncDirty();
      notifyListeners();
      return false;
    }
    favSentences.add(fav);
    unawaited(store.saveSentenceFavs(favSentences));
    _markSyncDirty();
    notifyListeners();
    return true;
  }

  /// 删除一条句子收藏（句子收藏页用）。
  void removeSentenceFav(SentenceFav fav) {
    final idx = favSentences.indexWhere((f) => f.sameSpot(fav));
    if (idx < 0) return;
    favSentences.removeAt(idx);
    unawaited(store.saveSentenceFavs(favSentences));
    _markSyncDirty();
    notifyListeners();
  }

  // ---------- 句子分析 ----------

  /// 查缓存里的分析（不发请求）；没有返回 null。
  SentenceAnalysis? analysisFor(String sentence) {
    final hit = sentenceAnalyses[sentenceAnalysisKey(sentence)];
    final raw = hit?['raw'] as String?;
    if (raw == null || raw.isEmpty) return null;
    return parseSentenceAnalysis(raw,
        engineId: (hit?['engine'] as String?) ?? '');
  }

  /// 分析一句：先查缓存，缓存没有才走双引擎（主引擎先上，失败自动切
  /// 备用，与段落翻译同一套服务）；成功后落缓存，同句不重复请求。
  /// 两个 Key 都没填时服务层抛 TranslationError，界面提示去设置页。
  Future<SentenceAnalysis> analyzeSentence(String sentence) async {
    final cached = analysisFor(sentence);
    if (cached != null) return cached;
    final outcome = await translationService.analyzeSentence(
      sentence: sentence,
      primary: primaryEngine,
      deepseekKey: apiKey,
      zhipuKey: zhipuApiKey,
    );
    sentenceAnalyses[sentenceAnalysisKey(sentence)] = {
      'raw': outcome.text,
      'ts': DateTime.now().millisecondsSinceEpoch,
      'engine': outcome.engine.id,
    };
    await store.saveSentenceAnalyses(sentenceAnalyses);
    notifyListeners();
    return parseSentenceAnalysis(outcome.text, engineId: outcome.engine.id);
  }

  /// 清空句子分析缓存（设置页）。返回清掉的条数。
  Future<int> clearSentenceAnalyses() async {
    final n = sentenceAnalyses.length;
    sentenceAnalyses.clear();
    await store.saveSentenceAnalyses(sentenceAnalyses);
    notifyListeners();
    return n;
  }

  // ---------- AI 单词补全（M5 阶段 D） ----------

  /// 查缓存里的补全（不发请求）；没有返回 null。
  WordCompletion? wordCompletionFor(String lemma) {
    final hit = wordCompletions[lemma];
    final raw = hit?['raw'] as String?;
    if (raw == null || raw.isEmpty) return null;
    return parseWordCompletion(raw, engineId: (hit?['engine'] as String?) ?? '');
  }

  /// 补全一个词：先查缓存，缓存没有才走双引擎（与翻译/分析同一套
  /// 服务）；成功后落缓存，同词不重复请求。两个 Key 都没填时服务层
  /// 抛 TranslationError，界面提示去设置页。
  Future<WordCompletion> fetchWordCompletion(DictEntry entry) async {
    final cached = wordCompletionFor(entry.word);
    if (cached != null) return cached;
    final outcome = await translationService.completeWord(
      word: entry.word,
      context: '音标：${entry.phonetic}\n词性：${entry.pos.join(' ')}\n'
          '词典释义：${entry.translation}'
          '${entry.definition.isEmpty ? '' : '\n英文释义：${entry.definition}'}',
      primary: primaryEngine,
      deepseekKey: apiKey,
      zhipuKey: zhipuApiKey,
    );
    wordCompletions[entry.word] = {
      'raw': outcome.text,
      'ts': DateTime.now().millisecondsSinceEpoch,
      'engine': outcome.engine.id,
    };
    await store.saveWordCompletions(wordCompletions);
    notifyListeners();
    return parseWordCompletion(outcome.text, engineId: outcome.engine.id);
  }

  // ---------- AI 未收录词查询（M15） ----------

  /// 查缓存里的 AI 释义（不发请求）；没有返回 null。
  /// [forSentence] 给出时还会校验缓存里的句子与它一致——语境义
  /// 只对查询时那一句算数；基本义不挑句子，命中即返回（此时
  /// 返回结果的 contextual 仍是旧句子的，界面靠 sentence 一起
  /// 校验，见 [aiWordSentenceFor]）。
  AiWordMeaning? aiWordMeaningFor(String word) {
    final hit = aiWordMeanings[word.toLowerCase()];
    final raw = hit?['raw'] as String?;
    if (raw == null || raw.isEmpty) return null;
    return parseAiWordMeaning(raw, engineId: (hit?['engine'] as String?) ?? '');
  }

  /// 缓存里这条释义是结合哪句查的（没缓存返回 null）。
  String? aiWordSentenceFor(String word) =>
      aiWordMeanings[word.toLowerCase()]?['sentence'] as String?;

  /// 查一个词/短语：缓存有且（没给句子或句子一致）直接用缓存；
  /// 否则走双引擎查一次并落缓存。[force] 跳过缓存直查（M16：旧缓存
  /// 缺成分作用块、要按同句重查补上时用）。两个 Key 都没填时抛
  /// TranslationError，界面提示去设置页。
  Future<AiWordMeaning> fetchAiWordMeaning(String word,
      {String sentence = '', bool force = false}) async {
    final key = word.toLowerCase();
    final cached = aiWordMeaningFor(word);
    if (!force &&
        cached != null &&
        (sentence.isEmpty || aiWordSentenceFor(word) == sentence)) {
      return cached;
    }
    final outcome = await translationService.explainWord(
      word: word,
      sentence: sentence,
      primary: primaryEngine,
      deepseekKey: apiKey,
      zhipuKey: zhipuApiKey,
    );
    aiWordMeanings[key] = {
      'raw': outcome.text,
      'ts': DateTime.now().millisecondsSinceEpoch,
      'engine': outcome.engine.id,
      'sentence': sentence,
    };
    await store.saveAiWordMeanings(aiWordMeanings);
    notifyListeners();
    return parseAiWordMeaning(outcome.text, engineId: outcome.engine.id);
  }

  // ---------- AI 辅助找词（M23） ----------

  /// 把中文意思/英文残片/模糊描述交给 AI 推荐候选词。不落缓存：
  /// 查询千变万化、单次成本极低，缓存命中率不值得一套失效逻辑。
  /// 两个 Key 都没填时抛 TranslationError，界面提示去设置页。
  Future<List<AiWordSuggestion>> fetchAiWordSuggestions(String query) async {
    final outcome = await translationService.suggestWords(
      query: query,
      primary: primaryEngine,
      deepseekKey: apiKey,
      zhipuKey: zhipuApiKey,
    );
    return parseAiWordSuggestions(outcome.text);
  }

  // ---------- 生词复习 ----------

  /// 今天到期的收藏词（新收藏无记录也算到期），按收藏日期倒序。
  List<WordFav> dueReviewWords() {
    final today = _today();
    return favWordList
        .where((w) => reviewIsDue(reviewRecords[w.lemma], today))
        .toList();
  }

  int get dueReviewCount => dueReviewWords().length;

  /// 给一个词评档（0 不认识 / 1 模糊 / 2 认识），排期规则见 review.dart。
  void gradeWord(String lemma, int grade) {
    reviewRecords[lemma] =
        applyReviewGrade(reviewRecords[lemma], grade, _today());
    unawaited(store.saveReviewRecords(reviewRecords));
    notifyListeners();
  }

  // ---------- 阅读统计 ----------

  /// 往今天账上记 [seconds] 秒阅读时长（阅读页计时器调用）。
  /// [notify] = false 时只记账不通知：页面 dispose 里结清时长时用——
  /// 那一刻组件树正处于锁定/卸载阶段，通知会撞框架断言；订阅方靠
  /// 同一 dispose 里 persistProgress 的异步通知统一刷新即可。
  void addReadingSeconds(int seconds, {bool notify = true}) {
    if (seconds <= 0) return;
    final updated = stats.addReadingSeconds(readingLog, _today(), seconds);
    readingLog
      ..clear()
      ..addAll(updated);
    unawaited(store.saveReadingLog(readingLog));
    if (notify) notifyListeners();
  }

  int get todayReadingMinutes =>
      stats.secondsToMinutes(stats.readingSecondsOn(readingLog, _today()));

  int get weekReadingMinutes => stats.secondsToMinutes(
      stats.readingSecondsThisWeek(readingLog, DateTime.now()));

  int get readingStreakDays =>
      stats.readingStreakDays(readingLog, DateTime.now());

  String? translationFor(String articleId, int para) {
    final hit = translations[translationKey(articleId, para)];
    final text = hit?['text'] as String?;
    return (text == null || text.isEmpty) ? null : text;
  }

  /// 某段缓存译文实际用的引擎展示名（界面角落小字标注用）。
  /// 老缓存（M3 时期）没有 engine 字段，返回 null，界面就不标注，不编造。
  String? translationEngineLabelFor(String articleId, int para) {
    final hit = translations[translationKey(articleId, para)];
    final id = hit?['engine'] as String?;
    if (id == null) return null;
    return TranslationEngine.fromId(id).label;
  }

  /// 翻一段：先查缓存，缓存没有才走双引擎服务（主引擎先翻，失败自动
  /// 切备用引擎）；成功后写入缓存并持久化，缓存里同时记下实际用的引擎。
  /// 缓存键不带引擎维度：同一段只存一份译文，谁翻的记在值里——
  /// 两家译文质量差异不大，不值得为换引擎再花一次钱重翻。
  /// [force] = true 时跳过缓存强制重翻并覆盖（M10 段落菜单「重新翻译」）；
  /// 重翻失败时旧缓存原样保留（下面的写入只在成功后发生）。
  /// 两个 Key 都没填时服务层抛 TranslationError，由界面提示去设置页。
  Future<String> translateParagraph(
      String articleId, int para, String text,
      {bool force = false}) async {
    final cached = translationFor(articleId, para);
    if (cached != null && !force) return cached;
    final outcome = await translationService.translate(
      paragraph: text,
      primary: primaryEngine,
      deepseekKey: apiKey,
      zhipuKey: zhipuApiKey,
    );
    translations[translationKey(articleId, para)] = {
      'text': outcome.text,
      'ts': DateTime.now().millisecondsSinceEpoch,
      'engine': outcome.engine.id,
    };
    await store.saveTranslations(translations);
    notifyListeners();
    return outcome.text;
  }

  /// 清空译文缓存（设置页）。返回清掉的条数。
  Future<int> clearTranslations() async {
    final n = translations.length;
    translations.clear();
    await store.clearTranslations();
    notifyListeners();
    return n;
  }

  Future<void> setFeedUrl(String url) async {
    feedUrl = url.trim();
    await store.saveFeedUrl(feedUrl);
    _markSyncDirty();
    notifyListeners();
  }

  /// 启动时调用：把上次缓存的远程每日数据先顶上（不等网络），
  /// 今天的数据是否要联网补拉由 checkDailyFeed 接着判断。
  /// 返回是否用上了缓存。
  Future<bool> applyCachedFeed(DataService data) async {
    final raw = await store.loadFeedCacheRaw();
    if (raw == null) return false;
    final feed = parseDailyFeed(raw);
    if (feed == null) return false;
    data.articles = feed.articles;
    feedSource = 'remote';
    feedLoadedDate = feed.date ?? store.feedFetchedDate;
    mergeIntoLibrary(feed.articles);
    return true;
  }

  /// 打开 App 补拉：今天还没成功拉过、或手动强制刷新时才联网。
  /// 成功 → 换上新文章并落缓存；失败 → 保持现状（缓存或内置样例），
  /// 只更新状态文案，绝不清空列表。后台定时不可靠（HyperOS 杀后台），
  /// 本方法是每日更新的唯一保证路径，所以 HomePage 打开时就会触发一次。
  Future<void> checkDailyFeed(DataService data, {bool force = false}) async {
    if (feedChecking) return;
    final today = feedTodayString();
    if (!force &&
        !feedNeedsFetch(lastFetchedDate: store.feedFetchedDate, today: today) &&
        feedSource == 'remote') {
      // 今天已经拉到并且正在用；归档补库仍可能欠着（比如刚装新版），
      // 顺手补一次（一天最多一次，见 _maybeMergeArchive）。
      await _maybeMergeArchive();
      return;
    }
    if (feedUrl.isEmpty) {
      feedMessage = '未设置每日数据源，当前显示内置样例（到「我的」里填每日 JSON 地址后，打开 App 会自动补拉）';
      notifyListeners();
      return;
    }
    feedChecking = true;
    notifyListeners();
    try {
      final raw = await feedFetcher.fetch(Uri.parse(feedUrl));
      final feed = parseDailyFeed(raw);
      if (feed == null) throw FeedError('每日数据源内容格式不对');
      await store.saveFeedCacheRaw(raw);
      await store.saveFeedFetchedDate(today);
      data.articles = feed.articles;
      feedSource = 'remote';
      feedLoadedDate = feed.date ?? today;
      // 新文章追加进文章库长期保留（判重在 merge 里做），今日页换新
      // 不影响库和收藏。
      mergeIntoLibrary(feed.articles);
      feedMessage = '今日文章已更新，共 ${feed.articles.length} 篇';
      await _maybeMergeArchive();
    } catch (e) {
      feedMessage =
          feedSource == 'remote' ? '刷新失败，正在显示上次拉到的文章' : '刷新失败，正在显示内置样例';
    } finally {
      feedChecking = false;
      notifyListeners();
    }
  }

  /// 文章归档补库（M16）：数据源同目录留了一份最近两周的文章归档
  /// （archive.json）。本地文章库万一丢失（状态文件损坏、重装），
  /// 打开 App 时从归档把旧文章补回来；只合进文章库，不动今日页。
  /// 一天最多拉一次；拉不到静默，下次打开再试，不打扰用户。
  Future<void> _maybeMergeArchive() async {
    final today = feedTodayString();
    if (store.archiveFetchedDate == today) return;
    final url = archiveUrlFor(feedUrl);
    if (url == null) return;
    try {
      final raw = await feedFetcher.fetch(Uri.parse(url));
      final feed = parseDailyFeed(raw);
      if (feed == null) return;
      mergeIntoLibrary(feed.articles);
      await store.saveArchiveFetchedDate(today);
    } catch (_) {
      // 归档是增益项，失败不提示。
    }
  }
}

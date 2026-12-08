import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';

import '../appearance.dart';
import '../fav_highlight.dart';
import '../feed.dart';
import '../models.dart';
import '../phrases.dart';
import '../progress.dart';
import '../sentence.dart';
import '../services.dart';
import '../state.dart';
import '../store.dart';
import '../translation.dart';
import '../widgets/analysis_sheet.dart';
import '../widgets/cover_image.dart';
import '../widgets/number_sheet.dart';
import '../widgets/phrase_sheet.dart';
import '../widgets/word_sheet.dart';
import 'listen_page.dart';

/// 标题的「段落」标识（M10）：标题接入点词/选句后需要一个不与正文
/// 段号（0 起）冲突的 para 值。正文翻译缓存键是 (文章, para)，
/// 标题不翻译、永不进翻译缓存；句子收藏用它定位标题句，
/// 跳回时 initialPara == kTitlePara 表示定位标题（见 ReaderPage）。
const int kTitlePara = -2;

/// 阅读页：按段排版，每个单词可点。
/// 点击反馈：被点词立刻高亮（底色+加粗+主色），弹窗自底部滑入；
/// 字体/主题在设置页统一调（M5 阶段 B）；滑到底自动记为已读。
/// 位置恢复（M10b）：退出时记下滚动像素位置，重进同一篇自动滑回
/// 上次读到的地方（进度 2%–98% 且未读完时；从收藏跳回带 initialPara
/// 的不恢复，显式定位优先）。
///
/// 选句（M3d，M10 调整分工）：长按段落——按住拖动 = 进选句模式
/// （长按命中的词为锚点，拖动或进入后点按其他词扩/缩范围，词级）；
/// 长按不拖动松手 = 段落菜单（翻译本段/收起译文/重新翻译/选句）。
/// 选中词是另一种高亮色；底部悬浮操作条提供收藏/复制/分析/取消。
/// 标题（M10）同款接入点词与选句，只是没有段落翻译，长按松手直接进选句。
/// 手势区分：点按走单词 token 上的 TapGestureRecognizer（抬手即触发），
/// 长按走包住整段的 LongPressGestureRecognizer（按满时长才赢下手势竞技场，
/// 此时点按识别器被否决）——两套识别器在 Flutter 手势竞技场里天然互斥，
/// 不会同时触发。普通点按单词仍走单词弹窗，选句模式下点按同段的词
/// 改为扩选（见 _onWordTap）。
class ReaderPage extends StatefulWidget {
  final Article article;
  final DictionaryService dictService;
  final AppState state;

  /// 从生词本/句子收藏点出处进来时要定位的段落序号；null = 从头读。
  final int? initialPara;

  /// 跳回时要高亮的句子范围（单词序号口径，作用于 [initialPara] 那一段）；
  /// null = 不高亮整句（生词本跳回只定位段落时就是这种）。
  final int? highlightStartWord;
  final int? highlightEndWord;

  const ReaderPage({
    super.key,
    required this.article,
    required this.dictService,
    required this.state,
    this.initialPara,
    this.highlightStartWord,
    this.highlightEndWord,
  });

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> with WidgetsBindingObserver {
  int _selPara = -1;
  int _selWord = -1;

  /// 选句模式：_pickPara < 0 表示不在选句模式；_pickAnchor 是长按锚点词，
  /// _pickRange 是当前选区（单词序号，含两端）。
  int _pickPara = -1;
  int _pickAnchor = -1;
  WordRange? _pickRange;

  bool get _picking => _pickPara != -1 && _pickRange != null;

  /// 段号 → 文本：标题是 kTitlePara，正文是 0 起的段号。
  String _textOfPara(int para) => para == kTitlePara
      ? widget.article.title
      : widget.article.paragraphs[para];

  String get _pickText =>
      _picking ? extractSentenceText(_textOfPara(_pickPara), _pickRange!) : '';

  bool get _pickFaved =>
      _picking &&
      widget.state.isSentenceFaved(widget.article.id, _pickPara, _pickRange!);

  /// 每段一个锚点 Key，供出处回跳/TTS 推进时 ensureVisible 定位。
  late final List<GlobalKey> _paraKeys = List.generate(
    widget.article.paragraphs.length,
    (_) => GlobalKey(),
  );

  // ---- 阅读计时：只计前台可见时间，每 10 秒落账 ----
  final Stopwatch _readWatch = Stopwatch();
  Timer? _flushTimer;

  // ---- 阅读位置恢复（M10b）：退出再进来自动滑回上次位置 ----
  final ScrollController _scrollController = ScrollController();

  /// 顶部细阅读进度条（0.0–1.0）：独立 ValueNotifier 驱动，滚动不触发整页重建。
  final ValueNotifier<double> _scrollProgress = ValueNotifier<double>(0.0);

  /// 恢复跳转进行中：这期间的滚动通知是程序自己 jumpTo 引发的，
  /// 不能当作用户阅读去记进度/标读完（否则一进页面就把进度
  /// 「恢复」成已存值之外的假动作，还可能误标读完）。
  bool _restoring = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _readWatch.start();
    _flushTimer =
        Timer.periodic(const Duration(seconds: 10), (_) => _flushReadingTime());
    final p = widget.initialPara;
    if (p != null && p >= 0 && p < _paraKeys.length) {
      // 首帧渲染完再滚动到目标段（列表这时才有布局信息）。
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToPara(p));
    } else if (p == null) {
      // 普通进入（不是从收藏跳回）：有存过的进度就滑回上次位置。
      // 显式定位（initialPara）优先于恢复，两者不叠加。
      WidgetsBinding.instance.addPostFrameCallback((_) => _restorePosition());
    }
  }

  /// 按存好的进度/像素偏移恢复滚动位置（口径见 progress.dart 的
  /// restoreScrollOffset）。首帧后列表才有 maxScrollExtent，所以
  /// 放在 post-frame 里算；恢复期间置 [_restoring] 拦掉自发通知。
  ///
  /// 重试：ListView 的 maxScrollExtent 在首帧只是按已建孩子估算的，
  /// 目标比估算值大时 jumpTo 会被钳住；跳完下一帧若发现没到位且
  /// 可滚范围又长出来了，就再跳一次（最多 3 次），守卫全程不撤。
  void _restorePosition([int attempt = 0]) {
    if (!mounted || !_scrollController.hasClients) return;
    final st = widget.state;
    final article = widget.article;
    final target = restoreScrollOffset(
      percent: st.progressFor(article),
      savedOffset: st.scrollOffsetFor(article),
      maxExtent: _scrollController.position.maxScrollExtent,
      finished: st.statusFor(article) == ReadingStatus.finished,
    );
    if (target == null || target <= 0) {
      _restoring = false;
      return;
    }
    _restoring = true;
    _scrollController.jumpTo(target);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final pos = _scrollController.position;
      final stillShort = (pos.pixels - target).abs() > 1 &&
          target <= pos.maxScrollExtent + 1;
      if (stillShort && attempt < 2) {
        _restorePosition(attempt + 1);
      } else {
        // jumpTo 的通知在调用内同步派发完；再过一帧才撤守卫，
        // 兜住个别情况下迟到的滚动通知。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _restoring = false;
        });
      }
    });
  }

  @override
  void dispose() {
    // 时长结清走静默记账：dispose 发生在组件树锁定/卸载阶段，
    // 此刻 notifyListeners 会撞框架断言；徽标与统计靠下面
    // persistProgress 的异步通知在卸载完成后统一刷新。
    _flushReadingTime(silent: true);
    _flushTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    // 退出前把最终滚动位置记下（M10b）：下次进来恢复到这里。
    // 只记内存，落盘与进度表同走 persistProgress。
    if (_scrollController.hasClients) {
      widget.state.recordScrollOffset(
          widget.article, _scrollController.offset.round());
    }
    _scrollController.dispose();
    _scrollProgress.dispose();
    // 阅读进度落盘（滚动中只记内存，退出时统一存 + 通知刷新徽标）。
    unawaited(widget.state.persistProgress());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 切后台/锁屏：先结清已读时间再停表，回来再接着计。
    if (state == AppLifecycleState.resumed) {
      if (!_readWatch.isRunning) _readWatch.start();
    } else {
      _flushReadingTime();
      _readWatch.stop();
    }
  }

  void _flushReadingTime({bool silent = false}) {
    if (!_readWatch.isRunning) return;
    final secs = _readWatch.elapsed.inSeconds;
    if (secs > 0) {
      widget.state.addReadingSeconds(secs, notify: !silent);
      _readWatch.reset();
    }
  }

  void _scrollToPara(int p) {
    final ctx = _paraKeys[p].currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOut,
        alignment: 0.12,
      );
    }
  }

  /// 段落翻译的界面状态：已展开的段、正在请求的段、各段最近一次报错。
  final Set<int> _shown = {};
  final Set<int> _loading = {};
  final Map<int, String> _errors = {};

  void _onWordTap(int para, int wordOrdinal, String word) {
    // 选句模式下点按同段的词 = 扩/缩选区，不弹单词弹窗。
    if (_picking && para == _pickPara) {
      setState(() {
        _pickRange = WordRange.fromAnchor(_pickAnchor, wordOrdinal);
      });
      return;
    }
    setState(() {
      _selPara = para;
      _selWord = wordOrdinal;
    });
    // 本句语境（M15）：AI 查未收录词时把整句一起喂过去。
    final paraText = para == kTitlePara
        ? widget.article.title
        : widget.article.paragraphs[para];
    final sentence = extractRangeText(
        paraText, sentenceRangeForWord(paraText, wordOrdinal));
    // 数字 token（M14）不走词典，弹数字卡；其余照旧弹词框。
    // 弹窗关掉（下滑/点遮罩/返回都算）后清掉这个词的高亮（M5 反馈 3）；
    // 叠出的原形/衍生词弹窗关一层不触发——最外层这张的 Future 还没完，
    // 全部关完才清。选句高亮走另一套状态，不受影响。
    final Future<void> sheet = isNumberToken(word)
        ? showNumberCardSheet(context, word)
        : showWordSheet(
            context,
            result: widget.dictService.lookup(word),
            dictService: widget.dictService,
            state: widget.state,
            sentence: sentence,
            origin: WordOrigin(
              articleId: widget.article.id,
              articleTitle: widget.article.title,
              // 标题里点的词没有段号（para=null），生词本出处只显示文章名。
              para: para == kTitlePara ? null : para,
            ),
          );
    sheet.whenComplete(() {
      if (mounted) {
        setState(() {
          _selPara = -1;
          _selWord = -1;
        });
      }
    });
  }

  /// 点中短语（M15）：选句模式下扩选到整段短语；平时弹短语卡
  /// （文中原形 + 意思 + 组成单词可点）。
  void _onPhraseTap(int para, PhraseSpan span) {
    if (_picking && para == _pickPara) {
      setState(() {
        final lo = span.start < _pickAnchor ? span.start : _pickAnchor;
        final hi = span.end > _pickAnchor ? span.end : _pickAnchor;
        _pickRange = WordRange(lo, hi);
      });
      return;
    }
    final paraText = para == kTitlePara
        ? widget.article.title
        : widget.article.paragraphs[para];
    final surface =
        extractRangeText(paraText, WordRange(span.start, span.end));
    final sentence = extractRangeText(
        paraText, sentenceRangeForWord(paraText, span.start));
    showPhraseSheet(
      context,
      surfaceText: surface,
      entry: span.entry,
      dictService: widget.dictService,
      state: widget.state,
      sentence: sentence,
    );
  }

  void _onLongPressWord(int para, int wordOrdinal) {
    setState(() {
      _pickPara = para;
      _pickAnchor = wordOrdinal;
      _pickRange = WordRange(wordOrdinal, wordOrdinal);
    });
  }

  void _onDragWord(int para, int wordOrdinal) {
    if (!_picking || para != _pickPara) return;
    final next = WordRange.fromAnchor(_pickAnchor, wordOrdinal);
    if (next != _pickRange) {
      setState(() => _pickRange = next);
    }
  }

  void _exitPicking() {
    setState(() {
      _pickPara = -1;
      _pickAnchor = -1;
      _pickRange = null;
    });
  }

  Future<void> _copyPick() async {
    await Clipboard.setData(ClipboardData(text: _pickText));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制这句')),
    );
  }

  void _togglePickFav() {
    final fav = SentenceFav(
      text: _pickText,
      articleId: widget.article.id,
      articleTitle: widget.article.title,
      para: _pickPara,
      startWord: _pickRange!.start,
      endWord: _pickRange!.end,
      date: feedTodayString(),
    );
    final nowFaved = widget.state.toggleSentenceFav(fav);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(nowFaved ? '已加入句子收藏' : '已取消收藏')),
    );
    setState(() {}); // 刷新操作条上的星标状态
  }

  void _analyzePick() {
    showSentenceAnalysisSheet(context,
        state: widget.state, sentence: _pickText);
  }

  // ---------- 朗读模式（M10：独立页面，阅读页只留入口） ----------

  void _openListenMode() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ListenPage(article: widget.article, state: widget.state),
    ));
  }

  // ---------- 段落翻译（M10：入口改为长按段落菜单） ----------
  //
  // 交互分工（与选句模式的界限，长按手势在 _TappableParagraph 里分流）：
  // - 长按后拖动 → 选句模式（词级选择 + 底部浮动条：收藏/复制/分析）；
  // - 长按不拖动、松手 → 本段菜单（底部弹出层）：翻译本段/查看译文、
  //   收起译文、重新翻译，外加一个「选句」入口（点了以长按的词为锚
  //   进选句模式，原先的「松手后再点词扩选」流程多一次点按、能力不丢）；
  // - 标题长按没有翻译动作，松手直接进选句（菜单对它只有选句一项，
  //   弹出来纯属多余）。

  /// 菜单主动作：已展开 → 收起；有缓存 → 展开；没缓存 → 翻译并展开。
  Future<void> _translateAction(int para) async {
    if (_shown.contains(para)) {
      setState(() => _shown.remove(para));
      return;
    }
    if (widget.state.translationFor(widget.article.id, para) != null) {
      setState(() => _shown.add(para));
      return;
    }
    await _fetchTranslation(para, force: false);
  }

  /// 「重新翻译」：跳过缓存强制重翻，成功后覆盖并展开；
  /// 失败时旧译文与展开状态都原样保留（state 层只在成功后写入）。
  Future<void> _retranslateAction(int para) async {
    await _fetchTranslation(para, force: true);
  }

  Future<void> _fetchTranslation(int para, {required bool force}) async {
    final article = widget.article;
    if (!widget.state.hasAnyTranslationKey) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先在「我的」里填写 DeepSeek 或智谱的 API Key')),
      );
      return;
    }
    setState(() {
      _loading.add(para);
      _errors.remove(para);
    });
    try {
      await widget.state.translateParagraph(
          article.id, para, article.paragraphs[para],
          force: force);
      if (!mounted) return;
      setState(() => _shown.add(para));
    } on TranslationError catch (e) {
      if (!mounted) return;
      setState(() => _errors[para] = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _errors[para] = '翻译失败，请检查网络后重试');
    } finally {
      if (mounted) setState(() => _loading.remove(para));
    }
  }

  /// 长按段落（未拖动）松手 → 段落菜单。[anchorWord] 是长按命中的词，
  /// 菜单里「选句」以它为锚点进选句模式。
  void _showParaMenu(int para, int anchorWord) {
    final theme = Theme.of(context);
    final shown = _shown.contains(para);
    final hasCached =
        widget.state.translationFor(widget.article.id, para) != null;
    final loading = _loading.contains(para);
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '第 ${para + 1} 段',
                  style: theme.textTheme.titleSmall
                      ?.copyWith(color: theme.colorScheme.outline),
                ),
              ),
            ),
            if (loading)
              const ListTile(
                leading: Icon(Icons.hourglass_top_outlined),
                title: Text('正在翻译…'),
                enabled: false,
              )
            else if (shown) ...[
              ListTile(
                leading: const Icon(Icons.expand_less),
                title: const Text('收起译文'),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  _translateAction(para);
                },
              ),
              ListTile(
                leading: const Icon(Icons.refresh_outlined),
                title: const Text('重新翻译'),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  _retranslateAction(para);
                },
              ),
            ] else if (hasCached) ...[
              ListTile(
                leading: const Icon(Icons.translate),
                title: const Text('查看译文'),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  _translateAction(para);
                },
              ),
              ListTile(
                leading: const Icon(Icons.refresh_outlined),
                title: const Text('重新翻译'),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  _retranslateAction(para);
                },
              ),
            ] else
              ListTile(
                leading: const Icon(Icons.translate),
                title: const Text('翻译本段'),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  _translateAction(para);
                },
              ),
            ListTile(
              leading: const Icon(Icons.format_quote_outlined),
              title: const Text('选句'),
              subtitle: const Text('收藏 / 复制 / 分析这段里的句子'),
              onTap: () {
                Navigator.of(sheetCtx).pop();
                _onLongPressWord(para, anchorWord);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final article = widget.article;
    // M15 闪烁修复：顶栏原来在整页 AnimatedBuilder 里，任何 state
    // 通知（滚动停下存进度、译文回来、收藏变化）都把三个顶栏图标
    // 整组重建，滚动时肉眼可见地闪。现在顶栏静态挂 Scaffold，
    // 只有星标自己订阅 state；正文的 AnimatedBuilder 只包 body。
    return Scaffold(
      appBar: AppBar(
        title: Text(article.source,
            style: theme.textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w600)),
        actions: [
          IconButton(
            icon: const Icon(Icons.text_fields_rounded),
            tooltip: '外观与字号',
            onPressed: () => _showAppearanceSheet(context),
          ),
          IconButton(
            icon: const Icon(Icons.play_circle_outline),
            tooltip: '朗读模式',
            onPressed: _openListenMode,
          ),
          AnimatedBuilder(
            animation: widget.state,
            builder: (context, _) {
              final fav = widget.state.favArticles.contains(article.id);
              return AnimatedScale(
                scale: fav ? 1.15 : 1.0,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutBack,
                child: IconButton(
                  icon: Icon(fav ? Icons.star : Icons.star_border,
                      color: fav ? const Color(0xFFE8A33D) : null),
                  tooltip: '收藏文章',
                  onPressed: () => widget.state.toggleArticle(article.id),
                ),
              );
            },
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(2.5),
          child: ValueListenableBuilder<double>(
            valueListenable: _scrollProgress,
            builder: (context, progress, _) => LinearProgressIndicator(
              value: progress,
              minHeight: 2.5,
              backgroundColor:
                  theme.colorScheme.outlineVariant.withOpacity(0.25),
              valueColor: AlwaysStoppedAnimation<Color>(
                theme.colorScheme.primary.withOpacity(0.75),
              ),
            ),
          ),
        ),
      ),
      body: AnimatedBuilder(
        animation: widget.state,
        builder: (context, _) {
          // 正文样式走全 App 共用的字体设置（M5 阶段 B：字体只在设置
          // 页调，行高 1.55 是阶段 A 收紧后的值，buildReaderTextStyle
          // 默认即此）。
          final baseStyle = buildReaderTextStyle(
            widget.state.appearance,
            color: theme.colorScheme.onSurface,
          );
          return Stack(
            children: [
              NotificationListener<ScrollNotification>(
                onNotification: (n) {
                  // 恢复跳转引发的通知不算阅读（见 _restorePosition）。
                  if (_restoring) return false;
                  // 阅读进度（M10）：滚动比例记历史最大值（只涨不跌，
                  // 只改内存）；滑到底沿用原判定标读完；滚动停下时落盘。
                  final m = n.metrics;
                  final ratio = m.maxScrollExtent <= 0
                      ? 1.0
                      : (m.pixels / m.maxScrollExtent).clamp(0.0, 1.0);
                  _scrollProgress.value = ratio;
                  widget.state.recordProgress(article, ratio);
                  if (m.pixels >= m.maxScrollExtent - 40) {
                    widget.state.markRead(article.id);
                  }
                  if (n is ScrollEndNotification) {
                    // 停下时把像素位置也记下（M10b 恢复用），
                    // 与进度一同落盘。
                    widget.state.recordScrollOffset(article, m.pixels.round());
                    unawaited(widget.state.persistProgress());
                  }
                  return false;
                },
                child: ListView(
                  controller: _scrollController,
                  padding: EdgeInsets.fromLTRB(22, 8, 22, _picking ? 130 : 48),
                  children: [
                    // 顶部封面横幅：有封面（数据自带或懒补拉）且图加载
                    // 成功才显示，没有就不占位（组件内部塌陷）。
                    ArticleCoverBanner(article: article, state: widget.state),
                    // 标题（M10）：与正文同款的可点段落——点词弹窗、
                    // 长按选句（收藏/复制/分析）；标题没有段落翻译，
                    // 长按松手直接进选句，不弹段落菜单。
                    _TappableParagraph(
                      text: article.title,
                      baseStyle:
                          (theme.textTheme.headlineSmall ?? baseStyle).copyWith(
                        fontWeight: FontWeight.w700,
                        height: 1.35,
                        fontFamily:
                            widget.state.appearance.fontFamily.fontFamily,
                        color: theme.colorScheme.onSurface,
                      ),
                      selectedWord:
                          _selPara == kTitlePara ? _selWord : -1,
                      pickRange:
                          _picking && _pickPara == kTitlePara
                              ? _pickRange
                              : null,
                      jumpRange: _titleJumpRange(),
                      highlightBg:
                          theme.colorScheme.primary.withOpacity(0.22),
                      highlightFg: theme.colorScheme.primary,
                      pickBg: theme.colorScheme.tertiary.withOpacity(0.38),
                      favOrdinals: favWordOrdinals(
                        article.title,
                        widget.state.favWords,
                        widget.dictService.resolveLemma,
                        enabled: widget.state.highlightFavs,
                      ),
                      favColor: theme.colorScheme.primary,
                      phraseSpans:
                          widget.dictService.phraseSpansFor(article.title),
                      onPhraseTap: (span) => _onPhraseTap(kTitlePara, span),
                      onTap: (wordOrdinal, word) =>
                          _onWordTap(kTitlePara, wordOrdinal, word),
                      onLongPressWord: (wordOrdinal) =>
                          _onLongPressWord(kTitlePara, wordOrdinal),
                      onDragWord: (wordOrdinal) =>
                          _onDragWord(kTitlePara, wordOrdinal),
                      // 标题不给 onStaticLongPress：松手直接进选句。
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 3),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary.withOpacity(0.11),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${article.band} · ${article.score.toStringAsFixed(1)} 分',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Text(
                          '${article.wordCount} 词 · 约 ${article.minutes} 分钟',
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: theme.colorScheme.outline),
                        ),
                        if (article.url.trim().isNotEmpty)
                          InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: () async {
                              await Clipboard.setData(
                                  ClipboardData(text: article.url));
                              if (!context.mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('已复制原文链接')),
                              );
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    () {
                                      final h = Uri.tryParse(article.url)
                                              ?.host
                                              .replaceFirst('www.', '') ??
                                          '';
                                      return '${h.isNotEmpty ? h : '原文链接'} ↗';
                                    }(),
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.primary,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                    const Divider(height: 28),
                    for (var i = 0; i < article.paragraphs.length; i++) ...[
                      Container(
                        key: _paraKeys[i],
                        decoration: _paraDecoration(theme, i),
                        child: _TappableParagraph(
                          text: article.paragraphs[i],
                          baseStyle: baseStyle,
                          selectedWord: i == _selPara ? _selWord : -1,
                          pickRange:
                              _picking && i == _pickPara ? _pickRange : null,
                          jumpRange: _jumpRangeFor(i),
                          highlightBg:
                              theme.colorScheme.primary.withOpacity(0.22),
                          highlightFg: theme.colorScheme.primary,
                          pickBg: theme.colorScheme.tertiary.withOpacity(0.38),
                          favOrdinals: favWordOrdinals(
                            article.paragraphs[i],
                            widget.state.favWords,
                            widget.dictService.resolveLemma,
                            enabled: widget.state.highlightFavs,
                          ),
                          favColor: theme.colorScheme.primary,
                          phraseSpans: widget.dictService
                              .phraseSpansFor(article.paragraphs[i]),
                          onPhraseTap: (span) => _onPhraseTap(i, span),
                          onTap: (wordOrdinal, word) =>
                              _onWordTap(i, wordOrdinal, word),
                          onLongPressWord: (wordOrdinal) =>
                              _onLongPressWord(i, wordOrdinal),
                          onDragWord: (wordOrdinal) =>
                              _onDragWord(i, wordOrdinal),
                          // M10：段尾翻译小钮已撤。长按本段不拖动、
                          // 松手 → 段落菜单（翻译本段/收起译文/重新
                          // 翻译/选句），见 _showParaMenu。
                          onStaticLongPress: (wordOrdinal) =>
                              _showParaMenu(i, wordOrdinal),
                        ),
                      ),
                      // 译文区块/报错行只在有内容时出现，段间留 14dp 增强呼吸感。
                      _translationBlock(context, i),
                      const SizedBox(height: 14),
                    ],
                    Center(
                      child: Text('— 全文完 —',
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: theme.colorScheme.outline)),
                    ),
                  ],
                ),
              ),
              if (_picking)
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 16,
                  child: _pickBar(context),
                ),
            ],
          );
        },
      ),
    );
  }

  /// 阅读页快捷外观面板（Aa）：不离开文章即可切主题、调字号、换字体。
  void _showAppearanceSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      barrierColor: Colors.black26,
      showDragHandle: true,
      builder: (sheetCtx) => AnimatedBuilder(
        animation: widget.state,
        builder: (ctx, _) {
          final theme = Theme.of(ctx);
          final ap = widget.state.appearance;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('主题配色',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.outline,
                        fontWeight: FontWeight.w700,
                      )),
                  const SizedBox(height: 10),
                  Row(
                    children: AppThemeId.values.map((t) {
                      final pal = paletteFor(t);
                      final selected = ap.theme == t;
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => widget.state.setTheme(t),
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              decoration: BoxDecoration(
                                color: pal.background,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: selected
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.outlineVariant,
                                  width: selected ? 2 : 1,
                                ),
                              ),
                              child: Column(
                                children: [
                                  Container(
                                    width: 14,
                                    height: 14,
                                    decoration: BoxDecoration(
                                      color: pal.seed,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    t.label,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: pal.brightness == Brightness.dark
                                          ? Colors.white
                                          : Colors.black87,
                                      fontWeight: selected
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Text('字号',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: theme.colorScheme.outline,
                            fontWeight: FontWeight.w700,
                          )),
                      const SizedBox(width: 8),
                      Text('${ap.fontSize.toStringAsFixed(1)} pt',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          )),
                    ],
                  ),
                  Slider(
                    value: ap.fontSize,
                    min: kMinReaderFontSize,
                    max: kMaxReaderFontSize,
                    divisions: 18,
                    onChanged: (v) => widget.state.setFontSize(v),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: ReaderFontFamily.values.map((f) {
                      return ChoiceChip(
                        label: Text(f.label),
                        selected: ap.fontFamily == f,
                        onSelected: (_) => widget.state.setFontFamily(f),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// 段落底纹：跳回定位段 > 无（页内朗读已随 M10 移到朗读模式页）。
  BoxDecoration? _paraDecoration(ThemeData theme, int i) {
    if (i == widget.initialPara) {
      return BoxDecoration(
        color: theme.colorScheme.primaryContainer.withOpacity(0.30),
        borderRadius: BorderRadius.circular(10),
      );
    }
    return null;
  }

  /// 跳回高亮范围（只作用于 initialPara 那一段）。
  WordRange? _jumpRangeFor(int i) {
    if (i != widget.initialPara) return null;
    final s = widget.highlightStartWord;
    final e = widget.highlightEndWord;
    if (s == null || e == null) return null;
    return WordRange(s, e);
  }

  /// 标题句跳回高亮：句子收藏里的标题句（para == kTitlePara）点开时，
  /// initialPara 就是 kTitlePara，标题在页首无需滚动，直接高亮该范围。
  WordRange? _titleJumpRange() {
    if (widget.initialPara != kTitlePara) return null;
    final s = widget.highlightStartWord;
    final e = widget.highlightEndWord;
    if (s == null || e == null) return null;
    return WordRange(s, e);
  }

  /// 选句悬浮操作条：选中文本预览 + 收藏/复制/分析/取消。
  Widget _pickBar(BuildContext context) {
    final theme = Theme.of(context);
    final faved = _pickFaved;
    return Material(
      elevation: 8,
      borderRadius: BorderRadius.circular(16),
      color: theme.colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _pickText,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: widget.state.appearance.fontFamily.fontFamily,
                height: 1.45,
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                TextButton.icon(
                  onPressed: _togglePickFav,
                  icon: Icon(faved ? Icons.star : Icons.star_border,
                      size: 19, color: faved ? const Color(0xFFE8A33D) : null),
                  label: Text(faved ? '已收藏' : '收藏'),
                ),
                TextButton.icon(
                  onPressed: _copyPick,
                  icon: const Icon(Icons.copy_outlined, size: 18),
                  label: const Text('复制'),
                ),
                TextButton.icon(
                  onPressed: _analyzePick,
                  icon: const Icon(Icons.analytics_outlined, size: 19),
                  label: const Text('分析'),
                ),
                IconButton(
                  onPressed: _exitPicking,
                  icon: const Icon(Icons.close, size: 20),
                  tooltip: '取消选句',
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 译文区块（浅色底）或报错行：只在已展开且有缓存、或有报错时
  /// 才占位渲染，其余时候是零高度。展开/收起走段落菜单
  ///（长按本段松手弹出，见 _showParaMenu）；已缓存的段点开不发请求。
  Widget _translationBlock(BuildContext context, int para) {
    final theme = Theme.of(context);
    final article = widget.article;
    final shown = _shown.contains(para);
    final cached = widget.state.translationFor(article.id, para);
    final engineLabel =
        widget.state.translationEngineLabelFor(article.id, para);
    final error = _errors[para];
    if (!(shown && cached != null) && error == null) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 6),
        if (shown && cached != null)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withOpacity(0.45),
              borderRadius: const BorderRadius.only(
                topRight: Radius.circular(12),
                bottomRight: Radius.circular(12),
                topLeft: Radius.circular(4),
                bottomLeft: Radius.circular(4),
              ),
              border: Border(
                left: BorderSide(
                  color: theme.colorScheme.primary.withOpacity(0.75),
                  width: 3,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  cached,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    height: 1.55,
                    fontSize: widget.state.readerFontSize - 2.5,
                  ),
                ),
                // 角落小字：这段实际是谁翻的（主引擎直翻还是切了备用），
                // 老缓存没记引擎就不显示，不编造。
                if (engineLabel != null) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                      '由 $engineLabel 翻译',
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: theme.colorScheme.outline),
                    ),
                  ),
                ],
              ],
            ),
          ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 2, right: 4),
            child: Text(
              error,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.error),
            ),
          ),
      ],
    );
  }
}

/// 单段正文（标题也用它）：把段落切成 token，单词 token 挂点按手势；
/// 长按手势挂在包住整段的 GestureDetector 上（命中位置经
/// RenderParagraph 命中测试换算成单词序号），与点按在手势竞技场互斥。
///
/// 长按分流（M10，本类内部判定，父级只收结论）：
/// - 长按开始只记锚点词，不立刻进选句——否则「不拖动松手」也会先闪
///   一下选句浮动条；
/// - 按住拖到别的词上 → 判定为选句：此时才回调 [onLongPressWord]
///   以锚点进选句模式，后续移动走 [onDragWord] 扩/缩选区；
/// - 没拖动就松手 → 给了 [onStaticLongPress] 的（正文段落）回调它
///   弹段落菜单；没给的（标题）直接以锚点词进选句。
/// 手势识别器由本组件自有自管：重建时只释放自己上一帧的，dispose 时全释放。
class _TappableParagraph extends StatefulWidget {
  final String text;
  final TextStyle baseStyle;

  /// 点按高亮的词（单词序号，-1 = 无）。
  final int selectedWord;

  /// 选句模式的当前选区（本段内的词序号范围）；null = 不在选句/不是本段。
  final WordRange? pickRange;

  /// 跳回原文时要高亮的句子范围；null = 无。
  final WordRange? jumpRange;

  final Color highlightBg;
  final Color highlightFg;
  final Color pickBg;

  /// 收藏标注（M13）：本段应加虚线下划线的词序号集合（父级用
  /// fav_highlight.favWordOrdinals 算好）与下划线颜色（主题主色）。
  final Set<int> favOrdinals;
  final Color? favColor;

  /// 短语命中（M15）：本段命中的短语段（父级用
  /// DictionaryService.phraseSpansFor 算好）。正文里不做视觉标注
  /// （M16 按主人要求去掉下划线），仅点按走 [onPhraseTap] 弹短语
  /// 卡而不是单词卡；[onPhraseTap] 为 null 时退回普通点词。
  final List<PhraseSpan> phraseSpans;
  final void Function(PhraseSpan span)? onPhraseTap;
  final void Function(int wordOrdinal, String word) onTap;
  final void Function(int wordOrdinal) onLongPressWord;
  final void Function(int wordOrdinal) onDragWord;

  /// 长按未拖动松手时的回调（正文段落弹段落菜单用）；null = 松手
  /// 直接进选句（标题用）。
  final void Function(int wordOrdinal)? onStaticLongPress;

  const _TappableParagraph({
    required this.text,
    required this.baseStyle,
    required this.selectedWord,
    required this.pickRange,
    required this.jumpRange,
    required this.highlightBg,
    required this.highlightFg,
    required this.pickBg,
    this.favOrdinals = const {},
    this.favColor,
    this.phraseSpans = const [],
    this.onPhraseTap,
    required this.onTap,
    required this.onLongPressWord,
    required this.onDragWord,
    this.onStaticLongPress,
  });

  @override
  State<_TappableParagraph> createState() => _TappableParagraphState();
}

class _TappableParagraphState extends State<_TappableParagraph> {
  final List<TapGestureRecognizer> _recognizers = [];
  final GlobalKey _richKey = GlobalKey();

  /// 本次长按的状态：锚点词、是否已拖动、是否已把选句交给父级。
  int _lpAnchor = -1;
  bool _lpDragged = false;
  bool _lpCommitted = false;

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  /// 把段落内坐标换算成单词序号：RenderParagraph 命中测试给出字符偏移，
  /// 再由 sentence.dart 的纯函数映射到最近的词。拿不到渲染对象返回 -1。
  int _wordAt(Offset localPosition) {
    final ro = _richKey.currentContext?.findRenderObject();
    if (ro is! RenderParagraph) return -1;
    // GestureDetector 与 RichText 同盒同原点，
    // localPosition 就是 RenderParagraph 的本地坐标，可直接命中测试。
    final pos = ro.getPositionForOffset(localPosition);
    final tokens = tokenizeParagraph(widget.text);
    return wordOrdinalAtCharOffset(tokens, pos.offset);
  }

  void _resetLongPress() {
    _lpAnchor = -1;
    _lpDragged = false;
    _lpCommitted = false;
  }

  @override
  Widget build(BuildContext context) {
    // 本段重建：先释放本段上一帧的识别器再重建（不影响其他段落）
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();

    final tokens = tokenizeParagraph(widget.text);
    final ordinals = wordOrdinalsOf(tokens);
    // 选句/跳回高亮的字符范围（M18 整片连续覆盖）：词与词之间的
    // 空格、紧贴的标点也要盖上底色，不再一词一方块中间漏缝。
    final charSpans = tokenCharSpans(tokens);
    final pickChars = widget.pickRange == null
        ? null
        : wordRangeToCharRange(tokens, ordinals, widget.pickRange!);
    final jumpChars = widget.jumpRange == null
        ? null
        : wordRangeToCharRange(tokens, ordinals, widget.jumpRange!);
    bool coveredByHighlight(int i) {
      final (s, e) = charSpans[i];
      // 交叠即算覆盖：句末标点与空格是同一个 token（如 '. ')，
      // 字符范围切在标点处，全包含判定会把这个 token 漏掉、
      // 句尾又出现一个小缺口；交叠判定宁可多盖它带的那个空格。
      bool overlaps((int, int)? r) => r != null && s < r.$2 && e > r.$1;
      return overlaps(pickChars) || overlaps(jumpChars);
    }

    final spans = <TextSpan>[];
    for (var i = 0; i < tokens.length; i++) {
      final tok = tokens[i];
      final ord = ordinals[i];
      if (ord < 0) {
        spans.add(TextSpan(
          text: tok,
          style: coveredByHighlight(i)
              ? widget.baseStyle.copyWith(backgroundColor: widget.pickBg)
              : widget.baseStyle,
        ));
        continue;
      }
      final tapped = ord == widget.selectedWord;
      final inPick = widget.pickRange?.contains(ord) ?? false;
      final inJump = widget.jumpRange?.contains(ord) ?? false;
      final isFav = widget.favOrdinals.contains(ord);
      final span = phraseSpanAt(widget.phraseSpans, ord);
      final mark = resolveWordMark(
          tapped: tapped, inPickOrJump: inPick || inJump, isFav: isFav);
      final rec = TapGestureRecognizer()
        ..onTap = () {
          // 短语内的词：优先弹短语卡（选句模式下父级会改走扩选）。
          if (span != null && widget.onPhraseTap != null) {
            widget.onPhraseTap!(span);
          } else {
            widget.onTap(ord, tok);
          }
        };
      _recognizers.add(rec);
      var style = widget.baseStyle;
      if (mark == WordMark.pick) {
        // 选句/跳回高亮：琥珀色底，不改字色字重，与点词高亮一眼可分。
        style = style.copyWith(backgroundColor: widget.pickBg);
      }
      if (mark == WordMark.tapped) {
        style = style.copyWith(
          backgroundColor: widget.highlightBg,
          color: widget.highlightFg,
          fontWeight: FontWeight.w700,
        );
      }
      // 收藏标注是「线」样式（主色虚线下划线），与面样式正交：
      // 收藏词未被点按时常驻——正文基样式上是细虚线，选句琥珀底色
      // 上与底色叠加共存；点按高亮已足够醒目，不再叠线。
      if (isFav && mark != WordMark.tapped && widget.favColor != null) {
        style = style.copyWith(
          decoration: TextDecoration.underline,
          decorationStyle: TextDecorationStyle.dotted,
          decorationColor: widget.favColor,
          decorationThickness: 1.4,
        );
      }
      // （M16：短语不再画下划线标注——主人反馈正文里线太多；
      // 命中段仍可整段点开短语卡，点按逻辑不变。）
      spans.add(TextSpan(text: tok, recognizer: rec, style: style));
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: (d) {
        // 只记锚点：拖不拖、弹菜单还是进选句，等松手/移动再定。
        _lpAnchor = _wordAt(d.localPosition);
        _lpDragged = false;
        _lpCommitted = false;
      },
      onLongPressMoveUpdate: (d) {
        final w = _wordAt(d.localPosition);
        if (w < 0 || _lpAnchor < 0) return;
        if (w != _lpAnchor) _lpDragged = true;
        if (_lpDragged && !_lpCommitted) {
          _lpCommitted = true;
          widget.onLongPressWord(_lpAnchor);
        }
        if (_lpCommitted) widget.onDragWord(w);
      },
      onLongPressEnd: (_) {
        final anchor = _lpAnchor;
        final committed = _lpCommitted;
        _resetLongPress();
        if (anchor < 0 || committed) return;
        // 没拖动就松手：正文段落弹菜单，标题直接进选句。
        final menu = widget.onStaticLongPress;
        if (menu != null) {
          menu(anchor);
        } else {
          widget.onLongPressWord(anchor);
        }
      },
      onLongPressCancel: _resetLongPress,
      child: RichText(
        key: _richKey,
        text: TextSpan(children: spans),
      ),
    );
  }
}

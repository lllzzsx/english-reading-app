import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';

import '../appearance.dart';
import '../feed.dart';
import '../models.dart';
import '../sentence.dart';
import '../services.dart';
import '../state.dart';
import '../store.dart';
import '../translation.dart';
import '../tts.dart';
import '../widgets/analysis_sheet.dart';
import '../widgets/cover_image.dart';
import '../widgets/word_sheet.dart';

/// 阅读页：按段排版，每个单词可点。
/// 点击反馈：被点词立刻高亮（底色+加粗+主色），弹窗自底部滑入；
/// 字体/主题在设置页统一调（M5 阶段 B）；滑到底自动记为已读。
///
/// 选句（M3d）：长按段落任意位置进入选句模式——长按命中的词为锚点，
/// 按住拖动或松手后再点按其他词都能扩/缩范围（词级），选中词是
/// 另一种高亮色；底部悬浮操作条提供收藏/复制/分析/取消。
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

  bool get _picking => _pickPara >= 0 && _pickRange != null;

  String get _pickText => _picking
      ? extractSentenceText(widget.article.paragraphs[_pickPara], _pickRange!)
      : '';

  bool get _pickFaved =>
      _picking &&
      widget.state.isSentenceFaved(widget.article.id, _pickPara, _pickRange!);

  /// 每段一个锚点 Key，供出处回跳/TTS 推进时 ensureVisible 定位。
  late final List<GlobalKey> _paraKeys = List.generate(
    widget.article.paragraphs.length,
    (_) => GlobalKey(),
  );

  // ---- 朗读（TTS）：逐段推进，暂停 = 停下、恢复 = 从当前段重读 ----
  final TtsService _tts = TtsService();
  int _ttsPara = -1; // 正在读/暂停停留的段；-1 = 没在读
  bool _ttsPlaying = false;
  bool? _ttsAvailable;

  // ---- 阅读计时：只计前台可见时间，每 10 秒落账 ----
  final Stopwatch _readWatch = Stopwatch();
  Timer? _flushTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _readWatch.start();
    _flushTimer =
        Timer.periodic(const Duration(seconds: 10), (_) => _flushReadingTime());
    _tts.onUtteranceDone = _onUtteranceDone;
    final p = widget.initialPara;
    if (p != null && p >= 0 && p < _paraKeys.length) {
      // 首帧渲染完再滚动到目标段（列表这时才有布局信息）。
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToPara(p));
    }
  }

  @override
  void dispose() {
    _flushReadingTime();
    _flushTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _tts.stop();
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

  void _flushReadingTime() {
    if (!_readWatch.isRunning) return;
    final secs = _readWatch.elapsed.inSeconds;
    if (secs > 0) {
      widget.state.addReadingSeconds(secs);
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
    // 弹窗关掉（下滑/点遮罩/返回都算）后清掉这个词的高亮（M5 反馈 3）；
    // 叠出的原形/衍生词弹窗关一层不触发——最外层这张的 Future 还没完，
    // 全部关完才清。选句高亮走另一套状态，不受影响。
    showWordSheet(
      context,
      result: widget.dictService.lookup(word),
      dictService: widget.dictService,
      state: widget.state,
      origin: WordOrigin(
        articleId: widget.article.id,
        articleTitle: widget.article.title,
        para: para,
      ),
    ).whenComplete(() {
      if (mounted) {
        setState(() {
          _selPara = -1;
          _selWord = -1;
        });
      }
    });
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

  // ---------- 朗读 ----------

  Future<void> _toggleTts() async {
    if (_ttsPlaying) {
      await _tts.stop();
      setState(() => _ttsPlaying = false);
      return;
    }
    // M5 阶段 C：只有查到 true 才缓存；false 不缓存——用户在系统设置里
    // 补装完英文语音回来再点朗读，要能重新查到，别一次 false 判死刑。
    if (_ttsAvailable != true) {
      _ttsAvailable = await _tts.isAvailable();
    }
    if (_ttsAvailable != true) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(TtsUnavailable().message)),
      );
      return;
    }
    final start = _ttsPara >= 0 ? _ttsPara : 0;
    setState(() {
      _ttsPlaying = true;
      _ttsPara = start;
    });
    _scrollToPara(start);
    await _speakPara(start);
  }

  Future<void> _speakPara(int para) async {
    try {
      final ok =
          await _tts.speak('para-$para', widget.article.paragraphs[para]);
      if (!ok && mounted) {
        setState(() {
          _ttsPlaying = false;
          _ttsPara = -1;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(TtsUnavailable().message)),
        );
      }
    } on TtsUnavailable catch (e) {
      if (!mounted) return;
      setState(() {
        _ttsPlaying = false;
        _ttsPara = -1;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  /// 一段读完：推进下一段；读到最后一段就收尾。
  void _onUtteranceDone(String id) {
    if (!mounted || !_ttsPlaying) return;
    final done = int.tryParse(id.replaceFirst('para-', '')) ?? -1;
    if (done != _ttsPara) return;
    final next = done + 1;
    if (next >= widget.article.paragraphs.length) {
      setState(() {
        _ttsPlaying = false;
        _ttsPara = -1;
      });
      return;
    }
    setState(() => _ttsPara = next);
    _scrollToPara(next);
    _speakPara(next);
  }

  /// 「翻译本段」：有缓存直接展开/收起；没缓存就走双引擎翻译
  ///（主引擎失败自动切备用）并缓存。两个 Key 都没填时不发请求，
  /// 直接提示去「我的」里填。
  Future<void> _onTranslate(int para) async {
    final article = widget.article;
    if (_shown.contains(para)) {
      setState(() => _shown.remove(para));
      return;
    }
    if (widget.state.translationFor(article.id, para) != null) {
      setState(() => _shown.add(para));
      return;
    }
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
      await widget.state
          .translateParagraph(article.id, para, article.paragraphs[para]);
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final article = widget.article;
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final fav = widget.state.favArticles.contains(article.id);
        // 正文样式走全 App 共用的字体设置（M5 阶段 B：字体只在设置页调，
        // 行高 1.55 是阶段 A 收紧后的值，buildReaderTextStyle 默认即此）。
        final baseStyle = buildReaderTextStyle(
          widget.state.appearance,
          color: theme.colorScheme.onSurface,
        );
        return Scaffold(
          appBar: AppBar(
            title: Text(article.source,
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600)),
            actions: [
              IconButton(
                icon: Icon(_ttsPlaying
                    ? Icons.pause_circle_filled
                    : Icons.play_circle_outline),
                tooltip: _ttsPlaying ? '暂停朗读' : '朗读全文',
                onPressed: _toggleTts,
              ),
              // M5 阶段 B：右上角的字号（Tt）与深色开关已撤——字体只在
              // 设置页调、深色并入主题（选墨夜），这里只留朗读与收藏。
              AnimatedScale(
                scale: fav ? 1.15 : 1.0,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutBack,
                child: IconButton(
                  icon: Icon(fav ? Icons.star : Icons.star_border,
                      color: fav ? const Color(0xFFE8A33D) : null),
                  tooltip: '收藏文章',
                  onPressed: () => widget.state.toggleArticle(article.id),
                ),
              ),
            ],
          ),
          body: Stack(
            children: [
              NotificationListener<ScrollNotification>(
                onNotification: (n) {
                  if (n.metrics.pixels >= n.metrics.maxScrollExtent - 40) {
                    widget.state.markRead(article.id);
                  }
                  return false;
                },
                child: ListView(
                  padding: EdgeInsets.fromLTRB(22, 8, 22, _picking ? 130 : 48),
                  children: [
                    // 顶部封面横幅：有封面（数据自带或懒补拉）且图加载
                    // 成功才显示，没有就不占位（组件内部塌陷）。
                    ArticleCoverBanner(article: article, state: widget.state),
                    Text(
                      article.title,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        height: 1.35,
                        fontFamily: 'Georgia',
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '${article.source} · ${article.band} · 难度分 ${article.score.toStringAsFixed(1)} · ${article.wordCount} 词 · 约 ${article.minutes} 分钟',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.outline),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '原文：${article.url}',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.outline),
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
                          onTap: (wordOrdinal, word) =>
                              _onWordTap(i, wordOrdinal, word),
                          onLongPressWord: (wordOrdinal) =>
                              _onLongPressWord(i, wordOrdinal),
                          onDragWord: (wordOrdinal) =>
                              _onDragWord(i, wordOrdinal),
                          // M6：翻译按钮不再独占一行，改成段末最后一行
                          // 行尾的小圆钮（WidgetSpan 挂在 span 树末尾）。
                          endButton: _inlineTranslateButton(context, i),
                        ),
                      ),
                      // 译文区块/报错行只在有内容时出现，段间留 10dp。
                      _translationBlock(context, i),
                      const SizedBox(height: 10),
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
          ),
        );
      },
    );
  }

  /// 段落底纹：朗读中的段 > 跳回定位段 > 无。
  BoxDecoration? _paraDecoration(ThemeData theme, int i) {
    if (i == _ttsPara) {
      return BoxDecoration(
        color: theme.colorScheme.secondaryContainer.withOpacity(0.55),
        borderRadius: BorderRadius.circular(10),
      );
    }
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
                fontFamily: 'Georgia',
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

  /// 段末行内翻译钮（M6 替代原先独占一行的「翻译本段」按钮；
  /// M8 起去掉圆圈与底色，只留主题色图案，按压有水波纹反馈）：
  /// 经 WidgetSpan 挂在段落最后一行的行尾，点它走与原来完全相同的
  /// 翻译流程（有缓存展开/收起，没缓存双引擎翻译并缓存）。
  /// 图标随状态变：翻译图标 / 收起箭头 / 转圈；无障碍标签保留
  /// 「翻译本段 / 查看译文 / 收起译文 / 翻译中」文案。
  Widget _inlineTranslateButton(BuildContext context, int para) {
    final theme = Theme.of(context);
    final loading = _loading.contains(para);
    final shown = _shown.contains(para);
    final hasCached =
        widget.state.translationFor(widget.article.id, para) != null;
    final label = loading
        ? '翻译中'
        : shown
            ? '收起译文'
            : hasCached
                ? '查看译文'
                : '翻译本段';
    return Semantics(
      button: true,
      label: label,
      child: Tooltip(
        message: label,
        child: Material(
          // M8：去掉圆圈底色与边框，只留图案本身——Material 只做
          // 透明载体给 InkWell 提供按压水波纹，静止时完全无背景。
          color: Colors.transparent,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: loading ? null : () => _onTranslate(para),
            child: SizedBox(
              width: 27,
              height: 27,
              child: loading
                  ? Padding(
                      padding: const EdgeInsets.all(7),
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: theme.colorScheme.primary,
                      ),
                    )
                  : Icon(
                      shown ? Icons.expand_less : Icons.translate,
                      size: 16,
                      color: theme.colorScheme.primary,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  /// 译文区块（浅色底）或报错行：只在已展开且有缓存、或有报错时
  /// 才占位渲染，其余时候是零高度。再点段末小圆钮收起；
  /// 已缓存的段点开不发请求、不扣费。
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
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer.withOpacity(0.35),
              borderRadius: BorderRadius.circular(12),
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

/// 单段正文：把段落切成 token，单词 token 挂点按手势；
/// 长按手势挂在包住整段的 GestureDetector 上（命中位置经
/// RenderParagraph 命中测试换算成单词序号），与点按在手势竞技场互斥。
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
  final void Function(int wordOrdinal, String word) onTap;
  final void Function(int wordOrdinal) onLongPressWord;
  final void Function(int wordOrdinal) onDragWord;

  /// 段末行内小部件（M6：翻译小圆钮）。非空时经 WidgetSpan 挂到
  /// span 树末尾，渲染在最后一行的行尾；null = 不挂（保持旧行为）。
  final Widget? endButton;

  const _TappableParagraph({
    required this.text,
    required this.baseStyle,
    required this.selectedWord,
    required this.pickRange,
    required this.jumpRange,
    required this.highlightBg,
    required this.highlightFg,
    required this.pickBg,
    required this.onTap,
    required this.onLongPressWord,
    required this.onDragWord,
    this.endButton,
  });

  @override
  State<_TappableParagraph> createState() => _TappableParagraphState();
}

class _TappableParagraphState extends State<_TappableParagraph> {
  final List<TapGestureRecognizer> _recognizers = [];
  final GlobalKey _richKey = GlobalKey();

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

  @override
  Widget build(BuildContext context) {
    // 本段重建：先释放本段上一帧的识别器再重建（不影响其他段落）
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();

    final tokens = tokenizeParagraph(widget.text);
    final ordinals = wordOrdinalsOf(tokens);
    // 元素类型放宽到 InlineSpan：段末还要挂一个 WidgetSpan（翻译小圆钮）。
    final spans = <InlineSpan>[];
    for (var i = 0; i < tokens.length; i++) {
      final tok = tokens[i];
      final ord = ordinals[i];
      if (ord < 0) {
        spans.add(TextSpan(text: tok, style: widget.baseStyle));
        continue;
      }
      final tapped = ord == widget.selectedWord;
      final inPick = widget.pickRange?.contains(ord) ?? false;
      final inJump = widget.jumpRange?.contains(ord) ?? false;
      final rec = TapGestureRecognizer()..onTap = () => widget.onTap(ord, tok);
      _recognizers.add(rec);
      var style = widget.baseStyle;
      if (inPick || inJump) {
        // 选句/跳回高亮：琥珀色底，不改字色字重，与点词高亮一眼可分。
        style = style.copyWith(backgroundColor: widget.pickBg);
      }
      if (tapped) {
        style = style.copyWith(
          backgroundColor: widget.highlightBg,
          color: widget.highlightFg,
          fontWeight: FontWeight.w700,
        );
      }
      spans.add(TextSpan(text: tok, recognizer: rec, style: style));
    }
    // 段末小圆钮：WidgetSpan 不是单词 token，不参与点词/选句的词序号
    // 体系；它自带 InkWell 手势，与整段的长按识别器在手势竞技场里
    // 按时长天然互斥（点按立刻赢，长按才触发选句）。
    final endButton = widget.endButton;
    if (endButton != null) {
      spans.add(WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: Padding(
          padding: const EdgeInsets.only(left: 6),
          child: endButton,
        ),
      ));
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: (d) {
        final w = _wordAt(d.localPosition);
        if (w >= 0) widget.onLongPressWord(w);
      },
      onLongPressMoveUpdate: (d) {
        final w = _wordAt(d.localPosition);
        if (w >= 0) widget.onDragWord(w);
      },
      child: RichText(
        key: _richKey,
        text: TextSpan(children: spans),
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;

import '../appearance.dart';
import '../deepgram_tts.dart' show sentenceSpansFor;
import '../listen.dart';
import '../models.dart';
import '../sentence.dart';
import '../state.dart';
import '../tts.dart';

/// 朗读模式（M10）：从阅读页进入的全屏朗读页。
///
/// 实现要点：
/// - 逐段朗读（沿用平台通道 TTS 的「一段一 utterance」模式），段读完
///   自动推进；暂停 = stop，恢复 = 从当前词处截取本段后半段重读
///   （Android TTS 没有真暂停/真 seek，本页不假装有）。
/// - 词级高亮：原生 UtteranceProgressListener.onRangeStart 转发字符
///   范围（见 tts.dart / MainActivity），经 listen.dart 的索引映射到
///   词。**不是所有引擎都发范围事件**：本页第一次范围事件到达前、
///   以及整段都等不到时，高亮降级为段落级（当前段整段底纹），
///   进度滑条按段推进，不假装有词级精度。
/// - 两级高亮（M18）：正在读的一段/句 = 浅高亮（整段连续覆盖、
///   词间不漏缝），正在读的词 = 深高亮。Deepgram 路（直连/中转）
///   由句事件给句、按播放时长估算给词（M22 起合成片是多句的，
///   句界由片内两级时间轴估算）；系统 TTS 由词范围事件
///   给词、浅高亮取该词所在的整句。
/// - 进度滑条按全文字符比例；拖动跳转 = 停掉、从目标词处重新起读。
/// - 双击任意词 = 从该词处起读（无论之前是否在播）。
/// - 语速（0.5–2.0）与声音（引擎英文声音枚举）在本页调、存设置，
///   每次开口都随 speak 参数重应用（见 tts.dart 的顺序说明）。
/// - 朗读进度同步回阅读进度（state.recordProgress，口径见
///   progress.dart）：范围事件/切段时记内存，暂停/退出时落盘；
///   听到结尾视同读完（markRead）。
/// - 本页不提供点词弹窗/选句：朗读时以听为先，正文只保留双击跳转
///   一种手势，避免与高亮跟随打架（取舍见 M10 报告）。
///
/// M10b 布局修正（真机反馈「界面错乱/语速改不了」）：
/// - 标题移出滚动区，作固定区块完整显示（见 _titleHeader）；
/// - 控制栏改三行：段控+进度 / 语速|音调并排 / 声音独占一行
///   （见 _controlBar 内的事故说明）；
/// - 新增音调（pitch）调节，与语速同链路（状态→通道→引擎）。
///
/// M20 朗读事故修复：
/// - 暂停先落状态并作废 utterance id 再停引擎，防迟到的 done
///   被误判成读完、自动跳段接着播（见 _togglePlay）；
/// - 高亮跟随滚动：深高亮滚出可视带时正文轻轻跟上
///   （见 _ensureWordVisible）。
///
/// M21 朗读进度与自动朗读：
/// - 朗读位置（段/句/段内字符偏移）随播放事件记进
///   state.listenProgress，暂停/退出时随 persistProgress 落盘；
///   听到结尾即清存档，下次从头（见 _recordListenPoint /
///   _advanceFrom 的收尾分支）；
/// - 进页先恢复存档位置（正文滚到该段、浅高亮落在该句），
///   第一帧画完后自动开口朗读——有存档从存档处，没有从头
///   （见 _restoreListenPoint 与 initState 的 post-frame 回调）。
///
/// M22 合成粒度与预缓存：
/// - Deepgram 合成改回多句打包（约 700 字符一片），句/词高亮
///   由片内两级时间轴估算（见 deepgram_tts.dart 的
///   SpeechTimeline）：分段事件现在是逐句到达的（同一 utterance
///   内多次），本页 _onSegmentStart 本来就按「新一段」处理，
///   恢复点随之逐句推进，存档粒度仍是句；
/// - 进页即整篇预缓存（见 _kickPrecache）：从恢复点起把剩余
///   全文的分片按顺序提前合成落盘，与自动朗读同时开跑、首片
///   最先备；暂停/退页经 _tts.stop 自动作废队列，恢复播放与
///   跳转时从新位置重新踢。
class ListenPage extends StatefulWidget {
  final Article article;
  final AppState state;

  const ListenPage({super.key, required this.article, required this.state});

  @override
  State<ListenPage> createState() => _ListenPageState();
}

class _ListenPageState extends State<ListenPage> {
  final TtsService _tts = TtsService();
  late final ListenIndex _index = buildListenIndex(widget.article.paragraphs);
  late final List<GlobalKey> _paraKeys = List.generate(
    widget.article.paragraphs.length,
    (_) => GlobalKey(),
  );
  final ScrollController _scroll = ScrollController();

  /// 正文 ListView 的锚点：算高亮词在不在可视区内用（见
  /// _ensureWordVisible）。
  final GlobalKey _listKey = GlobalKey();

  /// 当前段与「恢复点」：_resumeChar 是段内字符偏移，暂停后恢复、
  /// 跳转、换声音都从这里起读。
  int _para = 0;
  int _resumeChar = 0;

  /// 当前深高亮范围（正在读的词，段内字符口径）；-1 = 无词级高亮。
  int _hlStart = -1;
  int _hlEnd = -1;

  /// 当前浅高亮范围（正在读的这一段/句，段内字符口径，M18 两级
  /// 高亮）；-1 = 无。Deepgram 路由分片事件给出（一段），系统 TTS
  /// 由当前词所在的句子推导（见 _onRangeStart）。
  int _segStart = -1;
  int _segEnd = -1;

  /// 本次 utterance 的浅高亮是否由引擎分段事件给出（Deepgram 路）：
  /// 是则词事件只管深高亮，不再按句推导覆盖分段范围。
  bool _segFromEngine = false;

  bool _playing = false;
  bool? _available;

  /// 本次会话是否收到过范围事件（决定高亮是词级还是段落级降级）。
  bool _hasRange = false;

  /// utterance 序列：每次开口换新 id，迟到的旧事件按 id 不符丢弃。
  int _seq = 0;
  String _currentId = '';
  int _utterStartChar = 0;

  List<TtsVoice> _voices = [];
  double? _dragValue;

  /// 声音列表重试的计时器与等待者（见 _loadVoices）：dispose 时
  /// 一并掐掉/放行，不给页面留悬挂的计时器。
  Timer? _voiceRetryTimer;
  Completer<void>? _voiceRetryWaiter;

  @override
  void initState() {
    super.initState();
    _tts.onUtteranceDone = _onUtteranceDone;
    _tts.onRangeStart = _onRangeStart;
    _tts.onSegmentStart = _onSegmentStart;
    _loadVoices();
    // M21：先恢复上次的朗读存档（段/恢复点/浅高亮），再在第一帧
    // 画完后自动开口——有存档从存档处续听，没有从头。自动朗读
    // 走 _togglePlay 的正常播放路径（可用性检查、结尾复位都在
    // 那里），页面在这一帧间被退出时 mounted 守卫挡住。
    _restoreListenPoint();
    // M22：进页即踢整篇预缓存——与下面的自动朗读同时开跑，
    // 从恢复点起按顺序备，第一片最先。Deepgram 没启用时
    // precacheTexts 是静默无操作，系统 TTS 用户零感知。
    _kickPrecache();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_playing) _togglePlay();
    });
  }

  @override
  void dispose() {
    _voiceRetryTimer?.cancel();
    final waiter = _voiceRetryWaiter;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
    _tts.stop();
    // 朗读进度同步回阅读进度并落盘（徽标靠这次通知刷新）。
    widget.state.recordProgress(widget.article, _progressFraction);
    // M21：退出时把当前朗读位置记成存档（听到结尾的位置不记，
    // 见 _recordListenPoint 的结尾守卫——结尾存档已在收尾时清掉）。
    _recordListenPoint();
    unawaited(widget.state.persistProgress());
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadVoices() async {
    var voices = await _tts.listVoices();
    if (voices.isEmpty && mounted) {
      // 引擎可能还在绑定/初始化（init 回调没回来时原生侧只能报空表）：
      // 稍等再问一次，别把「暂时没有」当成「真的没有」——否则声音
      // 选择会被这一趟空表永久藏起来。只重试一次；页面先关掉时
      // dispose 会掐掉计时器并放行这里，不留尾巴。
      final waiter = Completer<void>();
      _voiceRetryWaiter = waiter;
      _voiceRetryTimer = Timer(const Duration(milliseconds: 800), () {
        if (!waiter.isCompleted) waiter.complete();
      });
      await waiter.future;
      _voiceRetryTimer = null;
      _voiceRetryWaiter = null;
      if (!mounted) return;
      voices = await _tts.listVoices();
    }
    if (!mounted) return;
    setState(() => _voices = voices);
  }

  /// 全文进度比例（0–1）：当前位置 = 当前段之前字符 + 段内位置
  /// （深高亮词优先，其次浅高亮段头，再次恢复点）。
  double get _progressFraction {
    if (_index.totalChars <= 0) return 0;
    final inPara = _hlStart >= 0
        ? _hlStart
        : (_segStart >= 0 ? _segStart : _resumeChar);
    return _index.progressAt(_para, inPara);
  }

  /// 某段里包含字符 [charPos] 的句子范围；找不到返回 (-1, -1)。
  (int, int) _sentenceSpanAt(int para, int charPos) {
    for (final (s, e) in sentenceSpansFor(widget.article.paragraphs[para])) {
      if (charPos >= s && charPos < e) return (s, e);
    }
    return (-1, -1);
  }

  /// 清空两级高亮（切段/停播时统一走这里，防漏清一层）。
  void _clearHighlights() {
    _hlStart = -1;
    _hlEnd = -1;
    _segStart = -1;
    _segEnd = -1;
    _segFromEngine = false;
  }

  /// 进页恢复（M21）：有朗读存档就把当前段/恢复点/浅高亮设到
  /// 存档位置（映射与容错在 listen.dart 的 listenResumePoint），
  /// 正文随后滚到该段；没有存档保持从头。initState 里调用，
  /// 字段直改即可（首帧还没画，不需要 setState）。
  void _restoreListenPoint() {
    final saved = widget.state.listenProgressFor(widget.article);
    if (saved == null) return;
    final spans = [
      for (final p in widget.article.paragraphs) sentenceSpansFor(p),
    ];
    final (para, char) = listenResumePoint(
      saved: saved,
      paraLengths: _index.paraLengths,
      sentenceSpans: spans,
    );
    _para = para;
    _resumeChar = char;
    final (s, e) = _sentenceSpanAt(para, char);
    if (s >= 0) {
      _segStart = s;
      _segEnd = e;
    }
    // 段落要等布局完才有渲染对象，滚动推迟到第一帧后。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ensureParaVisible(para);
    });
  }

  /// 踢一轮整篇预缓存（M22）：从当前位置（当前段的恢复点起，
  /// 含本段后半 + 后面所有段）按播放顺序把剩余全文交给
  /// Deepgram 路后台提前合成。文本口径与播放完全一致（播放读
  /// 的就是当前段从 _resumeChar 起的子串 + 后续整段），备好的
  /// 缓存文件正是播放时会查的那些。进页、恢复播放、跳转后
  /// 位置变了都走这里重踢（旧队列由代次自动作废）。
  void _kickPrecache() {
    final paras = widget.article.paragraphs;
    if (_para < 0 || _para >= paras.length) return;
    final first = paras[_para];
    final start = _resumeChar.clamp(0, first.length);
    _tts.precacheTexts([
      first.substring(start),
      for (var i = _para + 1; i < paras.length; i++) paras[i],
    ]);
  }

  /// 把当前位置记成朗读存档（M21）：段 + 句序号 + 段内字符偏移
  /// （恢复点 _resumeChar，本来就是词/分片起点）。播放事件、切段、
  /// 跳转、暂停、退出都走这里；只改 state 内存，落盘由
  /// persistProgress 在暂停/退出时统一做。
  /// 全文结尾的位置不记：听到结尾时存档已清（见 _advanceFrom），
  /// 退出时若把段尾位置再记回去，下次进来会停在空白段尾而不是
  /// 从头——结尾守卫与 _togglePlay 的「读完再播从头来」同口径。
  void _recordListenPoint() {
    final paras = widget.article.paragraphs;
    if (paras.isEmpty) return;
    if (_para >= paras.length - 1 && _resumeChar >= paras[_para].length) {
      return;
    }
    widget.state.recordListenProgress(
      widget.article,
      ListenProgress(
        para: _para,
        sentence:
            sentenceIndexAtChar(sentenceSpansFor(paras[_para]), _resumeChar),
        charOffset: _resumeChar,
      ),
    );
  }

  // ---------- 朗读控制 ----------

  Future<void> _togglePlay() async {
    if (_playing) {
      // 先作废当前 utterance 并落「已暂停」，再停引擎（M20 修复）：
      // stop 是异步的，Deepgram 的合成 done、系统 TTS stop 后经
      // onError 转发的 done 都会在这期间迟到——若 _playing 还挂着
      // true 且 id 没作废，它们会被误判成「这段读完了」，页面
      // 自动跳到下一段接着播，暂停直接变跳段（真机事故）。
      _currentId = '';
      setState(() => _playing = false);
      await _tts.stop();
      if (!mounted) return;
      // M21：暂停即存档——恢复点此刻就是 _resumeChar（当前词处），
      // 记完随 persistProgress 一起落盘。
      _recordListenPoint();
      unawaited(widget.state.persistProgress());
      return;
    }
    if (_available != true) {
      _available = await _tts.isAvailable();
    }
    // 自动朗读（M21）是异步进来的：等可用性检查期间页面可能
    // 已被退出，先确认还活着再 setState。
    if (!mounted) return;
    if (_available != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(TtsUnavailable().message)),
      );
      return;
    }
    // 读到结尾后再按播放：从头来。
    if (_para >= widget.article.paragraphs.length - 1 &&
        _resumeChar >= widget.article.paragraphs[_para].length) {
      _para = 0;
      _resumeChar = 0;
      // 位置已复位到开头：把存档一并改到开头，别让退出时的旧
      // 结尾存档（若有残留）下次又把人带回段尾。
      _recordListenPoint();
    }
    setState(() => _playing = true);
    // M22：暂停时队列已被 stop 作废，恢复播放从当前点重踢预缓存。
    _kickPrecache();
    await _speakFrom(_para, _resumeChar);
  }

  /// 从第 [para] 段的字符 [charOffset] 处起读（截取后半段开口）。
  Future<void> _speakFrom(int para, int charOffset) async {
    final full = widget.article.paragraphs[para];
    final start = charOffset.clamp(0, full.length);
    final text = full.substring(start);
    if (text.trim().isEmpty) {
      // 偏移落在段尾空白上：直接当这段读完，推进下一段。
      _advanceFrom(para);
      return;
    }
    final id = 'listen-${_seq++}';
    _currentId = id;
    _utterStartChar = start;
    _para = para;
    _resumeChar = start;
    _clearHighlights();
    try {
      final ok = await _tts.speak(
        id,
        text,
        rate: widget.state.ttsRate,
        pitch: widget.state.ttsPitch,
        voiceName: widget.state.ttsVoiceName,
      );
      if (!ok && mounted) {
        setState(() => _playing = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(TtsUnavailable().message)),
        );
      }
    } on TtsUnavailable catch (e) {
      if (!mounted) return;
      setState(() => _playing = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  /// 一段读完（或起读点落在段尾）：推进下一段，到底则收尾。
  void _advanceFrom(int donePara) {
    final next = donePara + 1;
    if (next >= widget.article.paragraphs.length) {
      setState(() {
        _playing = false;
        _resumeChar = widget.article.paragraphs[_para].length;
        _clearHighlights();
      });
      widget.state.recordProgress(widget.article, 1.0);
      widget.state.markRead(widget.article.id);
      // M21：整篇听完即清朗读存档——下次进这篇从头开始，
      // 不停在段尾。随下面这次 persistProgress 落盘。
      widget.state.clearListenProgress(widget.article);
      unawaited(widget.state.persistProgress());
      return;
    }
    setState(() {
      _para = next;
      _resumeChar = 0;
      _clearHighlights();
    });
    // M21：切段即更新存档点（新段段首），中途被杀也不回退太多。
    _recordListenPoint();
    _ensureParaVisible(next);
    if (_playing) _speakFrom(next, 0);
  }

  void _onUtteranceDone(String id) {
    if (!mounted || id != _currentId || !_playing) return;
    _advanceFrom(_para);
  }

  void _onRangeStart(String id, int start, int end) {
    if (!mounted || id != _currentId) return;
    _hasRange = true;
    final absStart = _utterStartChar + start;
    final absEnd = _utterStartChar + end;
    setState(() {
      _hlStart = absStart;
      _hlEnd = absEnd;
      _resumeChar = absStart;
      if (!_segFromEngine) {
        // 系统 TTS 没有分段事件：浅高亮 = 当前词所在的整句。
        final (s, e) = _sentenceSpanAt(_para, absStart);
        if (s >= 0) {
          _segStart = s;
          _segEnd = e;
        }
      }
    });
    widget.state.recordProgress(widget.article, _progressFraction);
    _recordListenPoint();
    _ensureWordVisible();
  }

  /// 分段事件（Deepgram 路）：浅高亮换到新一段，深高亮先清掉，
  /// 等这一段的词估算事件来再点亮；两级都算「有进度事件」。
  void _onSegmentStart(String id, int start, int end) {
    if (!mounted || id != _currentId) return;
    _hasRange = true;
    setState(() {
      _segFromEngine = true;
      _segStart = _utterStartChar + start;
      _segEnd = _utterStartChar + end;
      _hlStart = -1;
      _hlEnd = -1;
      _resumeChar = _utterStartChar + start;
    });
    widget.state.recordProgress(widget.article, _progressFraction);
    _recordListenPoint();
    _ensureWordVisible();
  }

  void _jumpToPara(int para) {
    if (para < 0 || para >= widget.article.paragraphs.length) return;
    final wasPlaying = _playing;
    _currentId = ''; // 同 _togglePlay：先作废，迟到的旧事件按 id 丢弃。
    _tts.stop();
    setState(() {
      _para = para;
      _resumeChar = 0;
      _clearHighlights();
    });
    // M21：手动跳段也是朗读位置，记进存档（退出重进停在这里）。
    _recordListenPoint();
    _ensureParaVisible(para);
    if (wasPlaying) {
      // M22：位置变了，预缓存队列从新段重踢（旧队列代次作废）。
      _kickPrecache();
      _speakFrom(para, 0);
    }
  }

  /// 跳到某个词处起读（滑条/双击共用）：停掉当前句，从该词开口。
  Future<void> _jumpToWord(ListenWord word) async {
    // 先作废当前 utterance 再 await stop：停旧句期间迟到的 done
    // 若被误判成读完，会抢先把下一段开口（同 _togglePlay 的事故）。
    _currentId = '';
    await _tts.stop();
    final (segS, segE) = _sentenceSpanAt(word.para, word.start);
    setState(() {
      _para = word.para;
      _resumeChar = word.start;
      _hlStart = word.start;
      _hlEnd = word.end;
      _segStart = segS;
      _segEnd = segE;
      _segFromEngine = false;
      _playing = true;
    });
    // M21：跳转落点即新存档点。
    _recordListenPoint();
    _ensureParaVisible(word.para);
    // M22：位置变了，预缓存队列从这个词所在的段重踢。
    _kickPrecache();
    await _speakFrom(word.para, word.start);
  }

  void _ensureParaVisible(int para) {
    final ctx = _paraKeys[para].currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeOut,
        alignment: 0.15,
      );
    }
  }

  /// 朗读跟随滚动（M20）：切段只保证整段可见，段内读到后半时
  /// 深高亮会一路走到屏外——不高跟的话等于后半段没高亮。
  /// 高亮词（无词时用浅高亮段）真的滚出可视带才轻轻跟上，
  /// 词还在带内就绝不动，避免和用户手动滚动打架。
  void _ensureWordVisible() {
    if (!_playing) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_playing || _para < 0) return;
      final start = _hlStart >= 0 ? _hlStart : _segStart;
      final end = _hlStart >= 0 ? _hlEnd : _segEnd;
      if (start < 0 || end <= start) return;
      final ro = _paraKeys[_para].currentContext?.findRenderObject();
      if (ro is! RenderParagraph) return;
      final boxes = ro.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: end),
      );
      if (boxes.isEmpty) return;
      final listBox = _listKey.currentContext?.findRenderObject();
      if (listBox is! RenderBox) return;
      final listTop = listBox.localToGlobal(Offset.zero).dy;
      final listBottom = listTop + listBox.size.height;
      final wordTop = ro.localToGlobal(Offset(0, boxes.first.top)).dy;
      final wordBottom = ro.localToGlobal(Offset(0, boxes.last.bottom)).dy;
      // 可视带上下各留 60px 边距：词在带内就不滚。
      if (wordTop >= listTop + 60 && wordBottom <= listBottom - 60) return;
      if (!_scroll.hasClients) return;
      final target = (_scroll.offset +
              (wordTop - listTop) -
              listBox.size.height * 0.3)
          .clamp(0.0, _scroll.position.maxScrollExtent);
      if ((target - _scroll.offset).abs() < 2) return;
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    });
  }

  // ---------- 双击定位 ----------

  int _wordOrdinalAt(int para, Offset localPosition) {
    final ro = _paraKeys[para].currentContext?.findRenderObject();
    // para 的 Key 挂在 RichText 上（见 build），渲染对象就是 RenderParagraph。
    if (ro is! RenderParagraph) return -1;
    final pos = ro.getPositionForOffset(localPosition);
    return _index.wordOrdinalAt(para, pos.offset);
  }

  void _onDoubleTapWord(int para, Offset localPosition) {
    final ord = _wordOrdinalAt(para, localPosition);
    if (ord < 0) return;
    final word = _index.wordAt(para, ord);
    if (word == null) return;
    if (_available != true) {
      // 双击也算发起朗读：先查可用性，不可用给友好提示。
      _tts.isAvailable().then((ok) {
        _available = ok;
        if (!ok) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(TtsUnavailable().message)),
            );
          }
          return;
        }
        _jumpToWord(word);
      });
      return;
    }
    _jumpToWord(word);
  }

  // ---------- 界面 ----------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final article = widget.article;
    final baseStyle = buildReaderTextStyle(
      widget.state.appearance,
      color: theme.colorScheme.onSurface,
    );
    final fraction = _dragValue ?? _progressFraction;
    return Scaffold(
      appBar: AppBar(
        title: const Text('朗读模式'),
        actions: [
          Center(
            child: Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Text(
                '第 ${_para + 1} / ${article.paragraphs.length} 段',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: theme.colorScheme.outline),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // 标题独立成固定区块（M10b）：M10 时标题是正文 ListView 的
          // 第一个孩子，朗读自动滚动跟随时标题被卷到顶栏下面、首行
          // 被裁（真机反馈「界面错乱」之一）。标题不进滚动区，就
          // 永远完整可见，也不会被段落定位滚动顶走。
          _titleHeader(context),
          Expanded(
            child: ListView(
              key: _listKey,
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(22, 10, 22, 24),
              children: [
                for (var i = 0; i < article.paragraphs.length; i++) ...[
                  AnimatedOpacity(
                    duration: const Duration(milliseconds: 220),
                    opacity: (!_playing || i == _para) ? 1.0 : 0.48,
                    child: Container(
                      decoration: _paraDecoration(theme, i),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onDoubleTapDown: (d) =>
                            _onDoubleTapWord(i, d.localPosition),
                        child: RichText(
                          key: _paraKeys[i],
                          text: TextSpan(
                              children: _spansFor(theme, baseStyle, i)),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ],
            ),
          ),
          _controlBar(context, fraction),
        ],
      ),
    );
  }

  /// 固定标题区：标题 + 来源小字 + 一条分隔线。不随正文滚动，
  /// 不给标题设强制行高（真机主题字体的自然行高大于 1.35 时，
  /// 强制行高会让首行字形溢出布局盒、被滚动视口裁掉——这正是
  /// M10 标题在真机上「半行被吃」的另一半成因）。
  Widget _titleHeader(BuildContext context) {
    final theme = Theme.of(context);
    final article = widget.article;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(22, 12, 22, 10),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            article.title,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w700,
              fontFamily: widget.state.appearance.fontFamily.fontFamily,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '${article.source} · ${article.wordCount} 词',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.outline),
          ),
        ],
      ),
    );
  }

  /// 段落底纹：词级高亮不可用（引擎不发范围事件）时的段落级降级——
  /// 正在读的整段上底纹；在播且有词级高亮时不叠加，避免双重强调。
  BoxDecoration? _paraDecoration(ThemeData theme, int i) {
    if (i == _para && _playing && !_hasRange) {
      return BoxDecoration(
        color: theme.colorScheme.secondaryContainer.withOpacity(0.55),
        borderRadius: BorderRadius.circular(10),
      );
    }
    return null;
  }

  List<TextSpan> _spansFor(ThemeData theme, TextStyle baseStyle, int para) {
    final tokens = tokenizeParagraph(widget.article.paragraphs[para]);
    final ordinals = wordOrdinalsOf(tokens);
    final words = _index.words[para];
    final spans = <TextSpan>[];
    var pos = 0;
    for (var i = 0; i < tokens.length; i++) {
      final tok = tokens[i];
      final tokStart = pos;
      pos += tok.length;
      final tokEnd = pos;
      final ord = ordinals[i];
      var style = baseStyle;
      if (para == _para) {
        // 浅高亮（正在读的这一段/句）：与范围有交叠的 token 全部
        // 上底色——词间空格也是 token，交叠判定让整段连续覆盖、
        // 不漏缝（M18 主人要求）。
        if (_segStart >= 0 && tokStart < _segEnd && tokEnd > _segStart) {
          style = style.copyWith(
            backgroundColor: theme.colorScheme.primary.withOpacity(0.13),
          );
        }
        // 深高亮（正在读的词）：盖在浅高亮之上，更深一档 + 加粗。
        if (ord >= 0 && _hlStart >= 0) {
          final w = words[ord];
          if (w.start < _hlEnd && w.end > _hlStart) {
            style = style.copyWith(
              backgroundColor: theme.colorScheme.primary.withOpacity(0.32),
              fontWeight: FontWeight.w700,
            );
          }
        }
      }
      spans.add(TextSpan(text: tok, style: style));
    }
    return spans;
  }

  Widget _controlBar(BuildContext context, double fraction) {
    final theme = Theme.of(context);
    final st = widget.state;
    final lastPara = widget.article.paragraphs.length - 1;
    return Material(
      elevation: 8,
      color: theme.colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.skip_previous),
                    tooltip: '上一段',
                    onPressed: _para > 0 ? () => _jumpToPara(_para - 1) : null,
                  ),
                  IconButton(
                    iconSize: 40,
                    icon: Icon(_playing
                        ? Icons.pause_circle_filled
                        : Icons.play_circle_filled),
                    tooltip: _playing ? '暂停' : '播放',
                    onPressed: _togglePlay,
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_next),
                    tooltip: '下一段',
                    onPressed:
                        _para < lastPara ? () => _jumpToPara(_para + 1) : null,
                  ),
                  Expanded(
                    child: Slider(
                      key: const ValueKey('listen-progress-slider'),
                      value: fraction.clamp(0.0, 1.0),
                      onChangeStart: (v) =>
                          setState(() => _dragValue = v),
                      onChanged: (v) => setState(() => _dragValue = v),
                      onChangeEnd: (v) {
                        setState(() => _dragValue = null);
                        final (para, word) = _index.wordAtProgress(v);
                        if (word != null) {
                          if (_playing) {
                            _jumpToWord(word);
                          } else {
                            // 没在播时拖滑条只定位不起读。先作废旧
                            // utterance，防迟到的范围事件把刚定位好
                            // 的高亮覆盖掉。
                            _currentId = '';
                            _tts.stop();
                            final (segS, segE) =
                                _sentenceSpanAt(para, word.start);
                            setState(() {
                              _para = para;
                              _resumeChar = word.start;
                              _hlStart = word.start;
                              _hlEnd = word.end;
                              _segStart = segS;
                              _segEnd = segE;
                              _segFromEngine = false;
                            });
                            // M21：滑条定位也是朗读位置，记进存档。
                            _recordListenPoint();
                            _ensureParaVisible(para);
                          }
                        }
                      },
                    ),
                  ),
                  SizedBox(
                    width: 42,
                    child: Text(
                      '${(fraction * 100).round()}%',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
              // 第二行：语速 | 音调 并排（M10b）。
              // M10 的教训：语速滑条曾与声音下拉同处一行，下拉按最长
              // 声音名的固有宽度占位（Google 声音名动辄 25+ 字符），
              // 把 Expanded 的语速滑条挤到 0 宽——真机上滑块圆点压在
              // 「语速」二字上、根本拖不动（本机 widget 测试实测：
              // 该行溢出 307px、语速滑条宽 0）。现在语速/音调各占
              // 半行、声音独占第三行，谁也饿不死谁。
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: _ratePitchGroup(
                      context,
                      icon: Icons.speed,
                      label: '语速',
                      sliderKey: const ValueKey('listen-rate-slider'),
                      value: st.ttsRate,
                      valueText: '${st.ttsRate.toStringAsFixed(2)}x',
                      onChanged: (v) {
                        st.setTtsRate(v);
                        // 正在播的这句立刻跟上新语速（多数引擎即时
                        // 生效）；下一段开口时还会随 speak 参数重应用。
                        _tts.setRate(v);
                        setState(() {});
                      },
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: _ratePitchGroup(
                      context,
                      icon: Icons.graphic_eq,
                      label: '音调',
                      sliderKey: const ValueKey('listen-pitch-slider'),
                      value: st.ttsPitch,
                      valueText: st.ttsPitch.toStringAsFixed(2),
                      onChanged: (v) {
                        st.setTtsPitch(v);
                        _tts.setPitch(v);
                        setState(() {});
                      },
                    ),
                  ),
                ],
              ),
              // 第三行：声音选择（引擎只有 0/1 个英文声音时不显示）。
              // 下拉放进 Expanded 并开 isExpanded：宽度由剩余空间
              // 决定、长名字省略号截断，不再反过来挤压其他控件。
              if (_voices.length > 1)
                Row(
                  children: [
                    const Icon(Icons.record_voice_over_outlined, size: 19),
                    const SizedBox(width: 6),
                    Text('声音', style: theme.textTheme.bodyMedium),
                    const SizedBox(width: 8),
                    Expanded(
                      child: DropdownButton<String>(
                        isExpanded: true,
                        value: _voices.any((v) => v.name == st.ttsVoiceName)
                            ? st.ttsVoiceName
                            : '',
                        underline: const SizedBox.shrink(),
                        items: [
                          const DropdownMenuItem(
                              value: '', child: Text('默认声音')),
                          for (final v in _voices)
                            DropdownMenuItem(
                              value: v.name,
                              child: Text(
                                v.locale.isEmpty
                                    ? v.name
                                    : '${v.name}（${v.locale}）',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (name) {
                          if (name == null) return;
                          st.setTtsVoiceName(name);
                          setState(() {});
                          // 正在播：从当前词处用新声音重读，立刻能听出区别。
                          if (_playing) _speakFrom(_para, _resumeChar);
                        },
                      ),
                    ),
                  ],
                ),
              if (!_hasRange && _playing)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '当前引擎不提供逐词进度，高亮按段落显示',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.outline),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 语速/音调共用的小控件组：图标 + 标签 + 滑条 + 数值。
  /// 滑条在 Expanded 里，父级给多少宽就用多少（半行约 150dp 起，
  /// 足够拖动）；数值定宽右对齐，两组对齐好看。
  Widget _ratePitchGroup(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Key sliderKey,
    required double value,
    required String valueText,
    required ValueChanged<double> onChanged,
  }) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 19),
        const SizedBox(width: 6),
        Text(label, style: theme.textTheme.bodyMedium),
        Expanded(
          child: Slider(
            key: sliderKey,
            value: value,
            min: 0.5,
            max: 2.0,
            divisions: 6,
            label: valueText,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(
            valueText,
            style: theme.textTheme.bodySmall,
            textAlign: TextAlign.right,
          ),
        ),
      ],
    );
  }
}

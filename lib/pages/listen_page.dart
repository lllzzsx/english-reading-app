import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;

import '../appearance.dart';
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
/// - 进度滑条按全文字符比例；拖动跳转 = 停掉、从目标词处重新起读。
/// - 双击任意词 = 从该词处起读（无论之前是否在播）。
/// - 语速（0.5–2.0）与声音（引擎英文声音枚举）在本页调、存设置，
///   每次开口都随 speak 参数重应用（见 tts.dart 的顺序说明）。
/// - 朗读进度同步回阅读进度（state.recordProgress，口径见
///   progress.dart）：范围事件/切段时记内存，暂停/退出时落盘；
///   听到结尾视同读完（markRead）。
/// - 本页不提供点词弹窗/选句：朗读时以听为先，正文只保留双击跳转
///   一种手势，避免与高亮跟随打架（取舍见 M10 报告）。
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

  /// 当前段与「恢复点」：_resumeChar 是段内字符偏移，暂停后恢复、
  /// 跳转、换声音都从这里起读。
  int _para = 0;
  int _resumeChar = 0;

  /// 当前高亮范围（段内字符口径）；-1 = 无词级高亮（降级看段底纹）。
  int _hlStart = -1;
  int _hlEnd = -1;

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

  @override
  void initState() {
    super.initState();
    _tts.onUtteranceDone = _onUtteranceDone;
    _tts.onRangeStart = _onRangeStart;
    _loadVoices();
  }

  @override
  void dispose() {
    _tts.stop();
    // 朗读进度同步回阅读进度并落盘（徽标靠这次通知刷新）。
    widget.state.recordProgress(widget.article, _progressFraction);
    unawaited(widget.state.persistProgress());
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadVoices() async {
    final voices = await _tts.listVoices();
    if (!mounted) return;
    setState(() => _voices = voices);
  }

  /// 全文进度比例（0–1）：当前位置 = 当前段之前字符 + 段内位置。
  double get _progressFraction {
    if (_index.totalChars <= 0) return 0;
    final inPara = _hlStart >= 0 ? _hlStart : _resumeChar;
    return _index.progressAt(_para, inPara);
  }

  // ---------- 朗读控制 ----------

  Future<void> _togglePlay() async {
    if (_playing) {
      await _tts.stop();
      if (!mounted) return;
      setState(() => _playing = false);
      unawaited(widget.state.persistProgress());
      return;
    }
    if (_available != true) {
      _available = await _tts.isAvailable();
    }
    if (_available != true) {
      if (!mounted) return;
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
    }
    setState(() => _playing = true);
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
    _hlStart = -1;
    _hlEnd = -1;
    try {
      final ok = await _tts.speak(
        id,
        text,
        rate: widget.state.ttsRate,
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
        _hlStart = -1;
        _hlEnd = -1;
      });
      widget.state.recordProgress(widget.article, 1.0);
      widget.state.markRead(widget.article.id);
      unawaited(widget.state.persistProgress());
      return;
    }
    setState(() {
      _para = next;
      _resumeChar = 0;
      _hlStart = -1;
      _hlEnd = -1;
    });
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
    setState(() {
      _hlStart = _utterStartChar + start;
      _hlEnd = _utterStartChar + end;
      _resumeChar = _utterStartChar + start;
    });
    widget.state.recordProgress(widget.article, _progressFraction);
  }

  void _jumpToPara(int para) {
    if (para < 0 || para >= widget.article.paragraphs.length) return;
    final wasPlaying = _playing;
    _tts.stop();
    setState(() {
      _para = para;
      _resumeChar = 0;
      _hlStart = -1;
      _hlEnd = -1;
    });
    _ensureParaVisible(para);
    if (wasPlaying) _speakFrom(para, 0);
  }

  /// 跳到某个词处起读（滑条/双击共用）：停掉当前句，从该词开口。
  Future<void> _jumpToWord(ListenWord word) async {
    await _tts.stop();
    setState(() {
      _para = word.para;
      _resumeChar = word.start;
      _hlStart = word.start;
      _hlEnd = word.end;
      _playing = true;
    });
    _ensureParaVisible(word.para);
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
          Expanded(
            child: ListView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(22, 12, 22, 24),
              children: [
                Text(
                  article.title,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    height: 1.35,
                    fontFamily: 'Georgia',
                  ),
                ),
                const SizedBox(height: 14),
                for (var i = 0; i < article.paragraphs.length; i++) ...[
                  Container(
                    decoration: _paraDecoration(theme, i),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 4),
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
                  const SizedBox(height: 10),
                ],
              ],
            ),
          ),
          _controlBar(context, fraction),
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
    for (var i = 0; i < tokens.length; i++) {
      final tok = tokens[i];
      final ord = ordinals[i];
      var style = baseStyle;
      if (para == _para && ord >= 0 && _hlStart >= 0) {
        final w = words[ord];
        // 与高亮字符范围有交叠的词 = 正在读的词（karaoke 高亮）。
        if (w.start < _hlEnd && w.end > _hlStart) {
          style = style.copyWith(
            backgroundColor: theme.colorScheme.primary.withOpacity(0.28),
            fontWeight: FontWeight.w700,
          );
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
                            // 没在播时拖滑条只定位不起读。
                            _tts.stop();
                            setState(() {
                              _para = para;
                              _resumeChar = word.start;
                              _hlStart = word.start;
                              _hlEnd = word.end;
                            });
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
              Row(
                children: [
                  const Icon(Icons.speed, size: 19),
                  const SizedBox(width: 6),
                  Text('语速', style: theme.textTheme.bodyMedium),
                  Expanded(
                    child: Slider(
                      value: st.ttsRate,
                      min: 0.5,
                      max: 2.0,
                      divisions: 6,
                      label: '${st.ttsRate.toStringAsFixed(2)}x',
                      onChanged: (v) {
                        st.setTtsRate(v);
                        // 正在播的这句立刻跟上新语速（多数引擎即时生效）。
                        _tts.setRate(v);
                        setState(() {});
                      },
                    ),
                  ),
                  SizedBox(
                    width: 44,
                    child: Text(
                      '${st.ttsRate.toStringAsFixed(2)}x',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  // 声音选择：引擎只有 0/1 个英文声音时不显示（没得选）。
                  if (_voices.length > 1) ...[
                    const SizedBox(width: 4),
                    const Icon(Icons.record_voice_over_outlined, size: 19),
                    const SizedBox(width: 6),
                    DropdownButton<String>(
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
                  ],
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
}

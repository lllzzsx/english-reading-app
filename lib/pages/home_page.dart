import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ai_search.dart';
import '../appearance.dart';
import '../dict_search.dart';
import '../export.dart';
import '../feed.dart';
import '../models.dart';
import '../number_words.dart';
import '../phrases.dart';
import '../progress.dart';
import '../sentence.dart';
import '../services.dart';
import '../state.dart';
import '../store.dart';
import '../translation.dart';
import '../tts.dart';
import '../widgets/analysis_sheet.dart';
import '../widgets/cover_image.dart';
import '../widgets/number_sheet.dart';
import '../widgets/tier_badge.dart';
import '../widgets/update_card.dart';
import '../widgets/word_sheet.dart';
import 'reader_page.dart';
import 'review_page.dart';
import 'word_page.dart';

/// 按压缩放反馈（M5 阶段 B）：手指按下时整卡轻微缩到 0.98，抬起回弹。
/// 用 Listener 只听指针按下/抬起，不拦截手势，卡内的 InkWell 水波纹
/// 与点击照常工作。
class _PressScale extends StatefulWidget {
  final Widget child;
  const _PressScale({required this.child});

  @override
  State<_PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<_PressScale> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _down ? 0.98 : 1.0,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// 朗读引擎诊断卡（M5 阶段 C）：进设置页即查一次系统 TTS 的真实状态，
/// 区分「没装引擎 / 引擎在但 App 没绑上 / 英文语音数据缺失 / 就绪」，
/// 并给对应的解决指引，不再只有一句笼统的「朗读不可用」。
class _TtsDiagnosisCard extends StatefulWidget {
  const _TtsDiagnosisCard();

  @override
  State<_TtsDiagnosisCard> createState() => _TtsDiagnosisCardState();
}

class _TtsDiagnosisCardState extends State<_TtsDiagnosisCard> {
  final TtsService _tts = TtsService();
  TtsDiagnosis? _diagnosis;
  bool _checking = true;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() => _checking = true);
    final d = await _tts.diagnose();
    if (!mounted) return;
    setState(() {
      _diagnosis = d;
      _checking = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = _diagnosis;
    final hintStyle = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.outline, height: 1.5);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.record_voice_over_outlined),
                const SizedBox(width: 8),
                Text('朗读引擎',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const Spacer(),
                TextButton(
                  onPressed: _checking ? null : _check,
                  child: const Text('重新检测'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            if (_checking || d == null)
              Text('检测中…', style: hintStyle)
            else ...[
              Text('朗读引擎：${d.summary}', style: theme.textTheme.bodyMedium),
              const SizedBox(height: 6),
              if (d.ready)
                Text('一切就绪，阅读页点右上角的朗读按钮就能听。', style: hintStyle)
              else if (!d.enginePresent)
                Text(
                  '这台手机没装（或没启用）文字转语音引擎。去 系统设置 → '
                  '更多设置 → 语言与输入法 → 文字转语音（不同品牌位置略有差异），'
                  '装一个支持英文的引擎（如 Google 文字转语音、讯飞）后再回来点「重新检测」。',
                  style: hintStyle,
                )
              else if (d.bindFailed)
                Text(
                  '引擎已经装上了，但 App 这次没能连上它。先点「重新检测」再试一次；'
                  '还不行的话，去 系统设置 → 文字转语音，把首选引擎重新选一遍'
                  '（选别的再选回来也行），然后彻底关掉 App 重开再检测。',
                  style: hintStyle,
                )
              else if (d.englishMissingData) ...[
                Text(
                  '引擎装了，但英文语音数据还没下完。点下面按钮去装，'
                  '装完回来点「重新检测」。',
                  style: hintStyle,
                ),
                const SizedBox(height: 8),
                FilledButton.tonal(
                  onPressed: () async {
                    final ok = await _tts.installVoiceData();
                    if (!context.mounted) return;
                    if (!ok) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text('没能拉起安装页，去系统设置的「文字转语音」里手动下载英文语音')),
                      );
                    }
                  },
                  child: const Text('安装英文语音数据'),
                ),
              ] else
                Text(
                  '引擎在，但它不支持英文语音。去 系统设置 → 文字转语音，'
                  '换一个支持英文的引擎（如 Google 文字转语音、讯飞）再试。',
                  style: hintStyle,
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 今日页顶部的查词搜索框（M5 阶段 D）：边打边出候选——
/// 前缀/包含/拼写纠错/中文反查四档匹配（dict_search.dart）；
/// 词形还原能命中的（如打 gives 命中 give）把原形词条顶到第一位。
/// 点候选或回车进查词详情页；没命中明说未收录，不假装有结果。
class _DictSearchBar extends StatefulWidget {
  final DataService data;
  final DictionaryService dictService;
  final AppState state;

  const _DictSearchBar({
    required this.data,
    required this.dictService,
    required this.state,
  });

  @override
  State<_DictSearchBar> createState() => _DictSearchBarState();
}

class _DictSearchBarState extends State<_DictSearchBar> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  String _query = '';
  bool _focused = false;

  // AI 找词（M23）：结果只属于发起时的那个查询，查询一改就作废，
  // 免得旧结果挂在新输入下面误导。
  bool _aiBusy = false;
  List<AiWordSuggestion>? _aiResults;
  String? _aiError;
  String _aiQuery = '';

  @override
  void initState() {
    super.initState();
    // 候选下拉只在聚焦时出现：进文章再返回后焦点已清（见
    // _HomePageState._openArticle），下拉不会连同键盘一起自己冒出来。
    _focusNode.addListener(() {
      if (_focused != _focusNode.hasFocus) {
        setState(() => _focused = _focusNode.hasFocus);
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  List<DictEntry> get _results {
    if (_query.trim().isEmpty) return const [];
    final hits = searchDict(widget.data.dict.values, _query);
    // 词形还原命中（gives → give）优先：原形词条顶到第一位。
    final looked = widget.dictService.lookup(_query);
    final exact = looked.entry;
    if (exact != null && !hits.any((e) => e.word == exact.word)) {
      return [exact, ...hits].take(8).toList();
    }
    return hits;
  }

  /// 短语命中（M23）：与单词结果并列的一组，渲染在下拉下半区。
  List<PhraseEntry> get _phraseResults {
    if (_query.trim().isEmpty) return const [];
    return searchPhrases(widget.data.phrases, _query);
  }

  void _openEntry(DictEntry entry) => _openWord(entry.word);

  /// 按词开详情页（M23 起 AI 候选也走这里）：词典里有就进词条页，
  /// 没有 lookup 会给出空结果，详情页自有未收录词的 AI 释义兜底。
  void _openWord(String word) {
    // 离开前主动收键盘清焦点（M10 焦点残留 bug）：不然从详情页
    // 返回时焦点还在搜索框，输入法会自动弹起。搜索文本保留。
    _focusNode.unfocus();
    final r = widget.dictService.lookup(word);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => WordDetailPage(
          result: r,
          dictService: widget.dictService,
          state: widget.state,
          data: widget.data,
        ),
      ),
    );
  }

  /// 短语命中（M23）：点开底部小卡看中文义，组成词里在词典中的
  /// 做成小片，点哪个进哪个词条页。
  void _openPhrase(PhraseEntry p) {
    _focusNode.unfocus();
    final theme = Theme.of(context);
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(p.phrase,
                  style: theme.textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(p.zh, style: theme.textTheme.bodyMedium),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final w in p.words)
                    if (widget.dictService.lookup(w).entry != null)
                      ActionChip(
                        label: Text(w),
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          _openWord(w);
                        },
                      ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// AI 找词（M23）：把当前查询交给 AI 推荐候选，结果挂在下拉底部。
  Future<void> _runAiSearch() async {
    final q = _query.trim();
    if (q.isEmpty || _aiBusy) return;
    setState(() {
      _aiBusy = true;
      _aiError = null;
      _aiQuery = q;
    });
    try {
      final list = await widget.state.fetchAiWordSuggestions(q);
      if (!mounted) return;
      setState(() {
        _aiBusy = false;
        _aiResults = list;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _aiBusy = false;
        _aiError = e is TranslationError ? e.message : 'AI 找词失败，稍后再试';
      });
    }
  }

  /// 数字卡入口（M14）：查询是纯数字或英文数字词时置顶一条，
  /// 点开整页数字卡。与词典结果并存（数字词如 twenty 本身也在
  /// 词典里，数字卡只是更直接的答案，排在最前面）。
  NumberCardData? get _numCard => numberCardForQuery(_query);

  void _openNumberCard(NumberCardData data) {
    _focusNode.unfocus();
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => NumberCardPage(data: data)),
    );
  }

  void _submit() {
    final results = _results;
    final numCard = _numCard;
    if (numCard != null) {
      _openNumberCard(numCard);
    } else if (results.isNotEmpty) {
      _openEntry(results.first);
    } else if (_query.trim().isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('「${_query.trim()}」未收录（词典共 ${widget.data.dict.length} 词）')),
      );
    }
  }

  /// 候选词标题的富文本（M8）：单词 + 音标，命中的子串用主题色加粗
  /// 高亮（英文查询切单词本身）。字形全走主题 textTheme，四套主题一致。
  TextSpan _wordSpan(BuildContext context, DictEntry e) {
    final theme = Theme.of(context);
    final base = (theme.textTheme.bodyLarge ?? const TextStyle()).copyWith(
      fontWeight: FontWeight.w600,
      color: theme.colorScheme.onSurface,
    );
    final hit = base.copyWith(
      color: theme.colorScheme.primary,
      fontWeight: FontWeight.w800,
    );
    return TextSpan(children: [
      for (final seg in splitByMatch(e.word, _query))
        TextSpan(text: seg.$1, style: seg.$2 ? hit : base),
      if (e.phonetic.isNotEmpty)
        TextSpan(
          text: '  /${e.phonetic}/',
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.outline),
        ),
    ]);
  }

  /// 候选副标题（译文首行）：中文反查时把命中的中文片段同样高亮。
  TextSpan _translationSpan(BuildContext context, DictEntry e) {
    final theme = Theme.of(context);
    final base = (theme.textTheme.bodyMedium ?? const TextStyle())
        .copyWith(color: theme.colorScheme.onSurfaceVariant);
    final firstLine = e.translation.split('\n').first;
    if (!_query.contains(RegExp(r'[\u4e00-\u9fff]'))) {
      return TextSpan(text: firstLine, style: base);
    }
    final hit = base.copyWith(
      color: theme.colorScheme.primary,
      fontWeight: FontWeight.w700,
    );
    return TextSpan(children: [
      for (final seg in splitByMatch(firstLine, _query))
        TextSpan(text: seg.$1, style: seg.$2 ? hit : base),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final results = _results;
    final phrases = _phraseResults;
    final numCard = _numCard;
    // 下拉只在「聚焦中且有输入」时出现：返回今日页焦点已清，
    // 就算搜索文本还在，下拉也不会自己展开（M10）。
    final showDropdown = _focused && _query.trim().isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // M8 抛光：圆角加大、底色与柔和阴影交给外层容器，输入框本身
        // 无边框；聚焦时阴影换成主题色描边感（边框由 focusedBorder 给）。
        Container(
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: theme.shadowColor.withOpacity(0.10),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: TextField(
            controller: _controller,
            focusNode: _focusNode,
            textInputAction: TextInputAction.search,
            style: theme.textTheme.bodyLarge,
            decoration: InputDecoration(
              // 保持 hintText 为空（M10 极简搜索框约定，且与 m10_test 断言一致）。
              prefixIcon: Icon(Icons.search_rounded,
                  color: theme.colorScheme.primary.withOpacity(0.85)),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        _controller.clear();
                        setState(() => _query = '');
                      },
                    ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(18),
                borderSide: BorderSide.none,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(18),
                borderSide: BorderSide(
                  color: theme.colorScheme.outlineVariant.withOpacity(0.6),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(18),
                borderSide: BorderSide(
                  color: theme.colorScheme.primary,
                  width: 1.4,
                ),
              ),
              filled: false,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            ),
            onChanged: (v) => setState(() {
              _query = v;
              // 查询变了，上一轮的 AI 找词结果作废（M23）。
              if (_aiQuery != v.trim()) {
                _aiResults = null;
                _aiError = null;
              }
            }),
            onSubmitted: (_) => _submit(),
          ),
        ),
        if (showDropdown) ...[
          const SizedBox(height: 10),
          Card(
            elevation: 4,
            shadowColor: theme.shadowColor.withOpacity(0.35),
            margin: EdgeInsets.zero,
            color: theme.colorScheme.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (results.isEmpty &&
                    numCard == null &&
                    phrases.isEmpty &&
                    _aiResults == null &&
                    !_aiBusy)
                  ListTile(
                    leading: const Icon(Icons.search_off_outlined),
                    title: Text('「${_query.trim()}」未收录'),
                    subtitle: const Text('换个拼写试试，或输入中文意思反查；也可以让 AI 帮你找词'),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 6),
                  ),
                      if (numCard != null) ...[
                        ListTile(
                          leading: Icon(Icons.calculate_outlined,
                              color: theme.colorScheme.primary),
                          title: Text(numCard.token,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                  fontWeight: FontWeight.w700)),
                          subtitle: Text('${numCard.reading} · 数字卡',
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: Icon(Icons.chevron_right,
                              size: 18, color: theme.colorScheme.outline),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 6),
                          onTap: () => _openNumberCard(numCard),
                        ),
                        if (results.isNotEmpty)
                          Divider(
                            height: 1,
                            indent: 16,
                            endIndent: 16,
                            color: theme.colorScheme.outlineVariant
                                .withOpacity(0.5),
                          ),
                      ],
                      for (var i = 0; i < results.length; i++) ...[
                        if (i > 0)
                          Divider(
                            height: 1,
                            indent: 16,
                            endIndent: 16,
                            color: theme.colorScheme.outlineVariant
                                .withOpacity(0.5),
                          ),
                        ListTile(
                          title: RichText(
                            text: _wordSpan(context, results[i]),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: RichText(
                            text: _translationSpan(context, results[i]),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Icon(Icons.chevron_right,
                              size: 18, color: theme.colorScheme.outline),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 6),
                          onTap: () => _openEntry(results[i]),
                        ),
                      ],
                      // 短语区（M23）：与单词结果并列，段头小标题分隔。
                      if (phrases.isNotEmpty) ...[
                        Divider(
                          height: 1,
                          indent: 16,
                          endIndent: 16,
                          color: theme.colorScheme.outlineVariant
                              .withOpacity(0.5),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text('短语',
                                style: theme.textTheme.labelLarge?.copyWith(
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.w700)),
                          ),
                        ),
                        for (final p in phrases)
                          ListTile(
                            title: Text(p.phrase,
                                style: theme.textTheme.bodyLarge?.copyWith(
                                    fontWeight: FontWeight.w600),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            subtitle: Text(p.zh,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            trailing: Icon(Icons.chevron_right,
                                size: 18, color: theme.colorScheme.outline),
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 6),
                            onTap: () => _openPhrase(p),
                          ),
                      ],
                      // AI 找词区（M23）：没触发时是一条入口；触发后
                      // 换成忙碌态/候选列表。查询一改结果自动作废。
                      Divider(
                        height: 1,
                        indent: 16,
                        endIndent: 16,
                        color:
                            theme.colorScheme.outlineVariant.withOpacity(0.5),
                      ),
                      if (_aiBusy)
                        const ListTile(
                          leading: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          title: Text('AI 正在帮你想词…'),
                          contentPadding: EdgeInsets.symmetric(
                              horizontal: 16, vertical: 6),
                        )
                      else if (_aiResults == null)
                        ListTile(
                          leading: Icon(Icons.auto_awesome,
                              color: theme.colorScheme.primary),
                          title: const Text('让 AI 帮你找词'),
                          subtitle: Text(_aiError ?? '按中文意思或模糊描述推荐候选词'),
                          trailing: Icon(Icons.chevron_right,
                              size: 18, color: theme.colorScheme.outline),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 6),
                          onTap: _runAiSearch,
                        )
                      else ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text('AI 推荐',
                                style: theme.textTheme.labelLarge?.copyWith(
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.w700)),
                          ),
                        ),
                        if (_aiResults!.isEmpty)
                          const ListTile(
                            title: Text('AI 也没想出来，换个说法试试'),
                            contentPadding: EdgeInsets.symmetric(
                                horizontal: 16, vertical: 6),
                          ),
                        for (final s in _aiResults!)
                          ListTile(
                            title: Text(s.word,
                                style: theme.textTheme.bodyLarge?.copyWith(
                                    fontWeight: FontWeight.w600),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            subtitle: Text(s.zh,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            trailing: Icon(Icons.chevron_right,
                                size: 18, color: theme.colorScheme.outline),
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 6),
                            onTap: () => _openWord(s.word),
                          ),
                      ],
                    ],
                  ),
          ),
        ],
      ],
    );
  }
}

/// 阅读状态徽标（M10）：读完 = 主色「✓ 读完」；读中 = 「读中 N%」；
/// 未读不显示（返回 null，列表保持干净）。今日卡片与文章库行共用，
/// 颜色全走 colorScheme，四套主题都成立。
Widget? readStatusBadge(BuildContext context, AppState state, Article a) {
  final theme = Theme.of(context);
  final status = state.statusFor(a);
  if (status == ReadingStatus.unread) return null;
  final finished = status == ReadingStatus.finished;
  final color =
      finished ? theme.colorScheme.primary : theme.colorScheme.secondary;
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: color.withOpacity(0.14),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (finished) ...[
          Icon(Icons.check, size: 12, color: color),
          const SizedBox(width: 2),
        ],
        Text(
          finished ? '读完' : '读中 ${state.progressFor(a)}%',
          style: theme.textTheme.labelSmall?.copyWith(
            color: color,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    ),
  );
}

Color bandColor(String band) {
  switch (band) {
    case '简单':
      return const Color(0xFF2E9E5B);
    case '中等':
      return const Color(0xFFD9930D);
    case '困难':
      return const Color(0xFFC24545);
    default:
      return const Color(0xFF64748B);
  }
}

class HomePage extends StatefulWidget {
  final DataService data;
  final DictionaryService dictService;
  final AppState state;

  const HomePage({
    super.key,
    required this.data,
    required this.dictService,
    required this.state,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = 0;

  /// 收藏聚合页里当前看的子模块：0 文章 / 1 句子（两个模块各自独立列表）。
  int _favHubIndex = 0;

  /// 文章库搜索词（按标题/来源过滤）。
  String _libraryQuery = '';

  /// 文章库状态筛选（M10）：null = 全部；只在本次会话内有效，
  /// 不持久化（每次进 App 回到「全部」，免得上次的筛选让人以为文章丢了）。
  ReadingStatus? _libraryStatus;

  /// 生词本分层筛选（M11）：null = 全部；'ky' = 考研；'nonKy' = 非考研
  /// （ext 与 prop）。与文章库状态筛选同一规矩：只在会话内有效，不持久化。
  String? _wordTierGroup;
  final TextEditingController _librarySearchController =
      TextEditingController();
  late final TextEditingController _apiKeyController;
  late final TextEditingController _zhipuKeyController;
  late final TextEditingController _deepgramKeyController;
  late final TextEditingController _feedUrlController;
  late final TextEditingController _cloudUrlController;
  late final TextEditingController _cloudUserController;
  late final TextEditingController _cloudProxyController;
  final TextEditingController _cloudPassController = TextEditingController();
  bool _cloudBusy = false;

  @override
  void initState() {
    super.initState();
    _apiKeyController = TextEditingController(text: widget.state.apiKey);
    _zhipuKeyController = TextEditingController(text: widget.state.zhipuApiKey);
    _deepgramKeyController =
        TextEditingController(text: widget.state.deepgramApiKey);
    _feedUrlController = TextEditingController(text: widget.state.feedUrl);
    _cloudUrlController =
        TextEditingController(text: widget.state.cloudServerUrl);
    _cloudUserController =
        TextEditingController(text: widget.state.cloudUsername);
    _cloudProxyController =
        TextEditingController(text: widget.state.cloudProxy);
    // 打开 App 补拉：今天还没拉到远程数据就联网拉一次（拉不到不挡阅读）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.state.checkDailyFeed(widget.data);
      // 自更新自动检查（M21）：一天最多弹一次，忽略过的版本不再弹，
      // 全程静默失败，不挡阅读。
      maybeAutoCheckForUpdate(context);
    });
  }

  @override
  void dispose() {
    _apiKeyController.dispose();
    _zhipuKeyController.dispose();
    _deepgramKeyController.dispose();
    _feedUrlController.dispose();
    _cloudUrlController.dispose();
    _cloudUserController.dispose();
    _cloudProxyController.dispose();
    _cloudPassController.dispose();
    _librarySearchController.dispose();
    super.dispose();
  }

  void _openArticle(Article a,
      {int? para, int? highlightStartWord, int? highlightEndWord}) {
    // M10 焦点残留 bug：进文章前把焦点从搜索框摘掉并收键盘，
    // 否则返回今日页时焦点恢复、输入法自动弹起。所有进阅读页的
    // 路径（今日卡片/文章库/收藏/出处跳转）都收敛到这里，一处修全。
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ReaderPage(
        article: a,
        dictService: widget.dictService,
        state: widget.state,
        initialPara: para,
        highlightStartWord: highlightStartWord,
        highlightEndWord: highlightEndWord,
      ),
    ));
  }

  /// 全部已知文章：文章库（长期保留）∪ 今日列表，按 id 去重、库优先。
  /// 收藏页和生词本出处都从这里找，旧文章不随每日刷新消失。
  List<Article> _allKnownArticles() {
    final byId = <String, Article>{};
    for (final a in widget.data.articles) {
      byId[a.id] = a;
    }
    for (final a in widget.state.library) {
      byId[a.id] = a; // 库里的版本可能带补拉到的封面，优先用库的
    }
    return byId.values.toList();
  }

  /// 生词本里点出处：跳回那篇文章的对应段落（在文章库里才跳）。
  void _openArticleById(String? id, {int? para}) {
    if (id == null) return;
    Article? found;
    for (final a in _allKnownArticles()) {
      if (a.id == id) found = a;
    }
    if (found == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这篇文章已不在文章库里')),
      );
      return;
    }
    _openArticle(found, para: para);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final pages = [
          _todayTab(context),
          _libraryTab(context),
          _favHubTab(context),
          _favWordsTab(context),
          _settingsTab(context),
        ];
        return Scaffold(
          body: SafeArea(child: pages[_tab]),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: const [
              NavigationDestination(
                  icon: Icon(Icons.today_outlined),
                  selectedIcon: Icon(Icons.today),
                  label: '今日'),
              NavigationDestination(
                  icon: Icon(Icons.library_books_outlined),
                  selectedIcon: Icon(Icons.library_books),
                  label: '文章库'),
              NavigationDestination(
                  icon: Icon(Icons.bookmark_border),
                  selectedIcon: Icon(Icons.bookmark),
                  label: '收藏'),
              NavigationDestination(
                  icon: Icon(Icons.spellcheck_outlined),
                  selectedIcon: Icon(Icons.spellcheck),
                  label: '单词收藏'),
              NavigationDestination(
                  icon: Icon(Icons.person_outline),
                  selectedIcon: Icon(Icons.person),
                  label: '我的'),
            ],
          ),
        );
      },
    );
  }

  /// 按当前时段返回 Claude 风格文艺问候（标题 + 副题），随日期微轮换不单调。
  (String, String) _literaryGreeting(DateTime now) {
    final daySeed = now.year * 366 + now.month * 31 + now.day;
    final h = now.hour;
    final List<(String, String)> pool;
    if (h < 5) {
      pool = const [
        ('月光下的独白', '夜色沉静，字句比星光更清醒'),
        ('万籁俱寂，宜读长句', '在无人打扰的深夜里翻一页远方'),
        ('星河欲转，灯火犹温', '趁夜深人静，收拢今日所见'),
      ];
    } else if (h < 9) {
      pool = const [
        ('晨雾未散，先读一页世界', '早安，趁喧嚣尚未醒来'),
        ('朝露微凉，纸页生香', '用一段好英文开启今天'),
        ('晨光初透，与世界对谈', '早安，从容拆解今日外刊'),
      ];
    } else if (h < 12) {
      pool = const [
        ('日光正好，字里行间见真章', '上午清朗，最适合沉心精读'),
        ('微风拂页，今日宜精读', '在明净日光里慢慢读透一篇'),
        ('晴光入案，翻开今日外刊', '一词一句，皆是伏笔'),
      ];
    } else if (h < 15) {
      pool = const [
        ('午后微澜，翻几页远方', '片刻清闲，和世界安静对谈'),
        ('日影渐斜，读一段好文章', '午后时光，不妨慢下来读'),
        ('浮生半日，纸上听风', '把喧闹留在窗外，先看这一篇'),
      ];
    } else if (h < 18) {
      pool = const [
        ('斜阳入窗，字句生辉', '茶尚微温，再读一篇外刊'),
        ('暮光之前，收拢今日所见', '把散落的生词串成自己的星图'),
        ('余晖漫过书页', '下午的余温，适合读一篇有分量的文章'),
      ];
    } else if (h < 21) {
      pool = const [
        ('暮色四合，读一点远方', '华灯初上，慢读几行英文'),
        ('晚风正好，翻开今日所选', '褪去白日匆忙，静心读完这一篇'),
        ('黄昏落笔，与世界轻声交谈', '每一段长难句都有它的节奏'),
      ];
    } else {
      pool = const [
        ('灯火可亲，在月色里读完今晚', '睡前片刻，让文字陪你沉静下来'),
        ('月光下的对话', '夜风微凉，在字句里寻一点光'),
        ('夜阑人静，一页好文', '不急不赶，读到哪里算哪里'),
      ];
    }
    return pool[daySeed % pool.length];
  }

  static const _weekdays = ['星期一', '星期二', '星期三', '星期四', '星期五', '星期六', '星期日'];

  // ---------- 今日（Claude 风格迎宾首屏 + 下滑文章流） ----------
  Widget _todayTab(BuildContext context) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    final arts = widget.data.articles;
    final st = widget.state;
    final (greeting, subline) = _literaryGreeting(now);
    final screenH = MediaQuery.of(context).size.height;
    final heroHeight = (screenH * 0.64).clamp(360.0, 540.0);
    final weekday = _weekdays[(now.weekday - 1).clamp(0, 6)];
    return RefreshIndicator(
      onRefresh: () => st.checkDailyFeed(widget.data, force: true),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
        children: [
          // Claude 风格首屏迎宾区：占大半屏，居中展示时段文艺问候 + 搜索框，
          // 往下滑自然滚出今日文章列表，同时保留最顶端的下拉刷新。
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: heroHeight),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const SizedBox(height: 8),
                Column(
                  children: [
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 26,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 14),
                    Text(
                      '${now.month} 月 ${now.day} 日 · $weekday',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.outline,
                        letterSpacing: 1.2,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      greeting,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        fontFamily:
                            widget.state.appearance.fontFamily.fontFamily,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      subline,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 26),
                    _DictSearchBar(
                      data: widget.data,
                      dictService: widget.dictService,
                      state: widget.state,
                    ),
                    if (st.feedChecking || st.feedMessage.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (st.feedChecking)
                            const Padding(
                              padding: EdgeInsets.only(right: 6),
                              child: SizedBox(
                                width: 12,
                                height: 12,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              ),
                            ),
                          Flexible(
                            child: Text(
                              st.feedMessage.isNotEmpty
                                  ? st.feedMessage
                                  : '正在同步今日文章…',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.outline,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 24, bottom: 10),
                  child: Column(
                    children: [
                      Text(
                        '下滑阅读今日 ${arts.length} 篇',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.outline,
                          letterSpacing: 0.6,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 20,
                        color: theme.colorScheme.outline.withOpacity(0.75),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          for (var i = 0; i < arts.length; i++) ...[
            _articleCard(context, arts[i], i),
            const SizedBox(height: 14),
          ],
        ],
      ),
    );
  }

  Widget _articleCard(BuildContext context, Article a, int index) {
    final theme = Theme.of(context);
    final read = widget.state.statusFor(a) == ReadingStatus.finished;
    final fav = widget.state.favArticles.contains(a.id);
    final color = bandColor(a.band);
    final statusBadge = readStatusBadge(context, widget.state, a);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 300 + index * 130),
      curve: Curves.easeOut,
      builder: (context, v, child) => Opacity(
        opacity: v,
        child:
            Transform.translate(offset: Offset(0, 14 * (1 - v)), child: child),
      ),
      child: _PressScale(
        child: Material(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(20),
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () => _openArticle(a),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 封面横幅：有封面显示图（数据自带或懒补拉），左下角叠加半透明来源胶囊，
                // 把来源从底下的元信息行解放出来，避免长来源名把字数/时长挤成省略号。
                ClipRRect(
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(20)),
                  child: SizedBox(
                    height: 152,
                    width: double.infinity,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ArticleCoverSlot(
                          article: a,
                          state: widget.state,
                        ),
                        Positioned(
                          left: 12,
                          bottom: 10,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacity(0.56),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              a.source,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.2,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 12, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: color.withOpacity(0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '${a.band} · ${a.score.toStringAsFixed(0)} 分',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: color,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (statusBadge != null) ...[
                            const SizedBox(width: 8),
                            statusBadge,
                          ],
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${a.wordCount} 词 · 约 ${a.minutes} 分钟',
                              style: theme.textTheme.bodySmall
                                  ?.copyWith(color: theme.colorScheme.outline),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          AnimatedScale(
                            scale: fav ? 1.15 : 1.0,
                            duration: const Duration(milliseconds: 180),
                            curve: Curves.easeOutBack,
                            child: IconButton(
                              icon: Icon(fav ? Icons.star : Icons.star_border,
                                  color:
                                      fav ? const Color(0xFFE8A33D) : null),
                              tooltip: '收藏文章',
                              onPressed: () =>
                                  widget.state.toggleArticle(a.id),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        a.title,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                          height: 1.32,
                          fontFamily:
                              widget.state.appearance.fontFamily.fontFamily,
                          color: read ? theme.colorScheme.outline : null,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        a.preview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          height: 1.55,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          ),
        ),
      ),
    );
  }

  // ---------- 文章库 ----------
  Widget _libraryTab(BuildContext context) {
    final theme = Theme.of(context);
    final all = _allKnownArticles();
    if (all.isEmpty) {
      return _empty(context, '文章库还是空的', '每天更新的文章都会累积到这里');
    }
    // 库内已按日期倒序合并；这里再按库的顺序分组展示。
    final inLibraryOrder = [...widget.state.library];
    final seenIds = inLibraryOrder.map((a) => a.id).toSet();
    inLibraryOrder.addAll(all.where((a) => !seenIds.contains(a.id)));
    // 搜索 + 状态筛选可叠加（都是纯函数，先后无所谓），再按日期分组。
    final filtered = filterArticlesByStatus(
      filterArticlesByQuery(inLibraryOrder, _libraryQuery),
      _libraryStatus,
      widget.state.statusFor,
    );
    final groups = groupArticlesByDate(filtered);
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 24),
      children: [
        Text('文章库',
            style: theme.textTheme.headlineMedium
                ?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text(
          '共 ${inLibraryOrder.length} 篇 · 按日期倒序',
          style: theme.textTheme.bodyMedium
              ?.copyWith(color: theme.colorScheme.outline),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _librarySearchController,
          onChanged: (v) => setState(() => _libraryQuery = v),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search, size: 20),
            hintText: '搜标题或来源',
            isDense: true,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            suffixIcon: _libraryQuery.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.clear, size: 19),
                    onPressed: () {
                      _librarySearchController.clear();
                      setState(() => _libraryQuery = '');
                    },
                  ),
          ),
        ),
        const SizedBox(height: 10),
        // 状态筛选（M10）：全部/未读/读中/读完，与上面的搜索叠加生效。
        Wrap(
          spacing: 8,
          children: [
            ChoiceChip(
              label: const Text('全部'),
              selected: _libraryStatus == null,
              onSelected: (sel) {
                if (sel) setState(() => _libraryStatus = null);
              },
            ),
            for (final s in ReadingStatus.values)
              ChoiceChip(
                label: Text(s.label),
                selected: _libraryStatus == s,
                onSelected: (sel) {
                  if (sel) setState(() => _libraryStatus = s);
                },
              ),
          ],
        ),
        if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 36),
            child: Center(
              child: Text(
                _libraryQuery.trim().isNotEmpty
                    ? '没找到匹配「${_libraryQuery.trim()}」的文章'
                    : '这个状态下还没有文章',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: theme.colorScheme.outline),
              ),
            ),
          ),
        for (final g in groups) ...[
          const SizedBox(height: 20),
          Row(
            children: [
              Icon(Icons.calendar_today_outlined,
                  size: 15, color: theme.colorScheme.primary),
              const SizedBox(width: 6),
              Text(
                g.key.isEmpty ? '内置样例' : g.key,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(width: 8),
              Text('${g.value.length} 篇',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.outline)),
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < g.value.length; i++) ...[
            _libraryRow(context, g.value[i]),
            if (i < g.value.length - 1) const SizedBox(height: 10),
          ],
        ],
      ],
    );
  }

  Widget _libraryRow(BuildContext context, Article a) {
    final theme = Theme.of(context);
    final read = widget.state.statusFor(a) == ReadingStatus.finished;
    final color = bandColor(a.band);
    final statusBadge = readStatusBadge(context, widget.state, a);
    return _PressScale(
      child: Material(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _openArticle(a),
          child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          padding: const EdgeInsets.all(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 76,
                  height: 96,
                  child: ArticleCoverSlot(article: a, state: widget.state),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: color.withOpacity(0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            a.band,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: color,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${a.source} · ${a.wordCount} 词',
                            style: theme.textTheme.bodySmall
                                ?.copyWith(color: theme.colorScheme.outline),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (statusBadge != null) statusBadge,
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      a.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        height: 1.35,
                        fontFamily: 'Georgia',
                        color: read ? theme.colorScheme.outline : null,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  // ---------- 收藏（聚合页：文章 / 句子两个独立模块） ----------
  // 底部导航只留一个「收藏」入口，页内用分段开关切换两个模块；
  // 两份列表各自独立存储、独立展示，互不混放（句子收藏是独立模块，
  // 只是共用一个导航入口，避免底部导航挤到 6 个）。
  Widget _favHubTab(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('收藏',
                  style: theme.textTheme.headlineMedium
                      ?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(height: 12),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(
                      value: 0,
                      icon: Icon(Icons.article_outlined, size: 18),
                      label: Text('文章')),
                  ButtonSegment(
                      value: 1,
                      icon: Icon(Icons.format_quote_outlined, size: 18),
                      label: Text('句子')),
                ],
                selected: {_favHubIndex},
                onSelectionChanged: (s) =>
                    setState(() => _favHubIndex = s.first),
              ),
            ],
          ),
        ),
        Expanded(
          child: _favHubIndex == 0
              ? _favArticlesList(context)
              : _favSentencesList(context),
        ),
      ],
    );
  }

  Widget _favArticlesList(BuildContext context) {
    // 从文章库里找收藏（长期保留），旧收藏不会因每日刷新换篇而消失。
    final favs = _allKnownArticles()
        .where((a) => widget.state.favArticles.contains(a.id))
        .toList();
    if (favs.isEmpty) {
      return _empty(context, '还没有收藏的文章', '在今日页或阅读页点星标就能收藏');
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
      children: [
        for (var i = 0; i < favs.length; i++) ...[
          _articleCard(context, favs[i], i),
          const SizedBox(height: 14),
        ],
      ],
    );
  }

  Widget _favSentencesList(BuildContext context) {
    final favs = widget.state.favSentenceList;
    if (favs.isEmpty) {
      return _empty(context, '还没有收藏的句子', '阅读时长按一段话，选中句子点「收藏」');
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 24),
      children: [
        for (final fav in favs) ...[
          _sentenceFavCard(context, fav),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget _sentenceFavCard(BuildContext context, SentenceFav fav) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _openSentenceFav(fav),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                fav.text,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontFamily: 'Georgia',
                  height: 1.6,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '出自《${fav.articleTitle}》 · ${fav.para == kTitlePara ? '标题' : '第 ${fav.para + 1} 段'} · ${fav.date}',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.outline),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  IconButton(
                    icon: const Icon(Icons.analytics_outlined, size: 20),
                    tooltip: '分析这句',
                    onPressed: () => showSentenceAnalysisSheet(context,
                        state: widget.state, sentence: fav.text),
                  ),
                  IconButton(
                    icon: const Icon(Icons.copy_outlined, size: 19),
                    tooltip: '复制',
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: fav.text));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已复制这句')),
                        );
                      }
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, size: 20),
                    tooltip: '删除',
                    onPressed: () {
                      widget.state.removeSentenceFav(fav);
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('已删除这条句子收藏')),
                      );
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 句子收藏点一条：跳回原文对应段落并高亮该句。
  void _openSentenceFav(SentenceFav fav) {
    Article? found;
    for (final a in _allKnownArticles()) {
      if (a.id == fav.articleId) found = a;
    }
    if (found == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这篇文章已不在文章库里')),
      );
      return;
    }
    _openArticle(
      found,
      para: fav.para,
      highlightStartWord: fav.startWord,
      highlightEndWord: fav.endWord,
    );
  }

  // ---------- 单词收藏 ----------
  Widget _favWordsTab(BuildContext context) {
    final theme = Theme.of(context);
    final allWords = widget.state.favWordList;
    if (allWords.isEmpty) {
      return _empty(context, '还没有收藏的单词', '阅读时点单词，在弹窗里点星标收藏');
    }
    // 分层筛选（M11）：按收藏快照的 tier 分类，老记录无快照时按现词典
    // 回填（WordFav.resolvedTier）；prop 归非考研组。
    final words = _wordTierGroup == null
        ? allWords
        : allWords
            .where((f) =>
                tierGroupOf(f.resolvedTier(widget.data.dict)) ==
                _wordTierGroup)
            .toList();
    final due = widget.state.dueReviewCount;
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 24),
      children: [
        Text('单词收藏',
            style: theme.textTheme.headlineMedium
                ?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 12),
        // 复习入口：生词本顶部一张卡，显示今日待复习数量，点进复习页。
        Card(
          elevation: 0,
          color: theme.colorScheme.primaryContainer.withOpacity(0.45),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          child: ListTile(
            leading: const Icon(Icons.school_outlined),
            title: const Text('生词复习',
                style: TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(due > 0
                ? '今日待复习 $due 张 · 点开翻卡，按认识程度排下次'
                : '今日待复习 0 张 · 到期的词会自动排进来'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) =>
                  ReviewPage(state: widget.state, dict: widget.data.dict),
            )),
          ),
        ),
        const SizedBox(height: 12),
        // 分层筛选（M11）：全部/考研/非考研，与文章库状态筛选同一套
        // ChoiceChip 形态；只在会话内有效，不持久化。
        Wrap(
          spacing: 8,
          children: [
            ChoiceChip(
              label: const Text('全部'),
              selected: _wordTierGroup == null,
              onSelected: (sel) {
                if (sel) setState(() => _wordTierGroup = null);
              },
            ),
            ChoiceChip(
              label: const Text('考研'),
              selected: _wordTierGroup == 'ky',
              onSelected: (sel) {
                if (sel) setState(() => _wordTierGroup = 'ky');
              },
            ),
            ChoiceChip(
              label: const Text('非考研'),
              selected: _wordTierGroup == 'nonKy',
              onSelected: (sel) {
                if (sel) setState(() => _wordTierGroup = 'nonKy');
              },
            ),
          ],
        ),
        if (words.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 36),
            child: Center(
              child: Text(
                '这个分类下还没有收藏的单词',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: theme.colorScheme.outline),
              ),
            ),
          ),
        const SizedBox(height: 12),
        for (final fav in words)
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: theme.colorScheme.outlineVariant),
            ),
            child: ListTile(
              title: Row(
                children: [
                  Flexible(
                    child: Text(
                        fav.phonetic != null && fav.phonetic!.isNotEmpty
                            ? '${fav.lemma}  /${fav.phonetic}/'
                            : fav.lemma,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontFamily: 'Georgia', fontWeight: FontWeight.w600)),
                  ),
                  // 分层小标（M11）：与弹词框/详情页同一套徽标。
                  if (fav.resolvedTier(widget.data.dict) == 'ky') ...[
                    const SizedBox(width: 8),
                    const TierBadge(),
                  ] else if (widget.data.dict[fav.lemma]?.kind != null) ...[
                    const SizedBox(width: 8),
                    PropKindLabel(kind: widget.data.dict[fav.lemma]!.kind!),
                  ],
                ],
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    // 优先用收藏时快照的释义，旧记录没快照才回查词典。
                    (fav.gloss ??
                            widget.data.dict[fav.lemma]?.translation ??
                            '')
                        .split('\n')
                        .first,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (fav.articleTitle != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: InkWell(
                        onTap: () =>
                            _openArticleById(fav.articleId, para: fav.para),
                        child: Text(
                          '出自《${fav.articleTitle}》${fav.para != null ? ' · 第 ${fav.para! + 1} 段' : ''} · ${fav.date}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                    )
                  else if (fav.date.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        fav.date,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ),
                ],
              ),
              trailing: AnimatedScale(
                scale: 1.15,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutBack,
                child: IconButton(
                  icon: const Icon(Icons.star, color: Color(0xFFE8A33D)),
                  onPressed: () => widget.state.toggleWord(fav.lemma),
                ),
              ),
              onTap: () => showWordSheet(
                context,
                result: widget.dictService.lookup(fav.lemma),
                dictService: widget.dictService,
                state: widget.state,
              ),
            ),
          ),
      ],
    );
  }

  // ---------- 我的 ----------
  /// 云端账号卡片（M18）：未登录 = 地址/用户名/密码 + 登录/注册；
  /// 已登录 = 账号、上次同步时间、立即同步、退出。同步内容在
  /// 手机上加密后才上传（口径写在卡片说明里，见 cloud_sync.dart）。
  Widget _cloudAccountCard(ThemeData theme) {
    final state = widget.state;
    final noteStyle = theme.textTheme.bodySmall
        ?.copyWith(color: theme.colorScheme.outline, height: 1.5);
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.cloud_sync_outlined),
                const SizedBox(width: 8),
                Text('云端账号',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700)),
              ],
            ),
            const SizedBox(height: 10),
            if (!state.cloudLoggedIn) ...[
              TextField(
                controller: _cloudUrlController,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: '服务器地址',
                  hintText: 'http://…:25977',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _cloudProxyController,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: '代理（可空）',
                  hintText: '127.0.0.1:7890',
                  helperText: '挂代理软件时浏览器能开、App 连不上，多半是这里要填',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _cloudUserController,
                decoration: const InputDecoration(
                  labelText: '用户名',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _cloudPassController,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: '密码（首次登录即注册并设置）',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              FilledButton.tonal(
                onPressed: _cloudBusy
                    ? null
                    : () async {
                        setState(() => _cloudBusy = true);
                        await state
                            .setCloudServerUrl(_cloudUrlController.text);
                        await state.setCloudProxy(_cloudProxyController.text);
                        final err = await state.cloudLogin(
                          _cloudUserController.text,
                          _cloudPassController.text,
                        );
                        _cloudPassController.clear();
                        // 登录时可能自动换了备用地址并落盘：
                        // 输入框回显实际在用的地址。
                        _cloudUrlController.text = state.cloudServerUrl;
                        if (!mounted) return;
                        setState(() => _cloudBusy = false);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(err ?? '登录成功，已同步')),
                        );
                      },
                child: Text(_cloudBusy ? '登录中…' : '登录 / 注册'),
              ),
            ] else ...[
              Text('已登录：${state.cloudUsername}',
                  style: theme.textTheme.bodyMedium),
              const SizedBox(height: 4),
              Text(
                state.cloudLastSyncAt > 0
                    ? '上次同步：${_formatSyncTime(state.cloudLastSyncAt)}'
                    : '还没成功同步过',
                style: noteStyle,
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  FilledButton.tonal(
                    onPressed: _cloudBusy
                        ? null
                        : () async {
                            setState(() => _cloudBusy = true);
                            await state.cloudSyncNow();
                            if (!mounted) return;
                            setState(() => _cloudBusy = false);
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('同步完成')),
                            );
                          },
                    child: const Text('立即同步'),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () async {
                      await state.cloudLogout();
                      if (mounted) setState(() {});
                    },
                    child: const Text('退出登录'),
                  ),
                ],
              ),
            ],
            if (state.cloudError != null) ...[
              const SizedBox(height: 8),
              Text(
                state.cloudError!,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.error),
              ),
              if (state.cloudErrorDetail != null) ...[
                const SizedBox(height: 2),
                Text(
                  state.cloudErrorDetail!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 10,
                    height: 1.4,
                    color: theme.colorScheme.outline,
                  ),
                ),
              ],
            ],
            const SizedBox(height: 4),
            Text(
              '同步内容（设置含三个 API Key + 全部收藏）在手机上用你的密码加密后才上传，服务器只存密文、读不到内容；换手机用同一账号密码登录即可恢复。登录后朗读优先走自家服务器中转合成，手机不挂梯子也能用 Deepgram 的声音。退出登录不删本地数据。',
              style: noteStyle,
            ),
          ],
        ),
      ),
    );
  }

  String _formatSyncTime(int epochMs) {
    final t = DateTime.fromMillisecondsSinceEpoch(epochMs);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.month}月${t.day}日 ${two(t.hour)}:${two(t.minute)}';
  }

  Widget _settingsTab(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 24),
      children: [
        Text('我的',
            style: theme.textTheme.headlineMedium
                ?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 16),
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.palette_outlined),
                    const SizedBox(width: 8),
                    Text('主题配色',
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 10),
                // 主题四选（M5 阶段 B）：深色并入主题，选墨夜即深色。
                SegmentedButton<AppThemeId>(
                  segments: AppThemeId.values
                      .map((t) =>
                          ButtonSegment(value: t, label: Text(t.label)))
                      .toList(),
                  selected: {widget.state.appearance.theme},
                  onSelectionChanged: (s) => widget.state.setTheme(s.first),
                ),
                const SizedBox(height: 6),
                Text(
                  '全 App 统一生效；原来的深色模式开关并入这里（选「墨夜」就是深色）。',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
                ),
                const Divider(height: 24),
                Row(
                  children: [
                    const Icon(Icons.text_fields),
                    const SizedBox(width: 8),
                    Text('阅读字体',
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 10),
                // M6：字体增至五选且标签变长（暖衬线·Lora 等），
                // SegmentedButton 一行塞不下，改用可换行的 ChoiceChip 组。
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final f in ReaderFontFamily.values)
                      ChoiceChip(
                        label: Text(f.label),
                        selected: widget.state.appearance.fontFamily == f,
                        onSelected: (sel) {
                          if (sel) widget.state.setFontFamily(f);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text('字号',
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(fontWeight: FontWeight.w600)),
                    Expanded(
                      child: Slider(
                        value: widget.state.appearance.fontSize,
                        min: kMinReaderFontSize,
                        max: kMaxReaderFontSize,
                        divisions: 18,
                        label:
                            widget.state.appearance.fontSize.toStringAsFixed(1),
                        onChanged: (v) => widget.state.setFontSize(v),
                        onChangeEnd: (_) => widget.state.persistAppearance(),
                      ),
                    ),
                    SizedBox(
                      width: 36,
                      child: Text(
                        widget.state.appearance.fontSize.toStringAsFixed(1),
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Text('粗细',
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SegmentedButton<ReaderFontWeight>(
                        segments: ReaderFontWeight.values
                            .map((w) =>
                                ButtonSegment(value: w, label: Text(w.label)))
                            .toList(),
                        selected: {widget.state.appearance.fontWeight},
                        onSelectionChanged: (s) =>
                            widget.state.setFontWeight(s.first),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '阅读页与查词详情页共用这套字体，改完即时生效；阅读页右上角不再放字号按钮。',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        // 收藏标注开关（M13）：与外观卡同款式的小卡。
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
          child: SwitchListTile(
            secondary: const Icon(Icons.format_underlined),
            title: const Text('标注已收藏的词'),
            subtitle: const Text('阅读时给生词本里的词（包括它的变形）加虚线下划线'),
            value: widget.state.highlightFavs,
            onChanged: (v) => widget.state.setHighlightFavs(v),
          ),
        ),
        const SizedBox(height: 14),
        // 查词自动朗读开关（M15）：与收藏标注卡同款式。
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
          child: SwitchListTile(
            secondary: const Icon(Icons.volume_up_outlined),
            title: const Text('查词自动朗读'),
            subtitle: const Text('点词弹窗和查词详情页打开时，自动朗读单词一次'),
            value: widget.state.autoSpeakWord,
            onChanged: (v) => widget.state.setAutoSpeakWord(v),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.translate),
                    const SizedBox(width: 8),
                    Text('段落翻译 · 双引擎',
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Text('主引擎',
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SegmentedButton<TranslationEngine>(
                        segments: const [
                          ButtonSegment(
                            value: TranslationEngine.deepseek,
                            label: Text('DeepSeek'),
                          ),
                          ButtonSegment(
                            value: TranslationEngine.zhipu,
                            label: Text('智谱 GLM'),
                          ),
                        ],
                        selected: {widget.state.primaryEngine},
                        onSelectionChanged: (s) =>
                            widget.state.setPrimaryEngine(s.first),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '主引擎翻不动（报错或没填 Key）会自动切到另一个引擎重试，译文右下角会小字标明实际是谁翻的。',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _apiKeyController,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'DeepSeek API Key',
                    hintText: 'sk-…',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _zhipuKeyController,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: '智谱 GLM API Key（备用）',
                    hintText: '在智谱开放平台申请，glm-4-flash 有免费额度',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    FilledButton.tonal(
                      onPressed: () async {
                        await widget.state.setApiKey(_apiKeyController.text);
                        await widget.state
                            .setZhipuApiKey(_zhipuKeyController.text);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('API Key 已保存在手机本地')),
                          );
                        }
                      },
                      child: const Text('保存 Key'),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '译文缓存 ${widget.state.translations.length} 条',
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: theme.colorScheme.outline),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final n = await widget.state.clearTranslations();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('已清空 $n 条译文缓存')),
                          );
                        }
                      },
                      child: const Text('清空译文缓存'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '两个 Key 都只存手机本地，不上传；一段只翻一次，翻完缓存（不分引擎），重复点不重复扣费。',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        // 高音质朗读（M17）：Deepgram Key 卡，与翻译卡同款式。
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.graphic_eq),
                    const SizedBox(width: 8),
                    Text('高音质朗读 · Deepgram',
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _deepgramKeyController,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Deepgram API Key',
                    hintText: '留空 = 只用系统朗读',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    FilledButton.tonal(
                      onPressed: () async {
                        await widget.state
                            .setDeepgramApiKey(_deepgramKeyController.text);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Deepgram Key 已保存在手机本地')),
                          );
                        }
                      },
                      child: const Text('保存 Key'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '填了 Key 后，朗读模式与查词发音改用 Deepgram 的 Aura 声音（合成音频按段缓存在手机里，同一段不重复扣费）；没填、断网或接口出错时自动退回系统朗读，不影响使用。Key 存在手机本地；登录下方云端账号后，会随同步内容一起加密上传（服务器读不到明文）。',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
                ),
              ],
            ),
          ),
        ),
        _cloudAccountCard(theme),
        const SizedBox(height: 14),
        const UpdateCard(),
        const SizedBox(height: 14),
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.cloud_download_outlined),
                    const SizedBox(width: 8),
                    Text('每日文章源',
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _feedUrlController,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: '每日 JSON 地址',
                    hintText: 'https://…/daily.json（留空 = 只用内置样例）',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    FilledButton.tonal(
                      onPressed: () async {
                        await widget.state.setFeedUrl(_feedUrlController.text);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('每日源地址已保存')),
                          );
                        }
                      },
                      child: const Text('保存地址'),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton(
                      onPressed: widget.state.feedChecking
                          ? null
                          : () => widget.state
                              .checkDailyFeed(widget.data, force: true),
                      child: const Text('立即刷新'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  widget.state.feedMessage.isNotEmpty
                      ? widget.state.feedMessage
                      : '打开 App 时会自动检查并补拉今天的文章；拉不到就继续用上次的或内置样例。后台定时在小米 HyperOS 上常被杀，不作保证，补拉才是准的。',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.bar_chart_outlined),
                    const SizedBox(width: 8),
                    Text('阅读统计',
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _statCell(context, '今日阅读',
                        '${widget.state.todayReadingMinutes} 分钟'),
                    _statCell(context, '本周阅读',
                        '${widget.state.weekReadingMinutes} 分钟'),
                    _statCell(
                        context, '连续阅读', '${widget.state.readingStreakDays} 天'),
                    _statCell(context, '累计读完',
                        '${widget.state.readArticles.length} 篇'),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '收藏：文章 ${widget.state.favArticles.length} 篇 · 单词 ${widget.state.favWordMap.length} 个 · 句子 ${widget.state.favSentences.length} 句'
                  '（计时只算阅读页在前台的时间，切后台自动暂停）',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
                ),
                const Divider(height: 22),
                Row(
                  children: [
                    const Icon(Icons.ios_share_outlined),
                    const SizedBox(width: 8),
                    Text('导出收藏',
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '把文章收藏、生词本、句子收藏导成一份 Markdown，复制到剪贴板，粘贴到笔记软件或文档里就能备份。',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    FilledButton.tonal(
                      onPressed: () async {
                        final md = buildFavoritesMarkdown(
                          favArticles: _allKnownArticles()
                              .where((a) =>
                                  widget.state.favArticles.contains(a.id))
                              .toList(),
                          favWords: widget.state.favWordList,
                          favSentences: widget.state.favSentenceList,
                          exportedDate: feedTodayString(),
                        );
                        await Clipboard.setData(ClipboardData(text: md));
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                                content: Text('收藏导出已复制到剪贴板（Markdown）')),
                          );
                        }
                      },
                      child: const Text('导出到剪贴板'),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '句子分析缓存 ${widget.state.sentenceAnalyses.length} 条',
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: theme.colorScheme.outline),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final n = await widget.state.clearSentenceAnalyses();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('已清空 $n 条句子分析缓存')),
                          );
                        }
                      },
                      child: const Text('清空'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        const _TtsDiagnosisCard(),
        const SizedBox(height: 14),
        Text(
          '词典：ECDICT 精简版（考研/六级范围 ${widget.data.dict.length} 词条，离线可用）\n'
          '收藏与已读已存手机本地，杀掉 App 重开还在。\n'
          '文章库已累积 ${widget.state.library.length} 篇，每日更新只追加不替换。\n'
          '封面加载：成功 ${widget.state.coverOk} 次 · 失败 ${widget.state.coverFail} 次'
          '（失败多半是来源站在当前网络下连不上，占位图不影响阅读；计数含每次打开 App 后的重新尝试）',
          style: theme.textTheme.bodySmall
              ?.copyWith(color: theme.colorScheme.outline, height: 1.6),
        ),
      ],
    );
  }

  Widget _statCell(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    return Expanded(
      child: Column(
        children: [
          Text(value,
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 2),
          Text(label,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.outline)),
        ],
      ),
    );
  }

  Widget _empty(BuildContext context, String title, String hint) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.inbox_outlined,
                size: 52, color: theme.colorScheme.outline),
            const SizedBox(height: 14),
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(hint,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.outline)),
          ],
        ),
      ),
    );
  }
}

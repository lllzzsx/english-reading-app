import 'package:flutter/material.dart';

import '../appearance.dart';
import '../derivatives.dart';
import '../dict_search.dart';
import '../models.dart';
import '../services.dart';
import '../state.dart';
import '../translation.dart';
import '../tts.dart';
import '../widgets/phrase_sheet.dart';
import '../widgets/tier_badge.dart';

/// 查词详情页（M5 阶段 D）：搜索/形近词/衍生词点进来都落到这一页。
///
/// 内容分两块，来源分开标注：
/// - 词典自带：音标、词性、中文释义、词形、衍生词（ECDICT 离线数据）；
///   例句与词根词缀（M8）同为词典资产字段，数据覆盖到的词才显示；
///   英文释义字段（def）自 M8 起不在本页展示（数据保留）；
///   可数性（M7）来自 geminiNero 标注、经 QA + 抽查校验的数据集，
///   仅名词有，标注存疑的词不展示；
/// - AI 补全：衍生词/例句/词根词缀等词典没有的栏，按需向
///   双引擎请求、缓存复用，整块挂「AI 生成」标，不冒充词典数据。
/// 发音走有道词典发音（美音/英音两个按钮，原生 MediaPlayer 播），
/// 与文章朗读的系统 TTS 是两条路。正文字体跟随设置页的阅读字体。
class WordDetailPage extends StatefulWidget {
  final LookupResult result;
  final DictionaryService dictService;
  final AppState state;
  final DataService data;

  const WordDetailPage({
    super.key,
    required this.result,
    required this.dictService,
    required this.state,
    required this.data,
  });

  @override
  State<WordDetailPage> createState() => _WordDetailPageState();
}

class _WordDetailPageState extends State<WordDetailPage> {
  final TtsService _tts = TtsService();
  bool _aiLoading = false;
  String? _aiError;

  DictEntry get _entry => widget.result.entry!;

  @override
  void initState() {
    super.initState();
    // 查词自动朗读（M15，设置页开关，默认关）：详情页打开自动念
    // 一次（美音，与页面发音按钮同一条路：有道在线优先、系统
    // TTS 兜底）。
    if (widget.state.autoSpeakWord) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _playVoice(true);
      });
    }
  }

  @override
  void dispose() {
    _tts.stopAudio();
    super.dispose();
  }

  void _openWord(String word) {
    final r = widget.dictService.lookup(word);
    if (r.entry == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('「$word」未收录')),
      );
      return;
    }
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

  Future<void> _playVoice(bool american) async {
    // 主路：有道在线发音（音质好，但要联网且偶尔抽风）。
    final ok = await _tts
        .playUrl(dictVoiceUrl(_entry.word, american: american));
    if (ok) return;
    // 兜底（M6）：在线发音没播出来就改用系统 TTS 直接念这个词
    //（美音按钮念 en-US、英音按钮念 en-GB），主人装了 Google TTS
    // 之后这条路离线也能出声；两条都哑了才弹提示。
    final spoken = await _tts.speakWord(_entry.word, american: american);
    if (!spoken && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('发音没播出来（检查网络，或这个词没有在线发音）')),
      );
    }
  }

  Future<void> _fetchAi() async {
    setState(() {
      _aiLoading = true;
      _aiError = null;
    });
    try {
      await widget.state.fetchWordCompletion(_entry);
    } on TranslationError catch (e) {
      if (mounted) setState(() => _aiError = e.message);
    } catch (_) {
      if (mounted) setState(() => _aiError = '补全失败，请重试');
    } finally {
      if (mounted) setState(() => _aiLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entry = _entry;
    final appearance = widget.state.appearance;
    final bodyStyle = buildReaderTextStyle(appearance,
        color: theme.colorScheme.onSurface);
    final similar =
        similarWords(entry.word, widget.data.dict.keys);
    final derivatives = widget.dictService.derivativeItemsFor(entry);
    final phrases = widget.dictService.phrasesForWord(entry.word);
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final fav = widget.state.favWordMap.containsKey(entry.word);
        return Scaffold(
          appBar: AppBar(
            title: Text(entry.word,
                style: const TextStyle(fontWeight: FontWeight.w700)),
            actions: [
              AnimatedScale(
                scale: fav ? 1.15 : 1.0,
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutBack,
                child: IconButton(
                  icon: Icon(fav ? Icons.star : Icons.star_border,
                      color: fav ? const Color(0xFFE8A33D) : null),
                  tooltip: '收藏单词',
                  onPressed: () =>
                      widget.state.toggleWord(entry.word, entry: entry),
                ),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      entry.word,
                      style: bodyStyle.copyWith(
                        fontSize: appearance.fontSize + 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  // 分层标注（M11）：与弹词框同一套徽标。
                  if (entry.isKy) ...[
                    const SizedBox(width: 10),
                    const TierBadge(),
                  ],
                  if (entry.isProp && entry.kind != null) ...[
                    const SizedBox(width: 10),
                    PropKindLabel(kind: entry.kind!),
                  ],
                ],
              ),
              if (entry.phonetic.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  '/${entry.phonetic}/',
                  style: theme.textTheme.bodyLarge
                      ?.copyWith(color: theme.colorScheme.outline),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _playVoice(true),
                    icon: const Icon(Icons.volume_up_outlined, size: 18),
                    label: const Text('美音'),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton.icon(
                    onPressed: () => _playVoice(false),
                    icon: const Icon(Icons.volume_up_outlined, size: 18),
                    label: const Text('英音'),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '发音来自有道词典（在线），播不出时自动改用系统朗读',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.outline),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              // M6 去框：词性这类「关于词的说明」不再套边框 chip，
              // 只留一行朴素文字；带框的 chip 只给真正的单词
              // （词形/衍生词/形近词，都是能点进去的词本身）。
              if (entry.pos.isNotEmpty) ...[
                Text(
                  entry.pos.join(' · '),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.outline,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              // 可数性（M7）：geminiNero 校验数据集，仅名词有；标注存疑的
              // 结论 countabilityLabel 为 null，这一行不出现（不编造）。
              if (entry.countabilityLabel != null) ...[
                Row(
                  children: [
                    Text(
                      '可数性',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(entry.countabilityLabel!,
                          style: theme.textTheme.bodyLarge),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              Text(entry.translation, style: bodyStyle),
              // 英文释义（M6 的 def 字段）自 M8 起不在本页展示——主人反馈
              // 用不上；字段与数据保留在词条里（AI 补全的上下文还在用），
              // 只是不再占版面，腾给下面的例句。
              // 例句（M8）：词典资产 ex 字段，非空才显示；绝大多数词条
              // 本版还没有例句数据，没有就不出现这一栏（不编造）。
              if (entry.examples.isNotEmpty) ...[
                const SizedBox(height: 20),
                _sectionTitle(context, '例句'),
                const SizedBox(height: 8),
                for (final ex in entry.examples) ...[
                  _highlightedExample(context, ex.text, bodyStyle),
                  if (ex.translation.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        ex.translation,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.outline,
                          height: 1.5,
                        ),
                      ),
                    ),
                  const SizedBox(height: 10),
                ],
              ],
              if (entry.forms.isNotEmpty) ...[
                const SizedBox(height: 20),
                _sectionTitle(context, '词形'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final f in entry.forms.entries)
                      ActionChip(
                        label: Text(
                            '${formRoleLabels[f.key] ?? f.key} · ${f.value}'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _openWord(f.value),
                      ),
                  ],
                ),
              ],
              if (derivatives.isNotEmpty) ...[
                const SizedBox(height: 20),
                _sectionTitle(context, '衍生词 / 同族词'),
                const SizedBox(height: 8),
                for (final d in derivatives) _derivativeRow(context, d),
              ],
              // 词根词缀（M8）：词典资产 root 字段，非空才显示，
              // 与例句一样是数据覆盖问题，没有就不编造。
              if (entry.rootAffix.isNotEmpty) ...[
                const SizedBox(height: 20),
                _sectionTitle(context, '词根词缀'),
                const SizedBox(height: 8),
                Text(entry.rootAffix, style: bodyStyle),
              ],
              if (similar.isNotEmpty) ...[
                const SizedBox(height: 20),
                _sectionTitle(context, '形近词'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final s in similar)
                      ActionChip(
                        label: Text(s),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _openWord(s),
                      ),
                  ],
                ),
              ],
              // 常用短语（M15）：短语表里含本词的搭配，点开短语卡
              // （意思 + 组成单词可点）；数据未到位时整栏不出现。
              if (phrases.isNotEmpty) ...[
                const SizedBox(height: 20),
                _sectionTitle(context, '常用短语'),
                const SizedBox(height: 8),
                for (final p in phrases)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => showPhraseSheet(
                          context,
                          surfaceText: p.phrase,
                          entry: p,
                          dictService: widget.dictService,
                          state: widget.state,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 9),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      p.phrase,
                                      style:
                                          theme.textTheme.bodyMedium?.copyWith(
                                        fontWeight: FontWeight.w600,
                                        fontFamily: widget.state.appearance
                                            .fontFamily.fontFamily,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      p.zh,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Icon(Icons.chevron_right,
                                  size: 18,
                                  color: theme.colorScheme.primary),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
              const SizedBox(height: 24),
              const Divider(),
              const SizedBox(height: 12),
              _aiSection(context),
            ],
          ),
        );
      },
    );
  }

  /// 例句中对目标词及其词形变化做陶土色加粗高亮标注（0.9.4）。
  Widget _highlightedExample(
      BuildContext context, String text, TextStyle bodyStyle) {
    final theme = Theme.of(context);
    final segments = splitExampleByTarget(text, _entry);
    final hitStyle = bodyStyle.copyWith(
      color: theme.colorScheme.primary,
      fontWeight: FontWeight.w700,
      backgroundColor: theme.colorScheme.primary.withOpacity(0.12),
    );
    return RichText(
      text: TextSpan(
        children: [
          for (final seg in segments)
            TextSpan(text: seg.$1, style: seg.$2 ? hitStyle : bodyStyle),
        ],
      ),
    );
  }

  /// 衍生词行（0.9.6）：仅单词本体套可点击胶囊，右侧以朴素文字接「词性 释义」。
  Widget _derivativeRow(BuildContext context, DerivativeItem item) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Material(
            color: theme.colorScheme.primary.withOpacity(0.10),
            borderRadius: BorderRadius.circular(999),
            child: InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: () => _openWord(item.word),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                child: Text(
                  item.word,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                    fontFamily: widget.state.appearance.fontFamily.fontFamily,
                  ),
                ),
              ),
            ),
          ),
          if (item.pos.isNotEmpty || item.gloss.isNotEmpty) ...[
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                [
                  if (item.pos.isNotEmpty) item.pos,
                  if (item.gloss.isNotEmpty) item.gloss,
                ].join(' '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _sectionTitle(BuildContext context, String title) {
    final theme = Theme.of(context);
    return Text(
      title,
      style: theme.textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w700,
        color: theme.colorScheme.primary,
      ),
    );
  }

  /// AI 补全块：有缓存直接展示（挂「AI 生成」标）；没有给按钮，
  /// 没填 Key 时按钮禁用并给去设置页的提示；失败显示引擎原话。
  Widget _aiSection(BuildContext context) {
    final theme = Theme.of(context);
    final cached = widget.state.wordCompletionFor(_entry.word);
    final appearance = widget.state.appearance;
    final bodyStyle = buildReaderTextStyle(appearance,
        color: theme.colorScheme.onSurface, height: 1.6);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _sectionTitle(context, 'AI 补全'),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: theme.colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                'AI 生成',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSecondaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (cached != null && cached.engineId.isNotEmpty) ...[
              const SizedBox(width: 8),
              Text(
                cached.engineId == 'zhipu' ? '智谱 GLM' : 'DeepSeek',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.outline),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        if (cached != null) ...[
          if (cached.hasSections)
            for (final s in cached.sections) ...[
              Text(
                s.$1,
                style: theme.textTheme.bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              if (s.$1 == '例句')
                _highlightedExample(context, s.$2, bodyStyle)
              else
                Text(s.$2, style: bodyStyle),
              if (s.$1 == '衍生词') ...[
                Builder(
                  builder: (context) {
                    final aiItems = extractClickableDerivativeItemsFromAi(
                        s.$2, _entry.word, widget.data.dict);
                    if (aiItems.isEmpty) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Column(
                        children: [
                          for (final item in aiItems)
                            _derivativeRow(context, item),
                        ],
                      ),
                    );
                  },
                ),
              ],
              const SizedBox(height: 12),
            ]
          else
            Text(cached.raw, style: bodyStyle),
          Text(
            '以上由 AI 生成，可能有误，重要场合请查权威词典核对。',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
          ),
        ] else if (_aiLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 10),
                Text('正在补全…'),
              ],
            ),
          )
        else ...[
          Text(
            '词典里没有的例句、词根词缀和更细的用法说明，让 AI 补一份（补完缓存，同词不重复花钱）。',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
          ),
          const SizedBox(height: 8),
          FilledButton.tonal(
            onPressed: widget.state.hasAnyTranslationKey ? _fetchAi : null,
            child: const Text('AI 补全这个词'),
          ),
          if (!widget.state.hasAnyTranslationKey) ...[
            const SizedBox(height: 6),
            Text(
              '先在「我的」里填一个 DeepSeek 或智谱的 API Key 才能用。',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.error),
            ),
          ],
          if (_aiError != null) ...[
            const SizedBox(height: 6),
            Text(
              _aiError!,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.error, height: 1.5),
            ),
          ],
        ],
      ],
    );
  }
}

import 'package:flutter/material.dart';

import '../models.dart';
import '../review.dart';
import '../state.dart';
import '../store.dart';

/// 生词复习页：把生词本变成翻卡复习。
/// 进页面时按「今天到期」组一节会话队列（新收藏的词无记录 = 立即到期，
/// 自动入队）；卡面点一下翻面，翻面后点三档评级（不认识/模糊/认识），
/// 排期规则见 review.dart 的间隔表。评「不认识」的卡在本节里会再排到
/// 队尾反复出现，最多重排 2 次，之后留到下次打开复习页再战，
/// 避免一节复习永远结不了尾。
/// M11 起顶部加分层筛选（全部/考研/非考研，与生词本同一分类）：切换
/// 筛选只重组「本节还没评过级」的队列，已评级的卡不因切换而复活。
class ReviewPage extends StatefulWidget {
  final AppState state;

  /// 现词典（老收藏无 tier 快照时按它回填分类，见 WordFav.resolvedTier）；
  /// 不传时为空表，回填兜底 'ky'。
  final Map<String, DictEntry> dict;

  const ReviewPage({super.key, required this.state, this.dict = const {}});

  @override
  State<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends State<ReviewPage> {
  final List<String> _queue = [];
  final Map<String, int> _requeues = {};
  bool _flipped = false;
  int _gradedCount = 0;
  final Map<int, int> _gradeTally = {0: 0, 1: 0, 2: 0};
  bool _built = false;

  /// 分层筛选（M11）：null = 全部；'ky' = 考研；'nonKy' = 非考研。
  String? _tierGroup;

  /// 本节已评过级的词：切换筛选重组队列时排除，免得评完的卡复活。
  final Set<String> _gradedLemmas = {};

  @override
  void initState() {
    super.initState();
    _buildQueue();
    _built = true;
  }

  /// 按当前分层筛选重组会话队列（到期且本节未评过级的词）。
  void _buildQueue() {
    _queue.clear();
    _queue.addAll(widget.state
        .dueReviewWords()
        .where((w) => !_gradedLemmas.contains(w.lemma))
        .where((w) =>
            _tierGroup == null ||
            tierGroupOf(w.resolvedTier(widget.dict)) == _tierGroup)
        .map((w) => w.lemma));
  }

  WordFav? get _current {
    if (_queue.isEmpty) return null;
    return widget.state.favWordMap[_queue.first];
  }

  void _grade(int grade) {
    final lemma = _queue.first;
    widget.state.gradeWord(lemma, grade);
    _gradedLemmas.add(lemma);
    setState(() {
      _gradedCount++;
      _gradeTally[grade] = (_gradeTally[grade] ?? 0) + 1;
      _queue.removeAt(0);
      _flipped = false;
      if (grade == gradeUnknown) {
        final n = (_requeues[lemma] ?? 0) + 1;
        _requeues[lemma] = n;
        if (n <= 2) _queue.add(lemma); // 当天反复：本节内再排一次
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final current = _current;
        return Scaffold(
          appBar: AppBar(
            title: const Text('生词复习'),
          ),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 分层筛选（M11）：与生词本同一套 ChoiceChip 形态。
                  if (widget.state.favWordMap.isNotEmpty) ...[
                    Wrap(
                      spacing: 8,
                      children: [
                        ChoiceChip(
                          label: const Text('全部'),
                          selected: _tierGroup == null,
                          onSelected: (sel) {
                            if (sel) {
                              setState(() {
                                _tierGroup = null;
                                _flipped = false;
                                _buildQueue();
                              });
                            }
                          },
                        ),
                        ChoiceChip(
                          label: const Text('考研'),
                          selected: _tierGroup == 'ky',
                          onSelected: (sel) {
                            if (sel) {
                              setState(() {
                                _tierGroup = 'ky';
                                _flipped = false;
                                _buildQueue();
                              });
                            }
                          },
                        ),
                        ChoiceChip(
                          label: const Text('非考研'),
                          selected: _tierGroup == 'nonKy',
                          onSelected: (sel) {
                            if (sel) {
                              setState(() {
                                _tierGroup = 'nonKy';
                                _flipped = false;
                                _buildQueue();
                              });
                            }
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                  ],
                  Expanded(
                    child: !_built || widget.state.favWordMap.isEmpty
                        ? _emptyState(
                            context, '生词本还是空的', '先去阅读里点词收藏几个单词，再来复习')
                        : current == null
                            ? _doneState(context)
                            : _cardState(context, current),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _cardState(BuildContext context, WordFav fav) {
    final theme = Theme.of(context);
    final remaining = _queue.length;
    final originPara = _originParagraph(fav);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.school_outlined,
                size: 18, color: theme.colorScheme.primary),
            const SizedBox(width: 6),
            Text(
              '今日待复习 $remaining 张 · 已复习 $_gradedCount 张',
              style: theme.textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Expanded(
          child: GestureDetector(
            onTap: () => setState(() => _flipped = !_flipped),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: Card(
                key: ValueKey(_flipped),
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                  side: BorderSide(color: theme.colorScheme.outlineVariant),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: _flipped
                      ? _backFace(context, fav, originPara)
                      : _frontFace(context, fav),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        if (!_flipped)
          Center(
            child: Text('点卡片翻面看释义',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.outline)),
          )
        else
          Row(
            children: [
              Expanded(
                child: FilledButton.tonal(
                  style: FilledButton.styleFrom(
                    backgroundColor:
                        theme.colorScheme.errorContainer.withOpacity(0.6),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: () => _grade(gradeUnknown),
                  child: const Text('不认识'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.tonal(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: () => _grade(gradeFuzzy),
                  child: const Text('模糊'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  onPressed: () => _grade(gradeKnown),
                  child: const Text('认识'),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _frontFace(BuildContext context, WordFav fav) {
    final theme = Theme.of(context);
    return Center(
      child: Text(
        fav.lemma,
        textAlign: TextAlign.center,
        style: theme.textTheme.displaySmall?.copyWith(
          fontFamily: 'Georgia',
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _backFace(BuildContext context, WordFav fav, String? originPara) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            fav.phonetic != null && fav.phonetic!.isNotEmpty
                ? '${fav.lemma}  /${fav.phonetic}/'
                : fav.lemma,
            style: theme.textTheme.titleLarge?.copyWith(
              fontFamily: 'Georgia',
              fontWeight: FontWeight.w700,
            ),
          ),
          if (fav.pos.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(fav.pos.join(' · '),
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.outline)),
          ],
          const SizedBox(height: 12),
          Text(
            fav.gloss ?? '',
            style: theme.textTheme.bodyLarge?.copyWith(height: 1.7),
          ),
          if (originPara != null) ...[
            const SizedBox(height: 16),
            Text('出处原句所在段落',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w700,
                )),
            const SizedBox(height: 6),
            Text(
              originPara,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFamily: 'Georgia',
                height: 1.65,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (fav.articleTitle != null) ...[
            const SizedBox(height: 12),
            Text(
              '出自《${fav.articleTitle}》 · 收藏于 ${fav.date}',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.outline),
            ),
          ],
        ],
      ),
    );
  }

  /// 出处段落原文：从文章库里按 id+段号取（文章不在库里就返回 null，
  /// 卡背只显示出处标题，不假装有原文）。
  String? _originParagraph(WordFav fav) {
    final id = fav.articleId;
    final para = fav.para;
    if (id == null || para == null) return null;
    final article = widget.state.articleById(id);
    if (article == null || para < 0 || para >= article.paragraphs.length) {
      return null;
    }
    return article.paragraphs[para];
  }

  Widget _doneState(BuildContext context) {
    final theme = Theme.of(context);
    // 分层筛选下本组今天一张到期卡都没有、且本节还没评过任何卡时，
    // 不是「复习完成」，是「这组没卡」——文案分开，免得误导。
    if (_gradedCount == 0 && _tierGroup != null) {
      return _emptyState(context, '这个分类今天没有到期的词', '换个分类看看，或等新收藏的词到期');
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.celebration_outlined,
              size: 54, color: theme.colorScheme.primary),
          const SizedBox(height: 14),
          Text('今日复习完成',
              style: theme.textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(
            '本节共评级 $_gradedCount 次：认识 ${_gradeTally[2]} · 模糊 ${_gradeTally[1]} · 不认识 ${_gradeTally[0]}\n'
            '到期的词都过了一遍，下次到期时会自动再排进来。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: theme.colorScheme.outline, height: 1.6),
          ),
          const SizedBox(height: 20),
          FilledButton.tonal(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('回去读书'),
          ),
        ],
      ),
    );
  }

  Widget _emptyState(BuildContext context, String title, String hint) {
    final theme = Theme.of(context);
    return Center(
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
    );
  }
}

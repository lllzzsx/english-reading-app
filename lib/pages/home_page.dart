import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../export.dart';
import '../feed.dart';
import '../models.dart';
import '../sentence.dart';
import '../services.dart';
import '../state.dart';
import '../store.dart';
import '../translation.dart';
import '../widgets/analysis_sheet.dart';
import '../widgets/cover_image.dart';
import '../widgets/word_sheet.dart';
import 'reader_page.dart';
import 'review_page.dart';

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
  final TextEditingController _librarySearchController =
      TextEditingController();
  late final TextEditingController _apiKeyController;
  late final TextEditingController _zhipuKeyController;
  late final TextEditingController _feedUrlController;

  @override
  void initState() {
    super.initState();
    _apiKeyController = TextEditingController(text: widget.state.apiKey);
    _zhipuKeyController = TextEditingController(text: widget.state.zhipuApiKey);
    _feedUrlController = TextEditingController(text: widget.state.feedUrl);
    // 打开 App 补拉：今天还没拉到远程数据就联网拉一次（拉不到不挡阅读）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.state.checkDailyFeed(widget.data);
    });
  }

  @override
  void dispose() {
    _apiKeyController.dispose();
    _zhipuKeyController.dispose();
    _feedUrlController.dispose();
    _librarySearchController.dispose();
    super.dispose();
  }

  void _openArticle(Article a,
      {int? para, int? highlightStartWord, int? highlightEndWord}) {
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

  // ---------- 今日 ----------
  Widget _todayTab(BuildContext context) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    final arts = widget.data.articles;
    final st = widget.state;
    final sourceLine = st.feedSource == 'remote'
        ? '数据：每日源 ${st.feedLoadedDate} · 下拉可刷新'
        : '数据：内置样例 · 下拉可刷新';
    return RefreshIndicator(
      onRefresh: () => st.checkDailyFeed(widget.data, force: true),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 24),
        children: [
          Text('今日阅读',
              style: theme.textTheme.headlineMedium
                  ?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(
            '${now.year} 年 ${now.month} 月 ${now.day} 日 · 今日 ${arts.length} 篇',
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: theme.colorScheme.outline),
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              if (st.feedChecking)
                const Padding(
                  padding: EdgeInsets.only(right: 6),
                  child: SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              Expanded(
                child: Text(
                  st.feedMessage.isNotEmpty ? st.feedMessage : sourceLine,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.outline),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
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
    final read = widget.state.readArticles.contains(a.id);
    final fav = widget.state.favArticles.contains(a.id);
    final color = bandColor(a.band);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 300 + index * 130),
      curve: Curves.easeOut,
      builder: (context, v, child) => Opacity(
        opacity: v,
        child:
            Transform.translate(offset: Offset(0, 14 * (1 - v)), child: child),
      ),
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
                // 封面横幅：有封面显示图（数据自带或懒补拉），
                // 没有/图挂了显示来源占位色块，不开天窗。
                ClipRRect(
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(20)),
                  child: SizedBox(
                    height: 148,
                    width: double.infinity,
                    child: ArticleCoverSlot(
                      article: a,
                      state: widget.state,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 12, 16),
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
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${a.source} · ${a.wordCount} 词 · 约 ${a.minutes} 分钟',
                              style: theme.textTheme.bodySmall
                                  ?.copyWith(color: theme.colorScheme.outline),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (read)
                            Icon(Icons.check_circle,
                                size: 18, color: theme.colorScheme.primary),
                          IconButton(
                            icon: Icon(fav ? Icons.star : Icons.star_border,
                                color: fav ? const Color(0xFFE8A33D) : null),
                            tooltip: '收藏文章',
                            onPressed: () => widget.state.toggleArticle(a.id),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        a.title,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                          height: 1.3,
                          fontFamily: 'Georgia',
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
    // 搜索：按标题/来源过滤（纯函数 filterArticlesByQuery），再分组。
    final filtered = filterArticlesByQuery(inLibraryOrder, _libraryQuery);
    final groups = groupArticlesByDate(filtered);
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 24),
      children: [
        Text('文章库',
            style: theme.textTheme.headlineMedium
                ?.copyWith(fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text(
          '共 ${inLibraryOrder.length} 篇 · 按日期倒序，读过的有对勾',
          style: theme.textTheme.bodyMedium
              ?.copyWith(color: theme.colorScheme.outline),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _librarySearchController,
          onChanged: (v) => setState(() => _libraryQuery = v),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search, size: 20),
            hintText: '搜标题或来源（如 Guardian）',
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
        if (_libraryQuery.trim().isNotEmpty && filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 36),
            child: Center(
              child: Text(
                '没找到匹配「${_libraryQuery.trim()}」的文章',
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
    final read = widget.state.readArticles.contains(a.id);
    final color = bandColor(a.band);
    return Material(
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
                        if (read)
                          Icon(Icons.check_circle,
                              size: 16, color: theme.colorScheme.primary),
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
                '出自《${fav.articleTitle}》 · 第 ${fav.para + 1} 段 · ${fav.date}',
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
    final words = widget.state.favWordList;
    if (words.isEmpty) {
      return _empty(context, '还没有收藏的单词', '阅读时点单词，在弹窗里点星标收藏');
    }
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
              builder: (_) => ReviewPage(state: widget.state),
            )),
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
              title: Text(
                  fav.phonetic != null && fav.phonetic!.isNotEmpty
                      ? '${fav.lemma}  /${fav.phonetic}/'
                      : fav.lemma,
                  style: const TextStyle(
                      fontFamily: 'Georgia', fontWeight: FontWeight.w600)),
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
              trailing: IconButton(
                icon: const Icon(Icons.star, color: Color(0xFFE8A33D)),
                onPressed: () => widget.state.toggleWord(fav.lemma),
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
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.text_fields),
                title: const Text('阅读字号'),
                subtitle: Text('当前：${['小', '中', '大'][widget.state.fontTier]}'),
                trailing: SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(value: 0, label: Text('小')),
                    ButtonSegment(value: 1, label: Text('中')),
                    ButtonSegment(value: 2, label: Text('大')),
                  ],
                  selected: {widget.state.fontTier},
                  onSelectionChanged: (s) => widget.state.setFontTier(s.first),
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                secondary: const Icon(Icons.dark_mode),
                title: const Text('深色模式'),
                value: widget.state.darkMode,
                onChanged: (_) => widget.state.toggleDark(),
              ),
            ],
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
        Text(
          '词典：ECDICT 精简版（考研/六级范围 ${widget.data.dict.length} 词条，离线可用）\n'
          '收藏与已读已存手机本地，杀掉 App 重开还在。\n'
          '文章库已累积 ${widget.state.library.length} 篇，每日更新只追加不替换。',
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

import 'models.dart';
import 'store.dart';

/// 纯函数：把三类收藏导成一份 Markdown 文本（备份 / 导入其他工具用）。
/// 文章收藏传已解析好的 Article 列表（标题/来源/日期都齐），
/// 单词与句子收藏直接用收藏记录本身（都带快照字段，不依赖词典与文章库）。
/// 三个区都写明条数；某个区为空时写「（无）」，文档结构不塌。
String buildFavoritesMarkdown({
  required List<Article> favArticles,
  required List<WordFav> favWords,
  required List<SentenceFav> favSentences,
  required String exportedDate,
}) {
  final b = StringBuffer();
  b.writeln('# 考研阅读 · 收藏导出');
  b.writeln();
  b.writeln('导出日期：$exportedDate');
  b.writeln();

  b.writeln('## 文章收藏（${favArticles.length} 篇）');
  b.writeln();
  if (favArticles.isEmpty) {
    b.writeln('（无）');
    b.writeln();
  } else {
    for (final a in favArticles) {
      b.writeln('### ${a.title}');
      b.writeln();
      b.writeln(
          '- 来源：${a.source} · ${a.band} · 难度分 ${a.score.toStringAsFixed(1)}');
      if (a.date.isNotEmpty) b.writeln('- 日期：${a.date}');
      if (a.url.isNotEmpty) b.writeln('- 原文：${a.url}');
      b.writeln();
    }
  }

  b.writeln('## 单词收藏（${favWords.length} 个）');
  b.writeln();
  if (favWords.isEmpty) {
    b.writeln('（无）');
    b.writeln();
  } else {
    for (final w in favWords) {
      final head = StringBuffer('### ${w.lemma}');
      if (w.phonetic != null && w.phonetic!.isNotEmpty) {
        head.write(' /${w.phonetic}/');
      }
      if (w.pos.isNotEmpty) head.write('（${w.pos.join(', ')}）');
      b.writeln(head.toString());
      b.writeln();
      if (w.gloss != null && w.gloss!.isNotEmpty) {
        b.writeln(w.gloss);
        b.writeln();
      }
      if (w.countability != null) b.writeln('- 可数性：${w.countability}');
      if (w.articleTitle != null) {
        b.writeln(
            '- 出处：《${w.articleTitle}》${w.para != null ? ' 第 ${w.para! + 1} 段' : ''}');
      }
      if (w.date.isNotEmpty) b.writeln('- 收藏日期：${w.date}');
      b.writeln();
    }
  }

  b.writeln('## 句子收藏（${favSentences.length} 句）');
  b.writeln();
  if (favSentences.isEmpty) {
    b.writeln('（无）');
    b.writeln();
  } else {
    for (final s in favSentences) {
      b.writeln('> ${s.text}');
      b.writeln();
      b.writeln(
          '- 出处：《${s.articleTitle}》${s.para < 0 ? '标题' : '第 ${s.para + 1} 段'}');
      if (s.date.isNotEmpty) b.writeln('- 收藏日期：${s.date}');
      b.writeln();
    }
  }

  return b.toString().trimRight() + '\n';
}

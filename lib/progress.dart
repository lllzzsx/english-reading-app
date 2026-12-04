import 'models.dart';

/// 阅读状态与进度（M10）：三态 未读 / 读中 / 读完 + 进度百分比。
///
/// 口径（全 App 一致，徽标、筛选、统计都走这里的纯函数）：
/// - 进度按文章的 dedupeKey（有原文链接用链接、没链接用 id）存，
///   同一篇文章换个 id 重新供稿，状态/进度不丢（与文章库判重同口径）。
/// - 进度 = 阅读页滚动比例的历史最大值（只涨不跌），0–100 整数。
/// - 状态推导：已标读完（readArticles 含 id）或进度 ≥ 100 → 读完；
///   进度 > 0 → 读中；否则未读。
enum ReadingStatus { unread, reading, finished }

/// 状态的展示短文案（徽标用）。
extension ReadingStatusLabel on ReadingStatus {
  String get label => switch (this) {
        ReadingStatus.unread => '未读',
        ReadingStatus.reading => '读中',
        ReadingStatus.finished => '读完',
      };
}

/// 滚动比例（0.0–1.0，调用方算好）→ 进度百分比（0–100 整数，夹紧）。
int progressPercentFromRatio(double ratio) {
  if (ratio.isNaN || ratio <= 0) return 0;
  if (ratio >= 1) return 100;
  return (ratio * 100).round().clamp(0, 100);
}

/// 状态推导（纯函数）：[markedRead] = 已在已读集合里（滑到底标过），
/// [progressPercent] = 该文的历史最高进度百分比。
ReadingStatus readingStatusFor({
  required bool markedRead,
  required int progressPercent,
}) {
  if (markedRead || progressPercent >= 100) return ReadingStatus.finished;
  if (progressPercent > 0) return ReadingStatus.reading;
  return ReadingStatus.unread;
}

/// 按状态筛文章（纯函数）：[status] 为 null 表示「全部」不过滤；
/// 保持原顺序。文章库的状态筛选与搜索叠加时用（先搜后筛或先筛后搜等价）。
List<Article> filterArticlesByStatus(
  List<Article> articles,
  ReadingStatus? status,
  ReadingStatus Function(Article) statusOf,
) {
  if (status == null) return List.of(articles);
  return articles.where((a) => statusOf(a) == status).toList();
}

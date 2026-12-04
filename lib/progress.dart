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

/// 重进文章时应恢复到的滚动像素偏移（M10b，纯函数）；返回 null 表示
/// 不恢复（从头开始）。规则：
/// - 已读完（[finished]）→ null：读完重进通常是重读，从头开始；
/// - 进度不在 2%–98% 之间 → null：刚开头没必要恢复，98% 以上约等于
///   读完（与状态推导的「≥100 才算读完」留了缓冲，避免把人扔到
///   只剩一两行的页尾）；
/// - 内容还没布局出可滚空间（[maxExtent] <= 0）→ null；
/// - 存过像素偏移（[savedOffset]）且与百分比推算的位置相差在容差内
///   （6% 全程 + 48px，吸收字体加载/封面图迟到造成的排版微变）→ 用
///   像素偏移（精确）；相差过大说明内容或来源变了（比如朗读模式把
///   百分比推过了阅读页存的偏移）→ 改用百分比 × 全程（跟最新的
///   百分比走）；
/// - 没存过偏移 → 百分比 × 全程。
double? restoreScrollOffset({
  required int percent,
  required int? savedOffset,
  required double maxExtent,
  required bool finished,
}) {
  if (finished) return null;
  if (percent < 2 || percent > 98) return null;
  if (maxExtent <= 0) return null;
  final byPercent = percent / 100 * maxExtent;
  if (savedOffset != null && savedOffset >= 0) {
    final slack = maxExtent * 0.06 + 48;
    if ((savedOffset - byPercent).abs() <= slack) {
      return savedOffset.clamp(0, maxExtent.toInt()).toDouble();
    }
  }
  return byPercent;
}

/// 生词复习的排期纯逻辑（简化记忆曲线，SM-2 的思路、写死的间隔表）。
///
/// 档位：0 不认识 / 1 模糊 / 2 认识。
/// 间隔阶梯（天）：stage 0..6 对应 [reviewLadderDays]。
/// 规则（[applyReviewGrade]）：
/// - 新词（无记录）：stage 0、立即到期（今天就能复习）。
/// - 认识：stage +1（封顶最高档），下次到期 = 今天 + 阶梯[新 stage] 天。
/// - 模糊：stage 不变，下次到期 = 今天 + 1 天（阶梯比 1 天长的也压到 1 天，
///   本来就是今天/明天的保持阶梯值，取两者较小）。
/// - 不认识：stage 归 0，下次到期 = 今天（当天反复；复习页会话内还会
///   立即重排，见 review_page 的会话队列规则）。
/// 日期一律用 yyyy-MM-dd 字符串，字典序即时间序，比较和加减都走纯函数。

/// 间隔阶梯（天），下标 = stage。
const reviewLadderDays = [0, 1, 2, 4, 7, 15, 30];

const gradeUnknown = 0;
const gradeFuzzy = 1;
const gradeKnown = 2;

/// 一个词的复习状态：当前 stage、上次档位、到期日、累计复习次数。
class ReviewRecord {
  final int stage;
  final int lastGrade; // -1 = 还没评过
  final String dueDate; // yyyy-MM-dd
  final int reviewCount;

  const ReviewRecord({
    required this.stage,
    required this.lastGrade,
    required this.dueDate,
    required this.reviewCount,
  });

  Map<String, dynamic> toJson() => {
        'stage': stage,
        'grade': lastGrade,
        'due': dueDate,
        'count': reviewCount,
      };

  factory ReviewRecord.fromJson(Map<String, dynamic> j) => ReviewRecord(
        stage: ((j['stage'] as num?) ?? 0).toInt(),
        lastGrade: ((j['grade'] as num?) ?? -1).toInt(),
        dueDate: (j['due'] as String?) ?? '',
        reviewCount: ((j['count'] as num?) ?? 0).toInt(),
      );
}

/// 给 yyyy-MM-dd 加 [days] 天（走 DateTime 运算，跨月跨年正确）。
String addDaysToYmd(String ymd, int days) {
  final p = ymd.split('-');
  final d = DateTime(
    int.parse(p[0]),
    int.parse(p[1]),
    int.parse(p[2]),
  ).add(Duration(days: days));
  final m = d.month.toString().padLeft(2, '0');
  final day = d.day.toString().padLeft(2, '0');
  return '${d.year}-$m-$day';
}

/// 纯函数：评一次档，算出新的复习状态。[old] 为 null 表示新词第一次评。
ReviewRecord applyReviewGrade(ReviewRecord? old, int grade, String today) {
  final stage = old?.stage ?? 0;
  final count = (old?.reviewCount ?? 0) + 1;
  switch (grade) {
    case gradeKnown:
      final next = (stage + 1).clamp(0, reviewLadderDays.length - 1).toInt();
      return ReviewRecord(
        stage: next,
        lastGrade: grade,
        dueDate: addDaysToYmd(today, reviewLadderDays[next]),
        reviewCount: count,
      );
    case gradeFuzzy:
      final ladder =
          reviewLadderDays[stage.clamp(0, reviewLadderDays.length - 1)];
      final wait = ladder < 1 ? ladder : 1;
      return ReviewRecord(
        stage: stage,
        lastGrade: grade,
        dueDate: addDaysToYmd(today, wait),
        reviewCount: count,
      );
    case gradeUnknown:
    default:
      return ReviewRecord(
        stage: 0,
        lastGrade: gradeUnknown,
        dueDate: today,
        reviewCount: count,
      );
  }
}

/// 是否到期（含从没评过的新词：无记录即到期，新收藏自动入队）。
bool reviewIsDue(ReviewRecord? rec, String today) {
  if (rec == null) return true;
  return rec.dueDate.compareTo(today) <= 0;
}

/// 纯函数：复习记录表 <-> JSON 字符串（store 持久化与单测共用）。
Map<String, ReviewRecord> decodeReviewRecords(Object? raw) {
  if (raw is! Map) return {};
  final out = <String, ReviewRecord>{};
  raw.forEach((k, v) {
    if (v is Map) {
      try {
        out[k.toString()] = ReviewRecord.fromJson(v.cast<String, dynamic>());
      } catch (_) {
        // 单条坏了跳过，不拖垮整表。
      }
    }
  });
  return out;
}

Map<String, dynamic> encodeReviewRecords(Map<String, ReviewRecord> records) =>
    records.map((k, v) => MapEntry(k, v.toJson()));

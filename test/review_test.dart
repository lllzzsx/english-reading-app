import 'package:english_reading_app/review.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const today = '2026-12-04';

  group('间隔表与评档规则', () {
    test('阶梯写死为 [0,1,2,4,7,15,30]', () {
      expect(reviewLadderDays, [0, 1, 2, 4, 7, 15, 30]);
    });

    test('新词评「认识」：stage 0->1，+1 天到期', () {
      final r = applyReviewGrade(null, gradeKnown, today);
      expect(r.stage, 1);
      expect(r.dueDate, '2026-12-05');
      expect(r.reviewCount, 1);
      expect(r.lastGrade, gradeKnown);
    });

    test('连着评「认识」：stage 一路爬，间隔拉长', () {
      var r = applyReviewGrade(null, gradeKnown, today); // stage 1
      r = applyReviewGrade(r, gradeKnown, '2026-12-05'); // stage 2, +2
      expect(r.stage, 2);
      expect(r.dueDate, '2026-12-07');
      r = applyReviewGrade(r, gradeKnown, '2026-12-07'); // stage 3, +4
      expect(r.stage, 3);
      expect(r.dueDate, '2026-12-11');
    });

    test('stage 封顶在最高档（30 天）', () {
      const top =
          ReviewRecord(stage: 6, lastGrade: 2, dueDate: today, reviewCount: 9);
      final r = applyReviewGrade(top, gradeKnown, today);
      expect(r.stage, 6);
      expect(r.dueDate, '2027-01-03');
    });

    test('评「模糊」：stage 不变，+1 天到期', () {
      const old =
          ReviewRecord(stage: 3, lastGrade: 2, dueDate: today, reviewCount: 4);
      final r = applyReviewGrade(old, gradeFuzzy, today);
      expect(r.stage, 3);
      expect(r.dueDate, '2026-12-05');
    });

    test('新词评「模糊」：stage 0，阶梯 0 天 -> 今天还到期（当天再练）', () {
      final r = applyReviewGrade(null, gradeFuzzy, today);
      expect(r.stage, 0);
      expect(r.dueDate, today);
    });

    test('评「不认识」：stage 归 0，今天到期（当天反复）', () {
      const old =
          ReviewRecord(stage: 4, lastGrade: 2, dueDate: today, reviewCount: 7);
      final r = applyReviewGrade(old, gradeUnknown, today);
      expect(r.stage, 0);
      expect(r.dueDate, today);
      expect(r.reviewCount, 8);
    });
  });

  group('到期判断', () {
    test('无记录（新收藏）立即到期', () {
      expect(reviewIsDue(null, today), isTrue);
    });

    test('到期日 <= 今天算到期，未来不算', () {
      ReviewRecord rec(String due) =>
          ReviewRecord(stage: 1, lastGrade: 2, dueDate: due, reviewCount: 1);
      expect(reviewIsDue(rec('2026-12-03'), today), isTrue);
      expect(reviewIsDue(rec('2026-12-04'), today), isTrue);
      expect(reviewIsDue(rec('2026-12-05'), today), isFalse);
    });
  });

  group('日期加减与编解码', () {
    test('addDaysToYmd 跨月跨年正确', () {
      expect(addDaysToYmd('2026-12-31', 1), '2027-01-01');
      expect(addDaysToYmd('2026-12-04', 30), '2027-01-03');
      expect(addDaysToYmd('2026-12-04', 0), '2026-12-04');
    });

    test('记录表编解码往返；坏条目跳过', () {
      final records = {
        'rapid': const ReviewRecord(
            stage: 2, lastGrade: 2, dueDate: '2026-12-07', reviewCount: 3),
        'vivid': const ReviewRecord(
            stage: 0, lastGrade: 0, dueDate: '2026-12-04', reviewCount: 5),
      };
      final back = decodeReviewRecords(encodeReviewRecords(records));
      expect(back.length, 2);
      expect(back['rapid']!.stage, 2);
      expect(back['rapid']!.dueDate, '2026-12-07');
      expect(back['vivid']!.reviewCount, 5);
      final withBad = decodeReviewRecords({
        'ok': {'stage': 1, 'grade': 2, 'due': '2026-12-05', 'count': 1},
        'bad': 'not a map',
      });
      expect(withBad.keys, ['ok']);
      expect(decodeReviewRecords(null), isEmpty);
      expect(decodeReviewRecords('junk'), isEmpty);
    });
  });
}

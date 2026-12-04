import 'package:english_reading_app/stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // 2026-12-04 是周五；本周一是 2026-11-30。
  final friday = DateTime(2026, 12, 4);

  group('按日累计', () {
    test('addReadingSeconds 累加；0 和负数不记', () {
      var log = <String, int>{};
      log = addReadingSeconds(log, '2026-12-04', 90);
      log = addReadingSeconds(log, '2026-12-04', 30);
      log = addReadingSeconds(log, '2026-12-04', 0);
      log = addReadingSeconds(log, '2026-12-03', -5);
      expect(log, {'2026-12-04': 120});
    });

    test('readingSecondsOn 没记录的日子是 0', () {
      expect(readingSecondsOn(const {}, '2026-12-04'), 0);
      expect(readingSecondsOn(const {'2026-12-04': 61}, '2026-12-04'), 61);
    });
  });

  group('本周（自然周，周一起点）', () {
    test('只算本周一到周日，上周的不算', () {
      final log = {
        '2026-11-29': 600, // 上周日，不算
        '2026-11-30': 60, // 本周一
        '2026-12-04': 120, // 今天（周五）
        '2026-12-06': 30, // 本周日（未来也算进本周窗口）
      };
      expect(readingSecondsThisWeek(log, friday), 210);
    });

    test('周一当天：窗口从今天开始', () {
      final monday = DateTime(2026, 11, 30);
      final log = {'2026-11-29': 600, '2026-11-30': 45};
      expect(readingSecondsThisWeek(log, monday), 45);
    });
  });

  group('连续天数', () {
    test('今天起连续三天', () {
      final log = {
        '2026-12-04': 10,
        '2026-12-03': 10,
        '2026-12-02': 10,
        '2026-11-30': 10, // 中间断了 12-01
      };
      expect(readingStreakDays(log, friday), 3);
    });

    test('今天还没读：从昨天起算，不直接断签', () {
      final log = {'2026-12-03': 10, '2026-12-02': 10};
      expect(readingStreakDays(log, friday), 2);
    });

    test('今天昨天都没读：0', () {
      final log = {'2026-12-02': 10};
      expect(readingStreakDays(log, friday), 0);
      expect(readingStreakDays(const {}, friday), 0);
    });

    test('秒数为 0 的日子不算读过', () {
      final log = {'2026-12-04': 0, '2026-12-03': 10};
      expect(readingStreakDays(log, friday), 1);
    });
  });

  group('分钟换算', () {
    test('secondsToMinutes：0 秒是 0 分，四舍五入', () {
      expect(secondsToMinutes(0), 0);
      expect(secondsToMinutes(30), 1);
      expect(secondsToMinutes(89), 1);
      expect(secondsToMinutes(90), 2);
      expect(secondsToMinutes(600), 10);
    });
  });
}

/// 阅读统计的纯逻辑：按日累计阅读秒数，算今日/本周分钟与连续天数。
///
/// 数据形态：Map<yyyy-MM-dd, int 秒>。计时口径（阅读页执行）：
/// 只统计阅读页在前台可见的停留时间，切后台/锁屏/离开页面都暂停，
/// 每 10 秒落一次账、离开页面时结清零头。

/// 纯函数：往某天账上加 [seconds] 秒（<=0 不记）。
Map<String, int> addReadingSeconds(
    Map<String, int> log, String date, int seconds) {
  if (seconds <= 0) return log;
  final out = Map<String, int>.of(log);
  out[date] = (out[date] ?? 0) + seconds;
  return out;
}

/// 某天的阅读分钟（向下取整到整分钟展示口径由界面决定，这里给原始秒）。
int readingSecondsOn(Map<String, int> log, String date) => log[date] ?? 0;

/// 本周（自然周，周一为起点，含今天）的总秒数。
int readingSecondsThisWeek(Map<String, int> log, DateTime now) {
  final monday = DateTime(now.year, now.month, now.day)
      .subtract(Duration(days: now.weekday - 1));
  var total = 0;
  for (var i = 0; i < 7; i++) {
    final d = monday.add(Duration(days: i));
    total += log[_ymd(d)] ?? 0;
  }
  return total;
}

/// 连续阅读天数：从今天往前数，每天秒数 >0 才算一天。
/// 今天还没读时不从今天断签——从昨天往前数（今天还有机会补上）；
/// 今天和昨天都没读则为 0。
int readingStreakDays(Map<String, int> log, DateTime now) {
  var cursor = DateTime(now.year, now.month, now.day);
  if ((log[_ymd(cursor)] ?? 0) <= 0) {
    cursor = cursor.subtract(const Duration(days: 1));
  }
  var streak = 0;
  while ((log[_ymd(cursor)] ?? 0) > 0) {
    streak++;
    cursor = cursor.subtract(const Duration(days: 1));
  }
  return streak;
}

String _ymd(DateTime d) {
  final m = d.month.toString().padLeft(2, '0');
  final day = d.day.toString().padLeft(2, '0');
  return '${d.year}-$m-$day';
}

/// 秒 -> 分钟（四舍五入，统计展示用：读了 30 秒也算 1 分钟的心意到了；
/// 但 0 秒就是 0 分钟）。
int secondsToMinutes(int seconds) => seconds <= 0 ? 0 : (seconds / 60).round();

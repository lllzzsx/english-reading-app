import 'dart:io';
import 'dart:math' as math;

import 'package:english_reading_app/feed.dart';
import 'package:flutter_test/flutter_test.dart';

/// 管线产物契约测试：test/fixtures/daily_sample.json 是 pipeline/daily_job.py
/// 本地干跑产出的真实 daily.json（GitHub Actions 版每日管线），
/// 用 App 自己的 parseDailyFeed 解析，逐字段核对 schema 契约。
/// 管线改格式时这条测试会先红，避免线上 App 拉到数据却解析不出。
void main() {
  group('daily_job 真实产物 daily_sample.json', () {
    final raw = File('test/fixtures/daily_sample.json').readAsStringSync();
    final parsed = parseDailyFeed(raw);
    final feed = parsed!;

    test('能被 parseDailyFeed 解析，日期为 2026-12-04', () {
      expect(parsed, isNotNull);
      expect(feed.date, '2026-12-04');
    });

    test('恰好 3 篇，档位依次为 简单 / 中等 / 困难', () {
      expect(feed.articles.length, 3);
      expect(feed.articles.map((a) => a.band).toList(), ['简单', '中等', '困难']);
    });

    test('每篇字段与分数复核一致', () {
      for (final a in feed.articles) {
        // 档位必须等于按分数复核出的档（校准阈值 <40 / 40–62 / >62）
        expect(a.band, bandForScore(a.score), reason: a.title);
        // 截取词数落在管线承诺的 450–600 区间
        expect(a.wordCount, inInclusiveRange(450, 600), reason: a.title);
        // 阅读分钟数 = ceil(词数/120)，与管线组装口径一致
        expect(a.minutes, (a.wordCount / 120).ceil(), reason: a.title);
        // 归属日期回填为整份数据的日期
        expect(a.date, '2026-12-04', reason: a.title);
        // 正文非空、无空段
        expect(a.paragraphs, isNotEmpty, reason: a.title);
        expect(a.paragraphs.every((p) => p.trim().isNotEmpty), isTrue,
            reason: a.title);
        // id / url 必备且非空
        expect(a.id, isNotEmpty, reason: a.title);
        expect(a.url, startsWith('http'), reason: a.title);
        // 封面经 parser 校验：要么为空（占位图），要么是合法 http(s) 地址
        expect(a.cover.isEmpty || a.cover.startsWith('http'), isTrue,
            reason: a.title);
        // score 落在校准分数带内（真题带 30.9–82.2，管线分不应离谱）
        expect(a.score, inInclusiveRange(0, 100), reason: a.title);
        expect(math.max(a.score, 0), a.score);
      }
    });
  });
}

import 'dart:convert';
import 'dart:io';

import 'models.dart';

/// 每日文章源（远程每日 JSON）的解析、校验与抓取。
///
/// 数据格式与内置 assets/articles.json 完全相同：
/// - 对象形：{"date": "2026-12-04", "articles": [ {文章}, ... ]}
/// - 或裸数组形：[ {文章}, ... ]（同内置文件）
/// 文章字段：id / title / source / url / cover（封面图 URL，可空）/
/// date（归属日期 yyyy-MM-dd，可空）/ band / score / wordCount / minutes /
/// paragraphs（分段正文数组）。老数据没有 cover / date 也能读（补空）。
///
/// 难度档不信声明、按分数复核：band 必须落在校准阈值对应的档里
///（简单 <40 / 中等 40–62 / 困难 >62），对不上时以分数推出的档为准，
/// 防止数据源把一篇 70 分的文章标成「简单」。

/// 校准阈值（M1 真题校准结论）：简单 <40，中等 40–62，困难 >62。
String bandForScore(double score) {
  if (score < 40) return '简单';
  if (score <= 62) return '中等';
  return '困难';
}

/// yyyy-MM-dd（本地日期）。
String feedTodayString([DateTime? now]) {
  final n = now ?? DateTime.now();
  final m = n.month.toString().padLeft(2, '0');
  final d = n.day.toString().padLeft(2, '0');
  return '${n.year}-$m-$d';
}

/// 一份解析好的每日数据：日期（源里没写时为 null）+ 文章列表。
class DailyFeed {
  final String? date;
  final List<Article> articles;
  const DailyFeed({required this.date, required this.articles});
}

/// 纯函数：封面 URL 校验。只收 http/https 的绝对地址，其余（空、相对路径、
/// 乱写的字符串）一律归为空字符串——宁可显示占位图，也不让坏地址进图片加载。
String validCoverUrl(Object? raw) {
  if (raw is! String) return '';
  final u = raw.trim();
  if (u.isEmpty) return '';
  final uri = Uri.tryParse(u);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return '';
  if (uri.scheme != 'http' && uri.scheme != 'https') return '';
  return u;
}

final _metaTagRe = RegExp(r'<meta[^>]+>', caseSensitive: false);
final _attrRe = RegExp(r'''([\w:-]+)\s*=\s*["']([^"']*)["']''');

/// 纯函数：从文章页 HTML 里提取封面图（懒补拉旧文章封面用）。
/// 顺序与管线一致：og:image → twitter:image；相对地址按页面 URL 补全；
/// 提取不到或地址不合法返回空字符串。
String extractCoverFromHtml(String html, String pageUrl) {
  String? og;
  String? twitter;
  for (final m in _metaTagRe.allMatches(html)) {
    final attrs = <String, String>{};
    for (final a in _attrRe.allMatches(m.group(0)!)) {
      attrs[a.group(1)!.toLowerCase()] = a.group(2)!;
    }
    final key = (attrs['property'] ?? attrs['name'] ?? '').toLowerCase();
    final content = attrs['content'] ?? '';
    if (content.isEmpty) continue;
    if (key == 'og:image' && og == null) og = content;
    if (key == 'twitter:image' && twitter == null) twitter = content;
  }
  final raw = og ?? twitter;
  if (raw == null) return '';
  final base = Uri.tryParse(pageUrl);
  if (base == null) return validCoverUrl(raw);
  return validCoverUrl(base.resolve(raw).toString());
}

/// 纯函数：解析并校验每日 JSON。结构不对、没有一篇合格文章时返回 null。
/// 单篇不合格（缺字段、正文为空）就跳过该篇，其余合格的照常收。
DailyFeed? parseDailyFeed(String raw) {
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return null;
  }
  String? date;
  final Object? listRaw;
  if (decoded is Map<String, dynamic>) {
    date = decoded['date'] as String?;
    listRaw = decoded['articles'];
  } else {
    listRaw = decoded;
  }
  if (listRaw is! List) return null;
  final articles = <Article>[];
  for (final item in listRaw) {
    if (item is! Map<String, dynamic>) continue;
    final a = _parseArticle(item, feedDate: date);
    if (a != null) articles.add(a);
  }
  if (articles.isEmpty) return null;
  return DailyFeed(date: date, articles: articles);
}

Article? _parseArticle(Map<String, dynamic> j, {String? feedDate}) {
  try {
    final paras = (j['paragraphs'] as List?)
        ?.whereType<String>()
        .where((p) => p.trim().isNotEmpty)
        .toList();
    if (paras == null || paras.isEmpty) return null;
    final score = (j['score'] as num?)?.toDouble();
    if (score == null) return null;
    final wordCount = (j['wordCount'] as num?)?.toInt() ??
        paras.join(' ').split(RegExp(r'\s+')).length;
    final ownDate = (j['date'] as String?) ?? '';
    return Article(
      id: j['id'] as String,
      title: j['title'] as String,
      source: (j['source'] as String?) ?? '',
      url: (j['url'] as String?) ?? '',
      // 封面：校验过的才收，坏地址归空（展示时占位/懒补拉）。
      cover: validCoverUrl(j['cover']),
      // 归属日期：文章自带优先，没有就用整份数据的日期，再没有留空。
      date: ownDate.isNotEmpty ? ownDate : (feedDate ?? ''),
      // 档位以分数复核为准，声明的 band 只作参考。
      band: bandForScore(score),
      score: score,
      wordCount: wordCount,
      minutes: (j['minutes'] as num?)?.toInt() ?? (wordCount / 120).ceil(),
      paragraphs: paras,
    );
  } catch (_) {
    return null;
  }
}

/// 纯函数：把新文章累积合并进文章库（追加不替换）。
/// 判重键 = 原文链接（没链接用 id）：同一篇不管哪天拉到、id 是否相同，
/// 都只收录一次；已收录的那篇若缺封面/日期而新数据里有，顺手补上
///（老文章被新管线重新供稿时能自动补封面）。
/// 结果按日期倒序（新在前），无日期的垫底；同日期内保持原有相对顺序。
List<Article> mergeArticlesIntoLibrary(
    List<Article> existing, List<Article> incoming) {
  final byKey = <String, Article>{};
  final order = <String>[];
  void put(Article a) {
    final key = a.dedupeKey;
    final old = byKey[key];
    if (old == null) {
      byKey[key] = a;
      order.add(key);
    } else {
      // 同一篇再来：只补空缺字段，不覆盖已有内容。
      var merged = old;
      if (merged.cover.isEmpty && a.cover.isNotEmpty) {
        merged = merged.copyWith(cover: a.cover);
      }
      if (merged.date.isEmpty && a.date.isNotEmpty) {
        merged = merged.copyWith(date: a.date);
      }
      byKey[key] = merged;
    }
  }

  for (final a in existing) {
    put(a);
  }
  for (final a in incoming) {
    put(a);
  }
  final list = [for (final k in order) byKey[k]!];
  // 按日期倒序稳定排序（带原始下标做 tiebreak，Dart sort 本身不稳定）。
  final decorated = [for (var i = 0; i < list.length; i++) (i, list[i])];
  decorated.sort((x, y) {
    final c = y.$2.date.compareTo(x.$2.date);
    return c != 0 ? c : x.$1.compareTo(y.$1);
  });
  return [for (final e in decorated) e.$2];
}

/// 纯函数：按日期分组（日期倒序，最新一组在最前；无日期的一组垫底，
/// 组内保持传入顺序）。文章库页面用。
List<MapEntry<String, List<Article>>> groupArticlesByDate(
    List<Article> articles) {
  final groups = <String, List<Article>>{};
  for (final a in articles) {
    groups.putIfAbsent(a.date, () => []).add(a);
  }
  final keys = groups.keys.toList()..sort((a, b) => b.compareTo(a)); // '' 天然排最后
  return [for (final k in keys) MapEntry(k, groups[k]!)];
}

/// 纯函数：今天的数据是否还需要拉。
/// 逻辑：上次成功拉到的日期不是今天 → 需要拉（打开 App 补拉的核心判断）。
bool feedNeedsFetch({required String lastFetchedDate, required String today}) =>
    lastFetchedDate != today;

/// 纯函数：由每日 JSON 地址推文章归档地址（同目录的 archive.json，
/// M16）。归档是最近两周文章的合集，格式与每日 JSON 相同，只用于
/// 把旧文章补进文章库。地址不以 /daily.json 结尾时返回 null，不瞎猜。
String? archiveUrlFor(String feedUrl) {
  final u = feedUrl.trim();
  if (!u.endsWith('/daily.json')) return null;
  return '${u.substring(0, u.length - 'daily.json'.length)}archive.json';
}

/// 抓取器：默认走真实 HttpClient；测试可注入假的 GET 实现，
/// 不碰真实网络（与 DeepSeekClient 的 postOverride 同一套路）。
class FeedFetcher {
  final Future<String> Function(Uri url)? getOverride;

  FeedFetcher({this.getOverride});

  Future<String> fetch(Uri url) async {
    if (getOverride != null) return getOverride!(url);
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(url);
      final resp = await req.close().timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) {
        throw FeedError('每日数据源返回 HTTP ${resp.statusCode}');
      }
      return await resp.transform(utf8.decoder).join();
    } finally {
      client.close();
    }
  }
}

class FeedError implements Exception {
  final String message;
  FeedError(this.message);
  @override
  String toString() => message;
}

/// 每日 JSON 原文的文件缓存（构造时注入文件，方便用临时目录单测；
/// App 运行时由 AppStore 提供文档目录里的那个文件）。
class FeedFileCache {
  final File file;
  FeedFileCache(this.file);

  Future<String?> read() async {
    try {
      if (await file.exists()) return await file.readAsString();
    } catch (_) {
      // 读不到当没有缓存。
    }
    return null;
  }

  Future<void> write(String raw) async {
    try {
      await file.writeAsString(raw);
    } catch (_) {
      // 写失败不抛，调用方本次会话照常使用内存中的数据。
    }
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

/// 封面磁盘缓存（M12）：图片字节落盘，杀 App 重开直接读本地文件，
/// 不再每次启动全量重拉（M3c 遗留短板第 3 条）。
///
/// 分工：
/// - 本文件 = 缓存服务 + 纯逻辑（键、图片嗅探、淘汰选择、带重试的取图、
///   单次 HTTP 下载），无 UI 依赖，可单测；
/// - `widgets/cover_image.dart` = 展示组件，只经 [CoverCache.bytesFor]
///   取字节，内存命中 / 磁盘命中 / 网络回源对组件透明。
///
/// 策略：
/// - 目录：应用文档目录下的 `covers/`（与文章数据同寿命，不被系统
///   「清缓存」顺手带走）；文件名 = URL 的 FNV-1a 64 位哈希（跨运行
///   稳定，与 sentence.dart 的键风格一致，只是位数加长防撞）。
/// - 写入：先写同目录临时文件再 rename，避免半截文件冒充成品；
///   写入失败不影响展示（字节已在内存）。
/// - 读盘自愈：文件读不出或字节不像图片（魔数嗅探）→ 删文件、回源
///   网络重拉一轮；网络字节同样过嗅探，不合格不落盘、不当成功。
/// - 容量：总量上限 [CoverCache.defaultMaxBytes]（150MB），每次落盘
///   后检查，超限按文件 mtime 最久未用淘汰（读盘命中会刷新 mtime）。
/// - 并发：同一 URL 的进行中请求全局共享一个 Future，不重复下载；
///   成功结果以 Future 形式留在内存（与旧版 _bytesCache 语义一致，
///   组件重建拿到同一个 Future，不闪占位）；失败不留，下次取用重拉。

/// 封面缓存键：URL 的 FNV-1a 64 位哈希（16 位十六进制）。
/// 同一 URL 永远同一个键；只对调用方给的字符串负责（规范化在
/// cover_image.dart 的 normalizeCoverUrl，调用缓存前已做）。
String coverCacheKey(String url) {
  var hash = 0xcbf29ce484222325;
  for (final byte in utf8.encode(url)) {
    hash ^= byte;
    hash = hash * 0x100000001b3; // VM int 64 位自然回绕
  }
  // 高低 32 位分开格式化：toUnsigned(64) 在 VM 上不可靠，这样写与
  // 哈希值的符号无关，永远 16 位十六进制。
  final hi = (hash >> 32) & 0xffffffff;
  final lo = hash & 0xffffffff;
  return hi.toRadixString(16).padLeft(8, '0') +
      lo.toRadixString(16).padLeft(8, '0');
}

/// 字节魔数嗅探：是不是常见图片格式（JPEG/PNG/GIF/WebP/BMP/
/// AVIF·HEIC 的 ISO BMFF/SVG）。用于两处把关：网络下载回来的字节
/// 不像图就不落盘；磁盘读回的字节不像图就当损坏、自愈重拉。
/// 只看头部魔数，不做完整解码（完整解码在渲染层，嗅探只挡
/// 「HTML 错误页冒充图片」「文件被截断/写坏」这类明显损坏）。
bool looksLikeImageBytes(Uint8List b) {
  if (b.length < 4) return false;
  // JPEG: FF D8 FF
  if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return true;
  // PNG: 89 50 4E 47 0D 0A 1A 0A
  if (b.length >= 8 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47 &&
      b[4] == 0x0D &&
      b[5] == 0x0A &&
      b[6] == 0x1A &&
      b[7] == 0x0A) {
    return true;
  }
  // GIF: 'GIF8'
  if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38) {
    return true;
  }
  // WebP: 'RIFF'....'WEBP'
  if (b.length >= 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    return true;
  }
  // BMP: 'BM'
  if (b[0] == 0x42 && b[1] == 0x4D) return true;
  // ISO BMFF（AVIF/HEIC 等）: 第 4..8 字节 'ftyp'
  if (b.length >= 8 &&
      b[4] == 0x66 &&
      b[5] == 0x74 &&
      b[6] == 0x79 &&
      b[7] == 0x70) {
    return true;
  }
  // SVG: 跳过 BOM/空白后以 '<' 开头且前 512 字节内有 '<svg'
  //（纯 '<' 开头也可能是 HTML 错误页，必须见到 <svg 才算）。
  var start = 0;
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
    start = 3;
  }
  while (start < b.length &&
      (b[start] == 0x20 || b[start] == 0x09 || b[start] == 0x0A || b[start] == 0x0D)) {
    start++;
  }
  if (start < b.length && b[start] == 0x3C) {
    final head = String.fromCharCodes(
        b.sublist(0, b.length < 512 ? b.length : 512));
    if (head.contains('<svg')) return true;
  }
  return false;
}

/// 缓存目录里一个成品文件的账目（淘汰计算的输入）。
class CoverCacheEntry {
  final String key;
  final int size;
  final int lastAccessMillis;
  const CoverCacheEntry({
    required this.key,
    required this.size,
    required this.lastAccessMillis,
  });
}

/// 纯函数：总量超 [maxBytes] 时，按最久未用（lastAccess 最小）优先
/// 选出要淘汰的键，直到剩余总量达标。[protectedKey]（刚落盘的那个）
/// 不淘汰——除非只剩它一个还超限，那也留着（删了等于白下载）。
List<String> selectCoverEvictions(
  List<CoverCacheEntry> entries,
  int maxBytes, {
  String? protectedKey,
}) {
  var total = 0;
  for (final e in entries) {
    total += e.size;
  }
  if (total <= maxBytes) return const [];
  final sorted = [...entries]
    ..sort((a, b) => a.lastAccessMillis.compareTo(b.lastAccessMillis));
  final evict = <String>[];
  for (final e in sorted) {
    if (total <= maxBytes) break;
    if (e.key == protectedKey) continue;
    evict.add(e.key);
    total -= e.size;
  }
  return evict;
}

/// 带重试地执行 [attempt]：抛错或返回 null 都算一次失败并重试，
/// 最多 [maxAttempts] 次，间隔按次数递增（baseDelay × 第几次）。
/// attempt/delay 均可注入，纯逻辑可单测（M5 阶段 C，自
/// cover_image.dart 迁入，签名与语义不变）。
Future<T?> fetchCoverWithRetry<T>(
  Future<T?> Function() attempt, {
  int maxAttempts = 3,
  Duration baseDelay = const Duration(milliseconds: 600),
  Future<void> Function(Duration)? delay,
}) async {
  final wait = delay ?? Future<void>.delayed;
  for (var i = 0; i < maxAttempts; i++) {
    try {
      final result = await attempt();
      if (result != null) return result;
    } catch (_) {
      // 单次失败不外抛，交给重试；次数用尽后整体返回 null。
    }
    if (i < maxAttempts - 1) await wait(baseDelay * (i + 1));
  }
  return null;
}

/// 单次封面下载（一次尝试，不含重试）：8 秒超时、非 200 抛错、
/// 空字节抛错。重试轮次由 [CoverCache] 用 fetchCoverWithRetry 包。
Future<Uint8List> downloadCoverBytes(String url) async {
  final client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await client
        .getUrl(Uri.parse(url))
        .timeout(const Duration(seconds: 8));
    req.headers.set(HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36');
    final resp = await req.close().timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) {
      throw HttpException('封面图 HTTP ${resp.statusCode}', uri: Uri.parse(url));
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in resp.timeout(const Duration(seconds: 8))) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) throw const HttpException('封面图为空');
    return bytes;
  } finally {
    client.close();
  }
}

/// 单次下载的实现签名（可注入假实现做测试）。
typedef CoverDownloader = Future<Uint8List> Function(String url);

class CoverCache {
  /// 缓存总容量上限：150MB（常量，可构造时覆盖）。
  static const int defaultMaxBytes = 150 * 1024 * 1024;

  final Future<Directory> Function() _directoryProvider;
  final CoverDownloader _downloader;
  final Future<void> Function(Duration)? _retryDelay;
  final int maxBytes;

  Future<Directory>? _dirFuture;

  /// URL → 加载 Future：进行中共享、成功后留存（字节随 Future 走），
  /// 失败在 _loadAndTrack 里自摘除，下次取用重新来一轮。
  final _futures = <String, Future<Uint8List>>{};

  int _tmpSeq = 0;

  CoverCache({
    Future<Directory> Function()? directoryProvider,
    CoverDownloader? downloader,
    Future<void> Function(Duration)? retryDelay,
    this.maxBytes = defaultMaxBytes,
  })  : _directoryProvider = directoryProvider ?? _defaultDirectory,
        _downloader = downloader ?? downloadCoverBytes,
        _retryDelay = retryDelay;

  static Future<Directory> _defaultDirectory() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/covers');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> _dir() => _dirFuture ??= _directoryProvider();

  /// 取封面字节：内存（已加载的 Future）→ 磁盘缓存 → 网络（带重试，
  /// 成功后落盘）。全失败抛 HttpException（与旧版加载器口径一致，
  /// 组件层按 hasError 走占位/重试）。
  /// [url] 须已规范化（见 normalizeCoverUrl）。
  Future<Uint8List> bytesFor(String url) {
    return _futures.putIfAbsent(url, () => _loadAndTrack(url));
  }

  Future<Uint8List> _loadAndTrack(String url) async {
    try {
      return await _load(url);
    } catch (_) {
      // 失败不留：摘掉自己，下次 bytesFor 重新来一轮（重新进页面、
      // 点占位重试都靠这条）。摘除发生在错误向监听者传播之前。
      _futures.remove(url);
      rethrow;
    }
  }

  Future<Uint8List> _load(String url) async {
    final fromDisk = await _readFromDisk(url);
    if (fromDisk != null) return fromDisk;
    final bytes = await fetchCoverWithRetry(() async {
      final b = await _downloader(url);
      // 回源字节也要像图才算成功：挡下 200 的 HTML 错误页等假图。
      return looksLikeImageBytes(b) ? b : null;
    }, maxAttempts: 4, delay: _retryDelay);
    if (bytes == null) {
      throw HttpException('封面图加载失败（已重试）', uri: Uri.parse(url));
    }
    await _store(url, bytes);
    return bytes;
  }

  /// 读盘命中返回字节；未命中/读不出/不像图返回 null（后两种会把
  /// 坏文件删掉，交给网络回源自愈）。命中时刷新 mtime 供 LRU 排序。
  Future<Uint8List?> _readFromDisk(String url) async {
    File? file;
    try {
      final dir = await _dir();
      file = File('${dir.path}/${coverCacheKey(url)}');
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      if (!looksLikeImageBytes(bytes)) {
        await _deleteQuietly(file);
        return null;
      }
      unawaited(file.setLastModified(DateTime.now()).catchError((_) => file!));
      return bytes;
    } catch (_) {
      if (file != null) await _deleteQuietly(file);
      return null;
    }
  }

  /// 落盘：临时文件写满再 rename（不留半截成品）；失败不外抛
  /// （字节已拿到，展示不受影响），rename 失败时直写兜底一次。
  /// 落盘后顺手做一次容量淘汰。
  Future<void> _store(String url, Uint8List bytes) async {
    final key = coverCacheKey(url);
    try {
      final dir = await _dir();
      final target = File('${dir.path}/$key');
      final tmp = File('${dir.path}/$key.tmp${_tmpSeq++}');
      try {
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(target.path);
      } catch (_) {
        await _deleteQuietly(tmp);
        await target.writeAsBytes(bytes, flush: true);
      }
    } catch (_) {
      // 落盘整体失败：不影响本次展示，下次打开重拉。
    }
    await _evictIfNeeded(protectedKey: key);
  }

  /// 容量淘汰：盘点成品文件总量，超上限按最久未用删到达标；
  /// 顺带清掉残留的 .tmp 临时文件（上次进程被杀留下的）。
  Future<void> _evictIfNeeded({String? protectedKey}) async {
    try {
      final dir = await _dir();
      final entries = <CoverCacheEntry>[];
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        if (name.contains('.tmp')) {
          await _deleteQuietly(entity);
          continue;
        }
        final st = await entity.stat();
        entries.add(CoverCacheEntry(
          key: name,
          size: st.size,
          lastAccessMillis: st.modified.millisecondsSinceEpoch,
        ));
      }
      for (final key in selectCoverEvictions(entries, maxBytes,
          protectedKey: protectedKey)) {
        await _deleteQuietly(File('${dir.path}/$key'));
      }
    } catch (_) {
      // 淘汰失败不影响功能：大不了下次落盘再清。
    }
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 删不掉就算了，不让清理动作变成新的失败源。
    }
  }
}

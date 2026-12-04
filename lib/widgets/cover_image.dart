import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models.dart';
import '../state.dart';

/// 封面图组件族：下载内存缓存 + 占位图 + 文章封面槽位。
///
/// 策略（规范第二节 6 与 M3c 要求）：
/// - 同一张图全 App 只下载一次：静态 Map 按 URL 缓存下载 Future，
///   列表滑动、页面切换都不重复下载、不闪。
/// - 固定尺寸由调用方给（SizedBox/AspectRatio 包裹），图片 BoxFit.cover
///   裁剪，加载中和失败都顶占位，不撑动布局、不弹错误。
/// - 占位 = 来源色块 + 刊物首字母 + 刊物名，颜色由刊物名哈希稳定决定，
///   同一刊物永远同一色。
/// - M5 阶段 C：单次下载尝试 8 秒超时，一次加载内部自动重试
///   （间隔递增）；每次加载的最终成败经 [CoverImageLoader.onResult]
///   上报，由 AppState 累计持久化，设置页「关于」可见——封面长期占位
///   时先看这个计数，再决定要不要上自托管/代理。
/// - M8：加载轮次提到 4 次尝试；失败占位可点重试、重新进页面也会
///   再拉一轮；同一 URL 的成败每个会话只上报一次（见 _loadCover），
///   免得一个长期打不通的图源把累计失败数冲成噪声。

const _palette = <Color>[
  Color(0xFF0F766E), // teal（与主题种子色同系）
  Color(0xFF7C5C2E),
  Color(0xFF4C5B9E),
  Color(0xFF8C4A6E),
  Color(0xFF3E6B8C),
  Color(0xFF6B7C3E),
  Color(0xFF94553A),
  Color(0xFF5B5EA6),
];

Color sourceColor(String source) {
  if (source.isEmpty) return _palette[0];
  var h = 0;
  for (final c in source.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return _palette[h % _palette.length];
}

/// 占位图：来源色块 + 首字母 + 刊物名。
class CoverPlaceholder extends StatelessWidget {
  final String source;
  const CoverPlaceholder({super.key, required this.source});

  @override
  Widget build(BuildContext context) {
    final color = sourceColor(source);
    final initial =
        source.isEmpty ? '文' : String.fromCharCode(source.runes.first);
    return Container(
      color: color,
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            initial,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 30,
              fontWeight: FontWeight.w800,
              fontFamily: 'Georgia',
            ),
          ),
          if (source.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 0),
              child: Text(
                source,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 11),
              ),
            ),
        ],
      ),
    );
  }
}

/// 带重试地执行 [attempt]：抛错或返回 null 都算一次失败并重试，
/// 最多 [maxAttempts] 次，间隔按次数递增（baseDelay × 第几次）。
/// attempt/delay 均可注入，纯逻辑可单测（M5 阶段 C）。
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

/// 纯函数：把数据里的封面 URL 收拾成能直接请求的形式——
/// 去首尾空白；协议相对地址（//host/…）补成 https://。
/// 其余原样返回（http: 是否放行由系统网络策略决定，这里不擅自改写）。
String normalizeCoverUrl(String raw) {
  final url = raw.trim();
  if (url.startsWith('//')) return 'https:$url';
  return url;
}

/// 封面加载诊断出口：每次「一轮加载」（含内部重试）结束回调一次，
/// true=拿到字节，false=全失败走占位。AppState 在构造时挂上回调
/// 累计并持久化；无 UI 依赖。
class CoverImageLoader {
  CoverImageLoader._();

  static void Function(bool ok)? onResult;
}

final _bytesCache = <String, Future<Uint8List>>{};

/// 本会话已上报过成败的 URL（M8）：同一 URL 无论重试多少轮、被多少个
/// 组件展示，成败只计一次。否则一个长期打不通的图源（如设备网络
/// 到不了的 CDN）每次进页面都 +1 失败，累计计数很快被单个坏源刷满，
/// 设置页想看整体健康度时反而看不出来。
final _outcomeReported = <String>{};

/// 取某 URL 的加载 Future（全局缓存：同图只下一份；失败的条目由
/// [_loadCover] 自己摘除，下次取用会重新拉一轮）。
Future<Uint8List> _coverFutureFor(String rawUrl) {
  final url = normalizeCoverUrl(rawUrl);
  return _bytesCache.putIfAbsent(url, () => _loadCover(url));
}

/// 一轮封面加载：内部重试 4 次（间隔递增），最终成败按 URL 去重上报。
Future<Uint8List> _loadCover(String url) async {
  final bytes =
      await fetchCoverWithRetry(() => _download(url), maxAttempts: 4);
  if (bytes == null) {
    // 失败不留在缓存里：下次展示（重新进页面 / 点占位）还有机会重试。
    _bytesCache.remove(url);
    if (_outcomeReported.add(url)) CoverImageLoader.onResult?.call(false);
    throw HttpException('封面图加载失败（已重试）', uri: Uri.parse(url));
  }
  if (_outcomeReported.add(url)) CoverImageLoader.onResult?.call(true);
  return bytes;
}

Future<Uint8List> _download(String url) async {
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

/// 按 URL 显示封面图（带全局下载缓存）。加载中显示占位；
/// 加载失败默认显示占位，[hideOnError] 时改为整体不显示
///（阅读页横幅用：图挂了就不占地方）。
/// M8 改为有状态：加载 Future 在 initState 里取定（不再在 build 里
/// 增删缓存）；失败后点占位可手动再拉一轮，组件重建（重新进页面）
/// 也会重新取 Future——失败条目已被加载器摘出缓存，等于自动再试一轮。
class CoverImageView extends StatefulWidget {
  final String url;
  final String source;
  final bool hideOnError;

  const CoverImageView({
    super.key,
    required this.url,
    required this.source,
    this.hideOnError = false,
  });

  @override
  State<CoverImageView> createState() => _CoverImageViewState();
}

class _CoverImageViewState extends State<CoverImageView> {
  Future<Uint8List>? _future;

  @override
  void initState() {
    super.initState();
    if (widget.url.isNotEmpty) _future = _coverFutureFor(widget.url);
  }

  @override
  void didUpdateWidget(CoverImageView old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      _future = widget.url.isEmpty ? null : _coverFutureFor(widget.url);
    }
  }

  void _retry() {
    if (widget.url.isEmpty) return;
    setState(() => _future = _coverFutureFor(widget.url));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.url.isEmpty || _future == null) {
      return widget.hideOnError
          ? const SizedBox.shrink()
          : CoverPlaceholder(source: widget.source);
    }
    return FutureBuilder<Uint8List>(
      future: _future,
      builder: (context, snap) {
        if (snap.hasData) {
          return Image.memory(
            snap.data!,
            fit: BoxFit.cover,
            gaplessPlayback: true,
          );
        }
        if (snap.hasError) {
          if (widget.hideOnError) return const SizedBox.shrink();
          // 失败占位可点重试：再拉一轮，不靠自动死循环打不通的主机。
          return GestureDetector(
            onTap: _retry,
            child: CoverPlaceholder(source: widget.source),
          );
        }
        return CoverPlaceholder(source: widget.source);
      },
    );
  }
}

/// 阅读页顶部封面横幅：有封面且图真加载成功了才显示并占位；
/// 没封面、补拉没拿到、图下载失败，一律塌陷成零高度，不留空白。
class ArticleCoverBanner extends StatefulWidget {
  final Article article;
  final AppState state;
  final double height;

  const ArticleCoverBanner({
    super.key,
    required this.article,
    required this.state,
    this.height = 190,
  });

  @override
  State<ArticleCoverBanner> createState() => _ArticleCoverBannerState();
}

class _ArticleCoverBannerState extends State<ArticleCoverBanner> {
  @override
  void initState() {
    super.initState();
    widget.state.ensureCover(widget.article);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final url = widget.state.coverFor(widget.article);
        if (url.isEmpty) return const SizedBox.shrink();
        final future = _coverFutureFor(url);
        return FutureBuilder<Uint8List>(
          future: future,
          builder: (context, snap) {
            if (!snap.hasData) {
              // 失败条目已由加载器摘出缓存，状态下次通知重建时会再拉一轮。
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: SizedBox(
                  height: widget.height,
                  width: double.infinity,
                  child: Image.memory(snap.data!,
                      fit: BoxFit.cover, gaplessPlayback: true),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// 文章封面槽位：负责触发懒补拉并按文章实际封面渲染。
/// - 文章自带 cover 或补拉缓存里有 → 显示图（失败按 [hideOnError] 处理）；
/// - 都没有 → [placeholderWhenEmpty] 时显示占位，否则不占地方
///   （阅读页横幅：没封面就不显示）。
class ArticleCoverSlot extends StatefulWidget {
  final Article article;
  final AppState state;
  final bool placeholderWhenEmpty;
  final bool hideOnError;

  const ArticleCoverSlot({
    super.key,
    required this.article,
    required this.state,
    this.placeholderWhenEmpty = true,
    this.hideOnError = false,
  });

  @override
  State<ArticleCoverSlot> createState() => _ArticleCoverSlotState();
}

class _ArticleCoverSlotState extends State<ArticleCoverSlot> {
  @override
  void initState() {
    super.initState();
    // 展示即补拉：数据里没封面才触发，state 内部有缓存与防重复。
    widget.state.ensureCover(widget.article);
  }

  @override
  void didUpdateWidget(ArticleCoverSlot old) {
    super.didUpdateWidget(old);
    if (old.article.id != widget.article.id) {
      widget.state.ensureCover(widget.article);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.state,
      builder: (context, _) {
        final url = widget.state.coverFor(widget.article);
        if (url.isEmpty) {
          return widget.placeholderWhenEmpty
              ? CoverPlaceholder(source: widget.article.source)
              : const SizedBox.shrink();
        }
        return CoverImageView(
          url: url,
          source: widget.article.source,
          hideOnError: widget.hideOnError,
        );
      },
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'translation.dart' show sanitizeApiKey;

/// Deepgram 高音质朗读（M17）：填了 Deepgram API Key 后，朗读改走
/// Deepgram 的 Aura 声音（REST /v1/speak 合成 mp3 本地播放），
/// 没填 Key 或这条路任何一步失败时，调用方（tts.dart 的 TtsService）
/// 安静回退系统 TTS——本文件只负责 Deepgram 这一条路本身。
///
/// 设计要点：
/// - 声音固定 aura-2-thalia-en（本期不做声音选择，见任务书）。
/// - Deepgram REST 单次合成上限 2000 字符：文本先按句切成
///   ≤ [deepgramMaxChunkChars] 字符的分片（[chunkTextForSpeech]），
///   逐片合成、逐片播放；当前片播放时预取下一片，段落内不留静默。
/// - 合成结果按 sha1(model + 文本) 落盘缓存（[deepgramCacheFileName]）：
///   同一段/同一个词第二次读直接播缓存，不重复请求、不重复扣费。
/// - Key 由调用方经 keyProvider 现读（设置页改完立刻生效），
///   绝不写死在代码里、绝不进日志。
/// - 播放器与网络都留了注入点（player / fetchOverride），单测用假件
///   验协议与状态机，不碰真实网络与平台插件。

/// 本期固定声音（Deepgram Aura 2 美音女声）。
const deepgramModel = 'aura-2-thalia-en';

/// 分片字符上限：Deepgram REST /v1/speak 的硬上限是 2000 字符，
/// 留 200 余量给标点/空白口径差异。
const deepgramMaxChunkChars = 1800;

const _deepgramEndpoint = 'https://api.deepgram.com/v1/speak';

/// 一片待朗读文本：[text] 是原文的子串，[start]/[end] 是它在
/// 原文里的字符偏移（[start, end)）——朗读页据此做分片级高亮。
class SpeechChunk {
  final String text;
  final int start;
  final int end;

  const SpeechChunk({required this.text, required this.start, required this.end});

  @override
  bool operator ==(Object other) =>
      other is SpeechChunk &&
      other.text == text &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(text, start, end);

  @override
  String toString() => 'SpeechChunk($start..$end, ${text.length} chars)';
}

/// 纯函数：把整段文本按句切成 ≤ [maxChars] 字符的分片。
///
/// 先按句末标点（. ! ? …，含其后的收尾引号/括号）+ 空白切出句界，
/// 再贪心打包：整句放得下就整句进片；单句本身超限时在词界硬切。
/// 返回的分片 text 是原文的逐字子串（片间空白不重复计入任何一片），
/// 偏移可直接映射回原文。空白文本返回空列表。
List<SpeechChunk> chunkTextForSpeech(String text, {int maxChars = 1800}) {
  if (maxChars <= 0) {
    throw ArgumentError.value(maxChars, 'maxChars', 'must be positive');
  }
  final sentences = _sentenceSpans(text);
  final chunks = <SpeechChunk>[];
  var curStart = -1;
  var curEnd = -1;

  void flush() {
    if (curStart >= 0) {
      chunks.add(SpeechChunk(
        text: text.substring(curStart, curEnd),
        start: curStart,
        end: curEnd,
      ));
      curStart = -1;
      curEnd = -1;
    }
  }

  for (final (s, e) in sentences) {
    final len = e - s;
    if (len > maxChars) {
      // 单句超限：先收掉手头攒的，再把这句在词界硬切成多片。
      flush();
      var pos = s;
      while (pos < e) {
        var cut = pos + maxChars;
        if (cut >= e) {
          cut = e;
        } else {
          // 优先在上限内的最后一个空白处断（别把词劈两半）；
          // 实在没有空白（整段无空格）才硬切在上限处。
          final ws = text.lastIndexOf(RegExp(r'\s'), cut - 1);
          if (ws > pos) cut = ws;
        }
        // 片尾不留空白，下一片从空白后开始（空白不进任何一片）。
        var pieceEnd = cut;
        while (pieceEnd > pos && _isSpace(text.codeUnitAt(pieceEnd - 1))) {
          pieceEnd--;
        }
        if (pieceEnd > pos) {
          chunks.add(SpeechChunk(
            text: text.substring(pos, pieceEnd),
            start: pos,
            end: pieceEnd,
          ));
        }
        pos = cut;
        while (pos < e && _isSpace(text.codeUnitAt(pos))) {
          pos++;
        }
      }
      continue;
    }
    if (curStart < 0) {
      curStart = s;
      curEnd = e;
    } else if (e - curStart <= maxChars) {
      curEnd = e; // 这句和前面攒的合起来还没超限，续上。
    } else {
      flush();
      curStart = s;
      curEnd = e;
    }
  }
  flush();
  return chunks;
}

bool _isSpace(int codeUnit) =>
    codeUnit == 0x20 || codeUnit == 0x09 || codeUnit == 0x0A || codeUnit == 0x0D;

/// 句界扫描：返回每句的 [start, end) 偏移（已剥掉首尾空白）。
/// 句末 = 一串终止标点（.!?…）+ 可选的收尾引号/括号，之后是空白或文末；
/// 换行也算软边界（标题/列表行常没句号）。小数点（3.14）这类
/// 两边都是数字的 '.' 不算句末。
List<(int, int)> _sentenceSpans(String text) {
  final spans = <(int, int)>[];
  final n = text.length;
  var start = 0;

  void push(int end) {
    var s = start;
    var e = end;
    while (s < e && _isSpace(text.codeUnitAt(s))) {
      s++;
    }
    while (e > s && _isSpace(text.codeUnitAt(e - 1))) {
      e--;
    }
    if (s < e) spans.add((s, e));
  }

  var i = 0;
  while (i < n) {
    final c = text[i];
    if (c == '\n' || c == '\r') {
      push(i);
      i++;
      start = i;
      continue;
    }
    if (c == '.' || c == '!' || c == '?' || c == '…') {
      // 小数点：前后都是数字时不是句末（3.14、2.0）。
      if (c == '.' &&
          i > 0 &&
          i + 1 < n &&
          _isDigit(text.codeUnitAt(i - 1)) &&
          _isDigit(text.codeUnitAt(i + 1))) {
        i++;
        continue;
      }
      var j = i + 1;
      // 连着的终止标点算一处句末（?!、...、……）。
      while (j < n && '.!?…'.contains(text[j])) {
        j++;
      }
      // 收尾引号/括号跟句末走（.”、"、') 等）。
      while (j < n && '"\'”’）)」』】'.contains(text[j])) {
        j++;
      }
      // 句末之后必须是空白或文末（example.com 这种中间的点不算）。
      if (j >= n || _isSpace(text.codeUnitAt(j))) {
        push(j);
        i = j;
        start = j;
        continue;
      }
      i = j;
      continue;
    }
    i++;
  }
  push(n);
  return spans;
}

bool _isDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;

/// 句界跨度（公开版）：朗读页算「当前句」浅高亮范围用，
/// 与分片共用同一套句界口径。
List<(int, int)> sentenceSpansFor(String text) => _sentenceSpans(text);

/// 纯函数：文本里每个词的字符跨度（最大非空白串，含标点——
/// 朗读计时估算只求大致落点，标点跟着前词走正合适）。
List<(int, int)> speechWordSpans(String text) {
  final spans = <(int, int)>[];
  final re = RegExp(r'\S+');
  for (final m in re.allMatches(text)) {
    spans.add((m.start, m.end));
  }
  return spans;
}

/// 纯函数：按已播时长估算「正在读的词」（M18 两级高亮的深色级）。
///
/// 没有逐词时间戳时的近似：每个词的发音时长与其字符数成正比，
/// 词后空格算 1 个字符的停顿份额。elapsed/total 给出进度比例，
/// 落进哪个词的累计份额就返回哪个词的字符范围。total 不可用
/// （<= 0）或文本无词时返回 null（调用方降级为只亮分片）。
(int, int)? estimateWordRangeAt(
  String text, {
  required Duration elapsed,
  required Duration? total,
}) {
  final words = speechWordSpans(text);
  if (words.isEmpty) return null;
  if (total == null || total <= Duration.zero) return null;
  final frac = elapsed.inMicroseconds / total.inMicroseconds;
  if (frac <= 0) return words.first;
  if (frac >= 1) return words.last;
  var totalWeight = 0;
  for (final (s, e) in words) {
    totalWeight += (e - s) + 1;
  }
  final target = frac * totalWeight;
  var acc = 0.0;
  for (final (s, e) in words) {
    acc += (e - s) + 1;
    if (target < acc) return (s, e);
  }
  return words.last;
}

/// 纯函数：分片音频的缓存文件名 = sha1(model + '\n' + 文本) 的 hex + .mp3。
/// 同文本同声音永远同名（命中缓存），换文本/换声音必然不同名。
String deepgramCacheFileName(String text, {String model = deepgramModel}) =>
    '${sha1.convert(utf8.encode('$model\n$text'))}.mp3';

/// 一次 Deepgram 合成请求的全部材料（与 translation.dart 的
/// ChatRequest 同款：真实发送与假客户端共用一条构建路径，
/// 编码问题在单测里就能测到）。
class DeepgramRequest {
  final Uri url;
  final Map<String, String> headers;
  final List<int> bodyBytes;

  const DeepgramRequest({
    required this.url,
    required this.headers,
    required this.bodyBytes,
  });

  /// 正文字节解回字符串（测试用）。
  String get body => utf8.decode(bodyBytes);
}

/// 纯函数：拼一次 /v1/speak 请求。Key 先经 [sanitizeApiKey] 清洗
/// （粘贴混进的空白/全角字符进请求头会直接炸 dart:io 的头校验）。
DeepgramRequest buildDeepgramRequest({
  required String apiKey,
  required String text,
  String model = deepgramModel,
}) {
  return DeepgramRequest(
    url: Uri.parse('$_deepgramEndpoint?model=$model&encoding=mp3'),
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Authorization': 'Token ${sanitizeApiKey(apiKey)}',
    },
    bodyBytes: utf8.encode(jsonEncode({'text': text})),
  );
}

/// 测试注入点：替换真实 HTTP 发送（URL, 头, 正文字节）-> 音频字节。
/// 非 200/网络失败由实现抛错，服务层一律按「这条路走不通」处理。
typedef DeepgramFetchOverride = Future<List<int>> Function(
    Uri url, Map<String, String> headers, List<int> bodyBytes);

/// 播放器注入点：朗读服务只依赖这两个动作，真实实现包
/// audioplayers，单测用假件记录顺序与打断。
abstract class SpeechAudioPlayer {
  /// 播放 [path] 指向的音频文件；返回的 Future 在**自然播完**时
  /// 完成，被 [stop] 打断时也完成（调用方靠代次号区分这两种情况，
  /// 不靠这个 Future 的结果猜）。播放器自身出错时抛错。
  Future<void> playFile(String path);

  /// 停掉当前播放；没有在播时是空操作。
  Future<void> stop();

  /// 当前播放位置（词级进度估算用）；没在播/拿不到返回 null。
  Future<Duration?> position();

  /// 当前音频总时长；没在播/拿不到返回 null。
  Future<Duration?> duration();
}

/// [SpeechAudioPlayer] 的真实实现：一个 audioplayers 播放器实例，
/// 全 App 共用一个（DeepgramTtsService 是单例注入，见 tts.dart）。
///
/// 播放器**懒创建**：AudioPlayer 构造时就会异步初始化平台通道，
/// 若在服务构造时就建好，任何构造 AppState 的单元测试都会被它的
/// MissingPluginException 毒到（M17 实测）。没填 Key 的用户也
/// 永远不会走到这里，懒创建对他们是零成本。
class AudioplayersSpeechPlayer implements SpeechAudioPlayer {
  AudioPlayer? _playerInstance;
  Completer<void>? _pending;

  AudioPlayer get _player {
    final existing = _playerInstance;
    if (existing != null) return existing;
    final created = AudioPlayer();
    created.onPlayerComplete.listen((_) {
      final p = _pending;
      _pending = null;
      if (p != null && !p.isCompleted) p.complete();
    });
    _playerInstance = created;
    return created;
  }

  @override
  Future<void> playFile(String path) async {
    final prev = _pending;
    if (prev != null && !prev.isCompleted) prev.complete();
    final completer = Completer<void>();
    _pending = completer;
    try {
      await _player.stop();
      await _player.play(DeviceFileSource(path));
    } catch (_) {
      if (identical(_pending, completer)) _pending = null;
      rethrow;
    }
    await completer.future;
  }

  @override
  Future<void> stop() async {
    final p = _pending;
    _pending = null;
    if (p != null && !p.isCompleted) p.complete();
    if (_playerInstance == null) return; // 还没播过，没什么可停的。
    try {
      await _player.stop();
    } catch (_) {
      // 停不下来也不打扰用户（同 TtsService.stop 的口径）。
    }
  }

  @override
  Future<Duration?> position() async {
    if (_playerInstance == null) return null;
    try {
      return await _player.getCurrentPosition();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Duration?> duration() async {
    if (_playerInstance == null) return null;
    try {
      return await _player.getDuration();
    } catch (_) {
      return null;
    }
  }
}

/// Deepgram 朗读服务：合成 + 缓存 + 逐片播放的状态机。
///
/// 代次（generation）纪律：每次 speak/speakWord/stop 都先把代次 +1，
/// 进行中的旧会话在每个 await 点后核对代次，发现过期立刻收手——
/// 这样「停掉后迟到的完成回调」「连点两次朗读」都不会串音。
/// 代次自增必须发生在任何 await 之前（见 [stop] 的实现说明）。
class DeepgramTtsService {
  /// 当前 Deepgram API Key 的读取器（现读现用，设置页改完立刻生效）。
  final String Function() keyProvider;

  final DeepgramFetchOverride? fetchOverride;
  final SpeechAudioPlayer _player;
  final Future<Directory> Function()? cacheDirOverride;

  /// 中转朗读取音频（M18）：登录云端账号后由 AppState 挂上——
  /// 文本交自家服务器合成（服务器直连 Deepgram，手机不用梯子），
  /// 返回 mp3 字节；退出登录时置回 null。中转失败自动落回下面的
  /// 直连 Deepgram（填了 Key 时），两条路都断才算这片失败。
  /// 中转与直连共用同一份 sha1 落盘缓存：同一段文字不管走哪条路
  /// 合成的，缓存里都是同一份文件。
  Future<List<int>> Function(String text)? relayFetch;

  /// 分片上限（测试可调小以便造多片场景）。
  final int maxChunkChars;

  int _generation = 0;
  Future<Directory>? _cacheDirFuture;

  DeepgramTtsService({
    required this.keyProvider,
    this.fetchOverride,
    SpeechAudioPlayer? player,
    this.cacheDirOverride,
    this.maxChunkChars = deepgramMaxChunkChars,
  }) : _player = player ?? AudioplayersSpeechPlayer();

  /// 中转可用（已登录）或填了（清洗后非空的）Key 才算启用；
  /// 两样都没有 = 整条路不存在，调用方连试都不用试。
  bool get isConfigured =>
      relayFetch != null || sanitizeApiKey(keyProvider()).isNotEmpty;

  String get _apiKey => sanitizeApiKey(keyProvider());

  /// 朗读整段文本：逐片合成并播放，当前片播放时预取下一片。
  ///
  /// 返回 true = 这段已由 Deepgram 接管（全部播完，或中途被 stop/
  /// 新朗读打断——打断不是失败，调用方不要再用系统 TTS 重读）；
  /// 返回 false = Deepgram 路走不通（断网/接口报错/Key 无效），
  /// 调用方应整段回退系统 TTS。多片文本中途失败时前面的片已经
  /// 播过、回退会整段重读——但朗读页是一段一 utterance、段落
  /// 几乎都只有一片，这个代价实际基本不发生，换来的是不截断。
  /// [onChunkStart] 在每片开口时回调该片在原文中的偏移范围，
  /// 供朗读页做分片级（浅）高亮；被打断的会话不会再回调。
  /// [onWordRange] 在播放中按已播时长估算回调「正在读的词」的
  /// 偏移范围（深高亮，见 [estimateWordRangeAt]）；估算不可用
  /// （播放器报不出时长）时不回调，朗读页只亮分片。
  Future<bool> speak(
    String text, {
    void Function(int start, int end)? onChunkStart,
    void Function(int start, int end)? onWordRange,
  }) async {
    if (!isConfigured) return false;
    final chunks = chunkTextForSpeech(text, maxChars: maxChunkChars);
    if (chunks.isEmpty) return false;
    final gen = ++_generation;

    Future<File?>? prefetch;
    for (var i = 0; i < chunks.length; i++) {
      if (gen != _generation) return true; // 已被打断，接管成立。
      final Future<File?> current;
      if (prefetch != null) {
        current = prefetch;
        prefetch = null;
      } else {
        current = _ensureFile(chunks[i]);
      }
      // 先把下一片的合成/缓存查找挂起来，与本片的播放并行。
      if (i + 1 < chunks.length) {
        prefetch = _ensureFile(chunks[i + 1]);
        // 预取失败不许变成未捕获异步错误：真正的错误在轮到它时
        // 由 await 它的那一轮按 null 处理。
        prefetch.catchError((_) => null);
      }
      final file = await current;
      if (gen != _generation) return true;
      if (file == null) {
        // 合成失败：停掉可能在响的预取尾巴，整段交回调用方回退。
        await _player.stop();
        return false;
      }
      onChunkStart?.call(chunks[i].start, chunks[i].end);
      // 词级进度轮询：本片播放期间按位置估算当前词，播完即停。
      Timer? wordTimer;
      if (onWordRange != null) {
        (int, int)? lastWord;
        void report(Duration? elapsed, Duration? total) {
          if (gen != _generation) return;
          (int, int)? est;
          if ((elapsed ?? Duration.zero) <= Duration.zero) {
            // 片头位置是确定的：第一个词（与时长无关）。
            final spans = speechWordSpans(chunks[i].text);
            est = spans.isEmpty ? null : spans.first;
          } else {
            est = estimateWordRangeAt(chunks[i].text,
                elapsed: elapsed ?? Duration.zero, total: total);
          }
          if (est == null || est == lastWord) return;
          lastWord = est;
          onWordRange(chunks[i].start + est.$1, chunks[i].start + est.$2);
        }

        report(Duration.zero, null);
        wordTimer = Timer.periodic(const Duration(milliseconds: 120),
            (_) async {
          if (gen != _generation) return;
          final pos = await _player.position();
          final dur = await _player.duration();
          report(pos, dur);
        });
      }
      try {
        await _player.playFile(file.path);
      } catch (_) {
        wordTimer?.cancel();
        if (gen != _generation) return true;
        await _player.stop();
        return false;
      }
      wordTimer?.cancel();
      if (gen != _generation) return true;
    }
    return true;
  }

  /// 念单个词/短语（查词发音）：合成（多半命中缓存）后播完即返回。
  /// true = 已出声；false = 这条路走不通，调用方回退系统 TTS。
  Future<bool> speakWord(String word) async {
    if (!isConfigured) return false;
    final text = word.trim();
    if (text.isEmpty) return false;
    final gen = ++_generation;
    final file = await _ensureFile(
        SpeechChunk(text: text, start: 0, end: text.length));
    if (gen != _generation) return false;
    if (file == null) return false;
    try {
      await _player.playFile(file.path);
    } catch (_) {
      return false;
    }
    return gen == _generation;
  }

  /// 停掉 Deepgram 播放并作废进行中的会话。
  /// 代次自增是第一条语句、同步执行：调用方（如朗读页）常常先
  /// stop() 再立刻 speak()，自增若排在任何 await 之后，新会话会
  /// 被这次迟到的 stop 误杀。
  Future<void> stop() async {
    _generation++;
    await _player.stop();
  }

  /// 取一片的音频文件：缓存命中直接用；未命中才合成、落盘。
  /// 任何失败返回 null（由 speak 按「走不通」处理），不抛错。
  Future<File?> _ensureFile(SpeechChunk chunk) async {
    try {
      final dir = await _cacheDir();
      final file = File('${dir.path}/${deepgramCacheFileName(chunk.text)}');
      if (await file.exists() && await file.length() > 0) return file;
      final bytes = await _fetchAudio(chunk.text);
      if (bytes.isEmpty) return null;
      // 先写临时名再改名：写一半被杀的残文件不会被当成缓存命中。
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
      return file;
    } catch (_) {
      return null;
    }
  }

  Future<Directory> _cacheDir() {
    final existing = _cacheDirFuture;
    if (existing != null) return existing;
    final created = () async {
      Directory base;
      if (cacheDirOverride != null) {
        base = await cacheDirOverride!();
      } else {
        try {
          base = await getApplicationSupportDirectory();
        } catch (_) {
          base = await getApplicationDocumentsDirectory();
        }
      }
      final dir = Directory('${base.path}/deepgram_tts');
      await dir.create(recursive: true);
      return dir;
    }();
    _cacheDirFuture = created;
    return created;
  }

  /// 取一片的音频字节：中转（登录时）优先，失败落回直连 Deepgram；
  /// 两条路都不可用/失败时抛错，由 _ensureFile 按 null 处理。
  Future<List<int>> _fetchAudio(String text) async {
    final relay = relayFetch;
    if (relay != null) {
      try {
        final bytes = await relay(text);
        if (bytes.isNotEmpty) return bytes;
      } catch (_) {
        // 中转走不通（服务器/网络问题）：落回直连再试。
      }
    }
    if (sanitizeApiKey(keyProvider()).isEmpty) {
      throw const DeepgramTtsException('没有可用的合成通道');
    }
    final request = buildDeepgramRequest(apiKey: _apiKey, text: text);
    if (fetchOverride != null) {
      return fetchOverride!(request.url, request.headers, request.bodyBytes);
    }
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.postUrl(request.url);
      request.headers.forEach(req.headers.set);
      // 正文只以 UTF-8 字节发送（同 translation.dart 的教训）。
      req.add(request.bodyBytes);
      final resp = await req.close().timeout(const Duration(seconds: 60));
      final bytes = await resp.fold<List<int>>(<int>[], (acc, data) {
        acc.addAll(data);
        return acc;
      });
      if (resp.statusCode != 200) {
        throw const DeepgramTtsException('Deepgram 合成失败');
      }
      return bytes;
    } finally {
      client.close();
    }
  }
}

/// Deepgram 合成失败（状态码不对/响应为空）。细节不外泄给界面：
/// 调用方只知道「这条路走不通」，回退系统 TTS 即可。
class DeepgramTtsException implements Exception {
  final String message;
  const DeepgramTtsException(this.message);
  @override
  String toString() => message;
}

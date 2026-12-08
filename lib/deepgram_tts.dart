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
/// 安静回退系统 TTS——本文件只负责 Deepgram 这一路本身。
///
/// 设计要点：
/// - 声音固定 aura-2-thalia-en（本期不做声音选择，见任务书）。
/// - Deepgram REST 单次合成上限 2000 字符：文本先按句切分再打包
///   成片（[chunkTextForSpeech]：约 [deepgramTargetChunkChars]
///   字符一片、硬上限 [deepgramMaxChunkChars]），逐片合成、逐片
///   播放；当前片播放时预取下一片，段落内不留静默。合成粒度与
///   高亮计时在 M22 解耦：片是多句的（一口气读完，语调连贯），
///   片内的时间轴仍按句/词两级估算（[SpeechTimeline]），估算
///   误差照样在每个句界清零。
/// - 进入朗读页即整篇预缓存（[DeepgramTtsService.precacheTexts]，
///   M22）：按播放顺序把全篇分片逐片落盘，播到哪片都已在本地，
///   不再中途等网络；与播放共用同一份 sha1 缓存与在飞去重。
/// - 合成结果按 sha1(model + 文本) 落盘缓存（[deepgramCacheFileName]）：
///   同一段/同一个词第二次读直接播缓存，不重复请求、不重复扣费。
/// - Key 由调用方经 keyProvider 现读（设置页改完立刻生效），
///   绝不写死在代码里、绝不进日志。
/// - 播放器与网络都留了注入点（player / fetchOverride），单测用假件
///   验协议与状态机，不碰真实网络与平台插件。

/// 本期固定声音（Deepgram Aura 2 美音女声）。
const deepgramModel = 'aura-2-thalia-en';

/// 分片字符硬上限：Deepgram REST /v1/speak 的硬上限是 2000 字符，
/// 留 200 余量给标点/空白口径差异。
const deepgramMaxChunkChars = 1800;

/// 分片目标字符数（软上限，M22）：句子逐句打包，片长达到这个数
/// 就收片——500~800 字符约合 40~60 秒朗读，Aura 一口气读完语调
/// 连贯，又不至于长到片内估算漂移失控（漂移靠句级窗口兜底，
/// 见 [SpeechTimeline]）。单句比目标长时自己成片（仍受硬上限）。
const deepgramTargetChunkChars = 700;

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

/// 纯函数：把整段文本切成 ≤ [maxChars] 字符的分片（合成粒度）。
///
/// 先按句末标点（. ! ? …，含其后的收尾引号/括号）+ 空白切出句界，
/// 再逐句打包：往当前片里续句，直到片长达到 [targetChars] 就收片
/// （软上限：已经攒够长了就别再塞下一句，片与片之间留给播放器
/// 换气）；单句本身超过 [maxChars] 时在词界硬切。打包只在句界
/// 断开，分片 text 是原文的逐字子串（片间空白不重复计入任何
/// 一片），偏移可直接映射回原文。空白文本返回空列表。
///
/// M22 口径：一片 = 多句的自然朗读单元（目标约 700 字符）。
/// M20 的一句一片是为了让词级估算的漂移每句清零，但每句单独
/// 合成一遍，Aura 的语调在每个句界都重置，真机听感是逐句断裂
/// （主人原话「每一句都断也太难受了」）——漂移改由片内的两级
/// 时间轴（[SpeechTimeline]）在句界清零，合成粒度与高亮计时
/// 从此解耦。[targetChars] ≥ [maxChars] 时退化成纯按硬上限贪心。
List<SpeechChunk> chunkTextForSpeech(String text,
    {int maxChars = deepgramMaxChunkChars,
    int targetChars = deepgramTargetChunkChars}) {
  if (maxChars <= 0) {
    throw ArgumentError.value(maxChars, 'maxChars', 'must be positive');
  }
  if (targetChars <= 0) {
    throw ArgumentError.value(targetChars, 'targetChars', 'must be positive');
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
    } else if (curEnd - curStart >= targetChars || e - curStart > maxChars) {
      // 已攒到目标长度（软上限），或再续这句会冲破硬上限：收片，
      // 这句另起一片。只在句界断，语调在片内保持连贯。
      flush();
      curStart = s;
      curEnd = e;
    } else {
      curEnd = e; // 还没攒够，续上。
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

/// 纯函数：一个词尾标点带来的停顿当量（折成「假字符数」）。
///
/// 真人/Aura 朗读在标点处是真停的：句末停最久，逗号次之。
/// 纯按词长摊时长会把这些停顿摊没，估算的词界越读越偏
/// （M20 主人反馈「高亮有时候和声音不符」的一半成因）。
/// 收尾引号/括号是标点的「衣服」（如 "Stop." 的尾引号），
/// 先剥掉再看最后一个字符；缩写 U.S. 的点按句末算——它在
/// 朗读时本来也带一点停顿，可接受。
double speechPauseWeight(String word) {
  var w = word;
  while (w.isNotEmpty && '"\'”’）)」』】'.contains(w[w.length - 1])) {
    w = w.substring(0, w.length - 1);
  }
  if (w.isEmpty) return 0;
  final last = w[w.length - 1];
  if (last == '.' || last == '!' || last == '?' || last == '…') return 6;
  if (last == ',' || last == ';' || last == ':') return 3;
  if (last == '—' || last == '–') return 2;
  return 0;
}

/// 纯函数：文本里每个词的 (起, 止, 发音权重)。
/// 权重 = 词长 + 词间一拍 + 词尾停顿当量（见 [speechPauseWeight]）。
List<(int, int, double)> speechWordWeights(String text) {
  return [
    for (final (s, e) in speechWordSpans(text))
      (s, e, (e - s) + 1 + speechPauseWeight(text.substring(s, e))),
  ];
}

/// 一片文本的两级时间轴（M22）：片内先按句、再按词分配时长。
///
/// 没有逐词时间戳时的近似估算。旧做法（M18/M20）是在整片上按
/// 词权重一层摊时长，为了让漂移每句清零才把合成也切成一句
/// 一片——听感逐句断裂。两级分配把「清零」搬进估算本身：
/// 第一级按句权重（句内词权重之和，含句末停顿当量）把这片
/// 音频的真实总时长切成句窗口，第二级在句窗口内按词权重落词。
/// 于是估算误差无论在哪句出错，都被关在本句窗口里出不去，
/// 而合成可以放心地按多句打包（见 [chunkTextForSpeech]）。
///
/// 权重口径与 [speechWordWeights] 一致：词长 + 词间一拍 +
/// 词尾标点停顿当量。所有范围都是相对整片文本的字符偏移。
class SpeechTimeline {
  /// 句界跨度（相对整片文本），与 [sentenceSpansFor] 同口径。
  final List<(int, int)> sentenceSpans;

  /// 每句的词表：(起, 止, 权重)，偏移相对整片文本。
  final List<List<(int, int, double)>> sentenceWords;

  /// 每句的总权重（句内词权重之和）。
  final List<double> sentenceWeights;

  /// 整片总权重。
  final double totalWeight;

  SpeechTimeline._(
      this.sentenceSpans, this.sentenceWords, this.sentenceWeights)
      : totalWeight = sentenceWeights.fold(0.0, (a, b) => a + b);

  factory SpeechTimeline(String text) {
    final spans = _sentenceSpans(text);
    final words = <List<(int, int, double)>>[];
    final weights = <double>[];
    for (final (s, e) in spans) {
      final ws = [
        for (final (ws, we, ww) in speechWordWeights(text.substring(s, e)))
          (s + ws, s + we, ww),
      ];
      words.add(ws);
      weights.add(ws.fold(0.0, (a, w) => a + w.$3));
    }
    return SpeechTimeline._(spans, words, weights);
  }

  bool get isEmpty => sentenceWords.every((ws) => ws.isEmpty);

  /// 第一句与第一个词的范围（时长还没报出来时先点亮这两个，
  /// 与时长无关）；无词时返回 null。
  ((int, int), (int, int))? get first {
    for (var i = 0; i < sentenceWords.length; i++) {
      if (sentenceWords[i].isNotEmpty) {
        final w = sentenceWords[i].first;
        return ((w.$1, w.$2), sentenceSpans[i]);
      }
    }
    return null;
  }

  /// 按已播时长定位：返回 (正在读的词范围, 所在句范围)。
  ///
  /// [total] 是这片音频的真实总时长，比例天然把估算缩放对齐到
  /// 真实时长；[elapsed] 超过 [total] 时夹在末句末词，永远不会
  /// 跑出本片。无词或 [total] 不可用（<= 0）时返回 null
  /// （调用方降级为只亮分片/首词）。
  ((int, int), (int, int))? locate(Duration elapsed, Duration? total) {
    if (isEmpty) return null;
    if (total == null || total <= Duration.zero) return null;
    final frac = elapsed.inMicroseconds / total.inMicroseconds;
    if (frac <= 0) return first;
    if (frac >= 1) {
      for (var i = sentenceWords.length - 1; i >= 0; i--) {
        if (sentenceWords[i].isNotEmpty) {
          final w = sentenceWords[i].last;
          return ((w.$1, w.$2), sentenceSpans[i]);
        }
      }
      return null;
    }
    // 第一级：按句权重份额落句。
    final target = frac * totalWeight;
    var acc = 0.0;
    var si = sentenceWeights.length - 1;
    var sentenceStartWeight = totalWeight - sentenceWeights[si];
    for (var i = 0; i < sentenceWeights.length; i++) {
      if (target < acc + sentenceWeights[i]) {
        si = i;
        sentenceStartWeight = acc;
        break;
      }
      acc += sentenceWeights[i];
    }
    final words = sentenceWords[si];
    if (words.isEmpty) {
      // 落进一句无词的空窗（纯标点/空白句）：就近取后一句的首词，
      // 再没有就取前一句的末词——高亮不停在虚空里。
      for (var j = si + 1; j < sentenceWords.length; j++) {
        if (sentenceWords[j].isNotEmpty) {
          final w = sentenceWords[j].first;
          return ((w.$1, w.$2), sentenceSpans[j]);
        }
      }
      for (var j = si - 1; j >= 0; j--) {
        if (sentenceWords[j].isNotEmpty) {
          final w = sentenceWords[j].last;
          return ((w.$1, w.$2), sentenceSpans[j]);
        }
      }
      return null;
    }
    // 第二级：句窗口内按词权重落词。
    final localTarget = target - sentenceStartWeight;
    var wAcc = 0.0;
    for (final w in words) {
      wAcc += w.$3;
      if (localTarget < wAcc) return ((w.$1, w.$2), sentenceSpans[si]);
    }
    final last = words.last;
    return ((last.$1, last.$2), sentenceSpans[si]);
  }
}

/// 纯函数：按已播时长估算「正在读的词」（M18 两级高亮的深色级）。
///
/// M22 起走两级分配（[SpeechTimeline]：先落句窗、再落词），
/// 签名与旧口径不变：total 不可用（<= 0）或文本无词时返回
/// null（调用方降级为只亮分片）。
(int, int)? estimateWordRangeAt(
  String text, {
  required Duration elapsed,
  required Duration? total,
}) {
  return SpeechTimeline(text).locate(elapsed, total)?.$1;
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

  /// 播放位置事件流（M20）：播放器原生推送，比定时轮询
  /// position() 更及时且天然有序；词级进度跟踪订阅它，
  /// 事件间隙再按时间插值推进（见 _startWordTracking）。
  Stream<Duration> get positionStream;

  /// 总时长事件流（M20）：一片开口后总时长一确定就推一次。
  Stream<Duration> get durationStream;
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

  @override
  Stream<Duration> get positionStream => _player.onPositionChanged;

  @override
  Stream<Duration> get durationStream => _player.onDurationChanged;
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

  /// 分片硬上限（测试可调小以便造多片场景）。
  final int maxChunkChars;

  /// 分片目标长度（软上限，测试可调小以便造打包场景）。
  final int targetChunkChars;

  int _generation = 0;
  int _tmpSeq = 0;
  Future<Directory>? _cacheDirFuture;

  /// 预缓存代次（M22）：precacheTexts 每次调用 +1（新队列接管）、
  /// cancelPrecache/stop +1（作废队列）；队列在每片之间核对，
  /// 过期立刻收手。在飞的那一片允许写完落盘（下次就是缓存命中）。
  int _precacheGen = 0;

  /// 在飞合成去重（M22）：同一片同时被播放与预缓存盯上时共用
  /// 一个 Future，只发一次请求——预缓存不许和播放抢同一片的合成。
  final Map<String, Future<File?>> _inflightFiles = {};

  DeepgramTtsService({
    required this.keyProvider,
    this.fetchOverride,
    SpeechAudioPlayer? player,
    this.cacheDirOverride,
    this.maxChunkChars = deepgramMaxChunkChars,
    this.targetChunkChars = deepgramTargetChunkChars,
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
  /// 播过、回退会整段重读——分片约 700 字符一片、朗读页又是一段
  /// 一 utterance（段落多半一两片），这个代价实际基本不发生，
  /// 换来的是不截断。
  /// [onChunkStart] 在每片开口时回调该片在原文中的偏移范围。
  /// [onSentenceRange] 在播放进入新一句时回调该句的偏移范围，
  /// 供朗读页做句级（浅）高亮：合成片是多句的，句界由片内两级
  /// 时间轴估算给出（[SpeechTimeline]），不再与分片边界绑死。
  /// [onWordRange] 在播放中按已播时长估算回调「正在读的词」的
  /// 偏移范围（深高亮）；估算不可用（播放器报不出时长）时只报
  /// 每句的第一个词，朗读页靠句级浅高亮兜底。
  Future<bool> speak(
    String text, {
    void Function(int start, int end)? onChunkStart,
    void Function(int start, int end)? onSentenceRange,
    void Function(int start, int end)? onWordRange,
  }) async {
    if (!isConfigured) return false;
    // 多句打包成片（M22）：目标约 targetChunkChars 字符一片，
    // 硬上限 maxChunkChars；片内句/词时间轴见 SpeechTimeline。
    final chunks = chunkTextForSpeech(text,
        maxChars: maxChunkChars, targetChars: targetChunkChars);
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
      // 词/句级进度跟踪：本片播放期间按两级时间轴估算当前句与
      // 当前词，播完/出错立刻拆卸（迟到的回调靠其内部失效标志
      // 丢弃，不会把下一片的高亮拽回本片——M20 修复）。
      final stopTracking = (onWordRange == null && onSentenceRange == null)
          ? null
          : _startWordTracking(chunks[i], gen, onWordRange, onSentenceRange);
      try {
        await _player.playFile(file.path);
      } catch (_) {
        stopTracking?.call();
        if (gen != _generation) return true;
        await _player.stop();
        return false;
      }
      stopTracking?.call();
      if (gen != _generation) return true;
    }
    return true;
  }

  /// 一片播放期间的句/词级进度跟踪（M20 建、M22 改两级时间轴）：
  /// 位置走播放器的位置流（事件驱动、天然有序，取代旧版 120ms
  /// 轮询两个平台调用——轮询回调是 async 的，慢一拍返回时片已
  /// 播完，迟到的旧位置会把高亮/恢复点拽回上一片），事件间隙用
  /// 80ms 定时器按「上次位置 + 已流逝时间」插值，让深高亮平滑
  /// 推进而非台阶跳。定位走 [SpeechTimeline] 两级分配：先落句
  /// （句变了先报句范围，朗读页据此换浅高亮并把恢复点推进到
  /// 句首），再落词。片内单调纪律：句与词都只许向前，乱序/
  /// 迟到的旧位置直接丢弃。返回拆卸函数：取消定时器与订阅，
  /// 并让在飞回调全部失效。
  void Function() _startWordTracking(
    SpeechChunk chunk,
    int gen,
    void Function(int start, int end)? onWordRange,
    void Function(int start, int end)? onSentenceRange,
  ) {
    var active = true;
    final timeline = SpeechTimeline(chunk.text);
    Duration? knownTotal;
    var lastPos = Duration.zero;
    var lastPosAt = DateTime.now();
    (int, int)? lastWord;
    (int, int)? lastSentence;

    void report(((int, int), (int, int))? loc) {
      if (!active || gen != _generation || loc == null) return;
      final (word, sentence) = loc;
      final lw = lastWord;
      if (lw != null && word.$1 < lw.$1) return; // 只许向前
      if (sentence != lastSentence) {
        lastSentence = sentence;
        onSentenceRange?.call(
            chunk.start + sentence.$1, chunk.start + sentence.$2);
      }
      if (word == lw) return;
      lastWord = word;
      onWordRange?.call(chunk.start + word.$1, chunk.start + word.$2);
    }

    void tick() {
      if (!active || gen != _generation) return;
      var est = lastPos + DateTime.now().difference(lastPosAt);
      final total = knownTotal;
      if (total != null && est > total) est = total; // 不跑出本片
      if (est <= Duration.zero) {
        report(timeline.first);
        return;
      }
      report(timeline.locate(est, total));
    }

    // 片头先点亮第一句与第一个词（位置确定，与时长无关）。
    report(timeline.first);

    final posSub = _player.positionStream.listen((p) {
      lastPos = p;
      lastPosAt = DateTime.now();
      tick();
    });
    final durSub = _player.durationStream.listen((d) {
      if (d > Duration.zero) {
        knownTotal = d;
        tick();
      }
    });
    // 时长流可能迟到：开口时先问一次现成的；流里先到则以流为准。
    unawaited(_player.duration().then((d) {
      if (d != null && d > Duration.zero && knownTotal == null) {
        knownTotal = d;
        tick();
      }
    }).catchError((_) {}));
    final timer =
        Timer.periodic(const Duration(milliseconds: 80), (_) => tick());
    return () {
      active = false;
      timer.cancel();
      unawaited(posSub.cancel());
      unawaited(durSub.cancel());
    };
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
  /// 被这次迟到的 stop 误杀。预缓存队列一并作废（M22）：暂停/
  /// 退页都经这里，队列没理由在没人听的时候继续烧合成额度；
  /// 恢复播放时朗读页会重新踢一轮。
  Future<void> stop() async {
    _generation++;
    _precacheGen++;
    await _player.stop();
  }

  /// 后台预缓存（M22）：按顺序把 [texts]（通常是整篇文章从当前
  /// 位置起的剩余段落）的全部分片逐片备进本地缓存——进入朗读
  /// 页就整篇提前备好，播放途中不再等网络合成。分片口径与
  /// [speak] 完全一致、共用同一份 sha1 缓存，备好的文件正是
  /// 播放时会查的那些。顺序逐片 await，不与播放抢合成（同一片
  /// 的在飞合成会被 [_ensureFile] 去重共用）。
  ///
  /// 纪律：每次调用都作废上一轮队列（换文章/跳位置后旧队列
  /// 自动过期）；[stop]/[cancelPrecache] 作废当前队列。在飞的
  /// 一片允许写完落盘；失败的片只是没备上，播到时现取现合成，
  /// 绝不冒泡成用户可见的错误、更不触发整段回退。
  void precacheTexts(List<String> texts) {
    final gen = ++_precacheGen;
    unawaited(_runPrecache(gen, texts));
  }

  /// 作废当前预缓存队列（在飞的一片仍会写完落盘）。
  void cancelPrecache() {
    _precacheGen++;
  }

  Future<void> _runPrecache(int gen, List<String> texts) async {
    if (!isConfigured) return;
    for (final text in texts) {
      final chunks = chunkTextForSpeech(text,
          maxChars: maxChunkChars, targetChars: targetChunkChars);
      for (final chunk in chunks) {
        if (gen != _precacheGen) return;
        await _ensureFile(chunk);
        if (gen != _precacheGen) return;
      }
    }
  }

  /// 取一片的音频文件：缓存命中直接用；未命中才合成、落盘。
  /// 任何失败返回 null（由 speak 按「走不通」处理），不抛错。
  /// 同一片的并发请求（播放 + 预缓存）共用一个在飞 Future。
  Future<File?> _ensureFile(SpeechChunk chunk) {
    final name = deepgramCacheFileName(chunk.text);
    final existing = _inflightFiles[name];
    if (existing != null) return existing;
    final future = _ensureFileInner(chunk);
    _inflightFiles[name] = future;
    unawaited(future.whenComplete(() {
      if (identical(_inflightFiles[name], future)) {
        _inflightFiles.remove(name);
      }
    }));
    return future;
  }

  Future<File?> _ensureFileInner(SpeechChunk chunk) async {
    try {
      final dir = await _cacheDir();
      final file = File('${dir.path}/${deepgramCacheFileName(chunk.text)}');
      if (await file.exists() && await file.length() > 0) return file;
      final bytes = await _fetchAudio(chunk.text);
      if (bytes.isEmpty) return null;
      // 先写临时名再改名：写一半被杀的残文件不会被当成缓存命中。
      // 临时名带自增序号：旧会话的在飞预取与新会话可能同时给同一
      // 片写缓存，同名临时文件会互相踩（改名失败 → 整片误判失败
      // → 整段回退重读，M20 修复）。
      final tmp = File('${file.path}.tmp${++_tmpSeq}');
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

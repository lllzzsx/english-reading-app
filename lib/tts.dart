import 'package:flutter/services.dart';

import 'deepgram_tts.dart';

/// 文章朗读：走平台通道调 Android 系统 TTS（原生侧在 MainActivity 里
/// 用 android.speech.tts.TextToSpeech 实现，通道名 reading_app/tts）。
///
/// 协议：
/// - Flutter -> 原生：'isAvailable' -> bool（引擎可用且英文语音就绪）
///                    'speak' {id, text} -> bool（是否成功开口）
///                    'speakWord' {text, locale} -> bool（M6：单个词发音
///                      兜底，locale = 'en-US' 美音 / 'en-GB' 英音）
///                    'stop' -> null
///                    'diagnose' -> Map（M5 阶段 C：引擎/英文语音诊断）
///                    'installVoiceData' -> bool（拉起系统语音数据安装页）
///                    'playUrl' {url} -> bool（M5 阶段 D：播在线发音音频）
///                    'stopAudio' -> null（停 playUrl 的播放）
/// - 原生 -> Flutter：'onUtteranceDone' {id}（一段读完，界面据此推进下一段）
///                    'onRangeStart' {id, start, end}（M10：朗读进行到
///                      [start, end) 字符范围，词级高亮用；引擎不发
///                      范围事件时永远等不到，界面降级为段落级进度）
///
/// M10 朗读模式新增的 Flutter -> 原生方法：
/// - 'setRate' {rate} -> bool（语速 0.5–2.0，setSpeechRate）
/// - 'setPitch' {pitch} -> bool（音调 0.5–2.0，setPitch，M10b）
/// - 'listVoices' -> List<{name, locale}>（引擎可用的英文声音）
/// - 'setVoice' {name} -> bool（按声音名切换；找不到返回 false）
/// - 'speak' 可带 {rate, pitch, voice}：开口前先在原生侧应用语速/
///   音调/声音（setLanguage 会把声音重置为该语言的默认声音，所以
///   顺序是先语言后声音，每次开口都重应用一遍，无状态、最稳）。
///
/// Android 的 TTS 没有真暂停：暂停 = stop，恢复 = 从当前段重读，本类不假装有暂停。
/// 本机沙箱打不了 APK，这一层在本机只能用注入假通道单测协议，
/// 原生侧与真机行为等 M4 装机验（见 M3d 报告）。
class TtsService {
  static const channelName = 'reading_app/tts';

  /// Deepgram 高音质引擎的全局注入点（M17）：AppState 构造时挂上
  /// （见 state.dart），Key 现读 AppState 的当前值，设置页改完
  /// 立刻生效。做成静态是因为 TtsService 在朗读页/词卡/详情页里
  /// 都是随手 new 的、没有统一注入通道（同 CoverImageLoader
  /// .onResult 的先例）。没挂上或没填 Key 时，本类的所有朗读
  /// 与发音照旧走系统 TTS，一行行为都不变。
  ///
  /// 路由口径（speak / speakWord 共用）：Deepgram 启用时先走
  /// Deepgram（合成 mp3 本地播放，见 deepgram_tts.dart）；这条路
  /// 任何一步失败（断网/接口报错）都安静回退到下面的系统 TTS，
  /// 界面无感知。语速/音调/声音是系统引擎的概念，Deepgram 模式
  /// 下不生效（本期声音固定 aura-2-thalia-en，见 deepgram_tts.dart）。
  static DeepgramTtsService? deepgram;

  final MethodChannel _channel;

  /// stop 代次（M20）：stop() 的第一条语句就同步自增。Deepgram 路
  /// 被 stop 打断时 dg.speak 以「接管成立」返回 true，若 [speak]
  /// 照常补发 onUtteranceDone，朗读页会误判这段读完、自动跳到
  /// 下一段接着播——暂停变跳段（真机事故）。speak 开口前记下
  /// 代次，返回后代次变了就不发 done。
  int _stopGen = 0;

  /// 测试注入点：替换通道调用实现（方法名, 参数）-> 返回值。
  final Future<dynamic> Function(String method, dynamic args)? invokeOverride;

  /// 一段朗读结束的回调（界面层设置，用来逐段推进）。
  void Function(String utteranceId)? onUtteranceDone;

  /// 朗读词级进度回调（M10）：(utterance id, 字符起始, 字符结束)，
  /// 偏移相对本次朗读的文本。引擎/系统不发范围事件时不会被调用，
  /// 界面据此降级（见 listen_page.dart）。
  void Function(String utteranceId, int start, int end)? onRangeStart;

  /// 朗读分段进度回调（M18）：Deepgram 路在每进入新一句时回调
  /// 该句的字符范围，朗读页据此画「浅高亮一句」；词级深高亮仍走
  /// [onRangeStart]（Deepgram 路由播放时长估算，见
  /// deepgram_tts.dart 的 SpeechTimeline）。M22 起合成片是多句的，
  /// 句界由片内两级时间轴估算给出，不再等同于分片边界。
  /// 系统 TTS 不发分段事件（它一段就是一整段朗读，当前句由
  /// 朗读页按词范围自行推导）。
  void Function(String utteranceId, int start, int end)? onSegmentStart;

  TtsService({MethodChannel? channel, this.invokeOverride})
      : _channel = channel ?? const MethodChannel(channelName) {
    if (invokeOverride == null) {
      _channel.setMethodCallHandler((call) async {
        final args = call.arguments;
        if (call.method == 'onUtteranceDone') {
          if (args is Map) onUtteranceDone?.call('${args['id'] ?? ''}');
        } else if (call.method == 'onRangeStart') {
          if (args is Map) {
            onRangeStart?.call(
              '${args['id'] ?? ''}',
              (args['start'] as num?)?.toInt() ?? 0,
              (args['end'] as num?)?.toInt() ?? 0,
            );
          }
        }
        return null;
      });
    }
  }

  Future<dynamic> _invoke(String method, [dynamic args]) {
    if (invokeOverride != null) return invokeOverride!(method, args);
    return _channel.invokeMethod(method, args);
  }

  /// 朗读是否可用：Deepgram 已启用（填了 Key）时直接算可用——
  /// 它不依赖系统引擎，朗读页不能因为系统引擎缺失就把高音质
  /// 朗读也拦下来。没启用时仍查原生引擎（原口径）。
  /// 通道不存在（非 Android 环境）也归为不可用，不抛错。
  Future<bool> isAvailable() async {
    final dg = deepgram;
    if (dg != null && dg.isConfigured) return true;
    try {
      final r = await _invoke('isAvailable');
      return r == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 朗读一段文本。[id] 是这段的唯一标识，读完时经 onUtteranceDone 回传。
  /// 成功开口返回 true；引擎不可用抛 [TtsUnavailable]，界面给友好提示。
  /// [rate] / [pitch] / [voiceName] 给了就在开口前应用（M10 朗读模式
  /// 的语速/音调/声音）；不给就沿用引擎当前设置（阅读页旧朗读、
  /// 查词发音都不受影响）。
  Future<bool> speak(String id, String text,
      {double? rate, double? pitch, String? voiceName}) async {
    // Deepgram 优先（M17；M18 起含中转路）：句范围经
    // onSegmentStart 回传（浅高亮一句，M22 起由片内两级时间轴
    // 按句估算，不再是分片范围）、片内词范围经 onRangeStart
    // 回传（深高亮当前词，时长估算）；全程播完后照常发
    // onUtteranceDone，朗读页的推进逻辑无感知。被 stop 打断时
    // dg.speak 也返回 true（接管成立），迟到的 done 事件由朗读页
    // 按 id/在播状态自行丢弃（原有纪律）。
    final dg = deepgram;
    if (dg != null && dg.isConfigured) {
      final stopGenAtStart = _stopGen;
      final ok = await dg.speak(
        text,
        onSentenceRange: (start, end) => onSegmentStart?.call(id, start, end),
        onWordRange: (start, end) => onRangeStart?.call(id, start, end),
      );
      if (ok) {
        // 被 stop 打断的会话不许补发 done（见 _stopGen 的说明）；
        // 自然读完的照常发，朗读页据此推进。
        if (_stopGen == stopGenAtStart) onUtteranceDone?.call(id);
        return true;
      }
      // Deepgram 路失败：dg 内部已停播，安静落到系统 TTS 重读整段。
    }
    try {
      final r = await _invoke('speak', {
        'id': id,
        'text': text,
        if (rate != null) 'rate': rate,
        if (pitch != null) 'pitch': pitch,
        if (voiceName != null && voiceName.isNotEmpty) 'voice': voiceName,
      });
      return r == true;
    } on MissingPluginException {
      throw TtsUnavailable();
    } on PlatformException catch (e) {
      throw TtsUnavailable(e.message);
    }
  }

  /// 整篇预缓存（M22）：把 [texts]（整篇文章从当前位置起的剩余
  /// 段落）交给 Deepgram 路在后台按顺序提前合成落盘，进朗读页
  /// 就开备，播放途中不再等网络。系统 TTS 没有合成缓存这回事、
  /// Deepgram 未启用时静默无操作。暂停/停播经 [stop] 自动作废
  /// 队列（DeepgramTtsService.stop 的代次纪律），恢复播放时由
  /// 朗读页重新踢一轮。
  void precacheTexts(List<String> texts) {
    final dg = deepgram;
    if (dg == null || !dg.isConfigured) return;
    dg.precacheTexts(texts);
  }

  /// 设语速（0.5–2.0）。引擎/通道不可用时静默失败返回 false。
  Future<bool> setRate(double rate) async {
    try {
      final r = await _invoke('setRate', {'rate': rate.clamp(0.5, 2.0)});
      return r == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 设音调（0.5–2.0，M10b）。与 [setRate] 同口径：不可用静默 false。
  Future<bool> setPitch(double pitch) async {
    try {
      final r = await _invoke('setPitch', {'pitch': pitch.clamp(0.5, 2.0)});
      return r == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 枚举引擎可用的英文声音（M10）。没有/通道缺失返回空列表，
  /// 界面据此隐藏声音选择（不假装有多个声音可选）。
  Future<List<TtsVoice>> listVoices() async {
    try {
      final r = await _invoke('listVoices');
      if (r is! List) return const [];
      final out = <TtsVoice>[];
      final seenNames = <String>{};
      for (final item in r) {
        if (item is Map) {
          final name = '${item['name'] ?? ''}';
          // 同名声音只留第一条：个别引擎会把同一 Voice 重复上报，
          // 下拉里出现两个一模一样的选项只会让人困惑。
          if (name.isNotEmpty && seenNames.add(name)) {
            out.add(TtsVoice(name: name, locale: '${item['locale'] ?? ''}'));
          }
        }
      }
      return out;
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  /// 按声音名切换声音；引擎里没这个声音返回 false。
  Future<bool> setVoice(String name) async {
    try {
      final r = await _invoke('setVoice', {'name': name});
      return r == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> stop() async {
    // 代次自增必须同步发生在任何 await 之前（同 DeepgramTtsService
    // .stop 的纪律）：迟到的 done 判断靠它区分「读完」与「被停」。
    _stopGen++;
    // Deepgram 与系统 TTS 一起停：只停一边，另一边还出声就是事故。
    final dg = deepgram;
    if (dg != null) {
      try {
        await dg.stop();
      } catch (_) {
        // 停不下来也不打扰用户（同下）。
      }
    }
    try {
      await _invoke('stop');
    } catch (_) {
      // 停不下来也不打扰用户（页面都关了还报什么错）。
    }
  }

  /// 用系统 TTS 念一个单词（M6：查词发音的离线兜底）。
  /// [american] = true 念美音（en-US），false 念英音（en-GB）；
  /// 原生侧在所求口音没装语音数据时会退到另一种英语口音。
  /// 引擎不可用/通道缺失返回 false，不抛错（调用方决定提示文案）。
  Future<bool> speakWord(String word, {required bool american}) async {
    // Deepgram 优先（M17）：声音固定 aura-2-thalia-en（美音），
    // 所以英音（en-GB）请求在 Deepgram 模式下也出这个声音——
    // 本期取舍（声音不做选择），失败仍回退下面的系统 TTS 按
    // 所求口音念。单词合成有缓存，重复点词第二次起零请求。
    final dg = deepgram;
    if (dg != null && dg.isConfigured) {
      final ok = await dg.speakWord(word);
      if (ok) return true;
    }
    try {
      final r = await _invoke('speakWord', {
        'text': word,
        'locale': american ? 'en-US' : 'en-GB',
      });
      return r == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// TTS 诊断（M5 阶段 C）：区分没引擎/缺英文语音/就绪，给设置页
  /// 显示真实状态与对应指引。通道缺失时返回全 false 的空诊断。
  Future<TtsDiagnosis> diagnose() async {
    try {
      final r = await _invoke('diagnose');
      return TtsDiagnosis.fromMap(r is Map ? r : null);
    } on MissingPluginException {
      return const TtsDiagnosis();
    } on PlatformException {
      return const TtsDiagnosis();
    }
  }

  /// 拉起系统 TTS 语音数据安装页（装英文语音包）。成功拉起返回 true。
  Future<bool> installVoiceData() async {
    try {
      final r = await _invoke('installVoiceData');
      return r == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 播一段在线发音音频（M5 阶段 D：有道词典发音 URL）。
  /// 返回 true = 原生侧已接单开始加载（异步起播）；通道缺失/失败 false。
  Future<bool> playUrl(String url) async {
    try {
      final r = await _invoke('playUrl', {'url': url});
      return r == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 停 playUrl 播的在线音频。
  Future<void> stopAudio() async {
    try {
      await _invoke('stopAudio');
    } catch (_) {
      // 同 stop()：停不下来不打扰用户。
    }
  }
}

/// 一个可选的 TTS 声音（M10）：原生侧 Voice 的名字 + 语言标签
/// （如 en-US / en-GB）。名字在引擎内唯一，切换时按名找。
class TtsVoice {
  final String name;
  final String locale;

  const TtsVoice({required this.name, this.locale = ''});

  @override
  bool operator ==(Object other) =>
      other is TtsVoice && other.name == name && other.locale == locale;

  @override
  int get hashCode => Object.hash(name, locale);

  @override
  String toString() => 'TtsVoice($name, $locale)';
}

/// TTS 诊断快照（原生 diagnose 的 Dart 侧结构）。字段全容忍读：
/// 老版本原生（没有 diagnose 方法）或坏数据一律退回「什么都没有」。
class TtsDiagnosis {
  /// 装了 TTS 引擎吗。
  final bool enginePresent;

  /// 默认引擎的可读名（原生侧能解析出应用标签时是标签，如
  /// 「Google 语音识别和语音合成」，否则退回包名），没有则空串。
  final String engineName;

  /// 已装引擎个数。
  final int engineCount;

  /// 英文（美音或英音）语音可用吗。
  final bool englishAvailable;

  /// 英文语音数据缺失（引擎在、数据没下）吗。
  final bool englishMissingData;

  /// 引擎初始化成功且英文就绪（= isAvailable 的口径）。
  final bool ready;

  /// 引擎明明装了，但 App 这次没能绑上它（绑定失败/超时）。
  /// 与「没装引擎」是两回事，指引文案也不同，别混为一谈。
  final bool bindFailed;

  const TtsDiagnosis({
    this.enginePresent = false,
    this.engineName = '',
    this.engineCount = 0,
    this.englishAvailable = false,
    this.englishMissingData = false,
    this.ready = false,
    this.bindFailed = false,
  });

  factory TtsDiagnosis.fromMap(Map<dynamic, dynamic>? map) {
    if (map == null) return const TtsDiagnosis();
    final rawCount = map['engineCount'];
    return TtsDiagnosis(
      enginePresent: map['enginePresent'] == true,
      engineName: '${map['engineName'] ?? ''}',
      engineCount: rawCount is num ? rawCount.toInt() : 0,
      englishAvailable: map['englishAvailable'] == true,
      englishMissingData: map['englishMissingData'] == true,
      ready: map['ready'] == true,
      bindFailed: map['bindFailed'] == true,
    );
  }

  /// 一句人话总结（设置页展示）。
  String get summary {
    if (!enginePresent) return '未检测到朗读引擎';
    final name = engineName.isEmpty ? '系统朗读引擎' : engineName;
    if (englishAvailable) return '$name（英文可用）';
    if (bindFailed) return '$name（引擎已装，但 App 暂时连不上它）';
    if (englishMissingData) return '$name（英文语音数据缺失）';
    return '$name（英文不可用）';
  }
}

/// TTS 不可用（无引擎/初始化失败/通道缺失）。界面统一提示一句人话。
class TtsUnavailable implements Exception {
  final String? detail;
  TtsUnavailable([this.detail]);
  String get message => '系统朗读不可用（可能没装 TTS 引擎或英文语音），先看文字版吧';
  @override
  String toString() => message;
}

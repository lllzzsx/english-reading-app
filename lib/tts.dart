import 'package:flutter/services.dart';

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
///
/// Android 的 TTS 没有真暂停：暂停 = stop，恢复 = 从当前段重读，本类不假装有暂停。
/// 本机沙箱打不了 APK，这一层在本机只能用注入假通道单测协议，
/// 原生侧与真机行为等 M4 装机验（见 M3d 报告）。
class TtsService {
  static const channelName = 'reading_app/tts';

  final MethodChannel _channel;

  /// 测试注入点：替换通道调用实现（方法名, 参数）-> 返回值。
  final Future<dynamic> Function(String method, dynamic args)? invokeOverride;

  /// 一段朗读结束的回调（界面层设置，用来逐段推进）。
  void Function(String utteranceId)? onUtteranceDone;

  TtsService({MethodChannel? channel, this.invokeOverride})
      : _channel = channel ?? const MethodChannel(channelName) {
    if (invokeOverride == null) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onUtteranceDone') {
          final args = call.arguments;
          if (args is Map) onUtteranceDone?.call('${args['id'] ?? ''}');
        }
        return null;
      });
    }
  }

  Future<dynamic> _invoke(String method, [dynamic args]) {
    if (invokeOverride != null) return invokeOverride!(method, args);
    return _channel.invokeMethod(method, args);
  }

  /// 系统 TTS 是否可用（没装引擎/初始化失败/英文语音缺失都算不可用）。
  /// 通道不存在（非 Android 环境）也归为不可用，不抛错。
  Future<bool> isAvailable() async {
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
  Future<bool> speak(String id, String text) async {
    try {
      final r = await _invoke('speak', {'id': id, 'text': text});
      return r == true;
    } on MissingPluginException {
      throw TtsUnavailable();
    } on PlatformException catch (e) {
      throw TtsUnavailable(e.message);
    }
  }

  Future<void> stop() async {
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

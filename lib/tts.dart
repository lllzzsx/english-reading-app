import 'package:flutter/services.dart';

/// 文章朗读：走平台通道调 Android 系统 TTS（原生侧在 MainActivity 里
/// 用 android.speech.tts.TextToSpeech 实现，通道名 reading_app/tts）。
///
/// 协议：
/// - Flutter -> 原生：'isAvailable' -> bool（引擎可用且英文语音就绪）
///                    'speak' {id, text} -> bool（是否成功开口）
///                    'stop' -> null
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
}

/// TTS 不可用（无引擎/初始化失败/通道缺失）。界面统一提示一句人话。
class TtsUnavailable implements Exception {
  final String? detail;
  TtsUnavailable([this.detail]);
  String get message => '系统朗读不可用（可能没装 TTS 引擎或英文语音），先看文字版吧';
  @override
  String toString() => message;
}

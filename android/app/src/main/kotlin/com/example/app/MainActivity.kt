package com.example.app

import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

/// 阅读 App 主 Activity。除 Flutter 默认行为外，只多挂一个平台通道
/// reading_app/tts，把 Dart 侧的朗读请求转给 Android 系统 TTS
/// （android.speech.tts.TextToSpeech），零第三方依赖。
///
/// 协议（与 lib/tts.dart 对齐）：
/// - Dart -> 原生：isAvailable -> Boolean（引擎初始化成功且英文语音可用）
///                 speak {id, text} -> Boolean（是否成功开口）
///                 stop -> null
/// - 原生 -> Dart：onUtteranceDone {id}（一段读完/出错，Dart 侧据此推进下一段）
///
/// 系统没装 TTS 引擎或初始化失败时 isAvailable 返回 false，
/// Dart 侧给友好提示，不崩溃。Android TTS 没有真暂停，暂停由 Dart 侧
/// 用 stop + 记住段号实现（恢复时从当前段重读）。
class MainActivity : FlutterActivity() {
    private val channelName = "reading_app/tts"
    private var channel: MethodChannel? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        channel = ch

        tts = TextToSpeech(this) { status ->
            if (status == TextToSpeech.SUCCESS) {
                val r = tts?.setLanguage(Locale.US)
                ttsReady = r != TextToSpeech.LANG_MISSING_DATA &&
                    r != TextToSpeech.LANG_NOT_SUPPORTED
                tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                    override fun onStart(utteranceId: String?) {}

                    override fun onDone(utteranceId: String?) {
                        notifyDone(utteranceId)
                    }

                    @Deprecated("Deprecated in Java")
                    override fun onError(utteranceId: String?) {
                        // 出错也当作「这段结束」，让 Dart 侧能推进/收尾，不卡死。
                        notifyDone(utteranceId)
                    }
                })
            } else {
                ttsReady = false
            }
        }

        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "isAvailable" -> result.success(ttsReady)
                "speak" -> {
                    val text = call.argument<String>("text") ?: ""
                    val id = call.argument<String>("id") ?: ""
                    if (!ttsReady || text.isEmpty()) {
                        result.success(false)
                    } else {
                        val params = Bundle()
                        params.putString(TextToSpeech.Engine.KEY_PARAM_UTTERANCE_ID, id)
                        val rc = tts?.speak(text, TextToSpeech.QUEUE_FLUSH, params, id)
                        result.success(rc == TextToSpeech.SUCCESS)
                    }
                }
                "stop" -> {
                    tts?.stop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun notifyDone(utteranceId: String?) {
        runOnUiThread {
            channel?.invokeMethod("onUtteranceDone", mapOf("id" to (utteranceId ?: "")))
        }
    }

    override fun onDestroy() {
        tts?.stop()
        tts?.shutdown()
        super.onDestroy()
    }
}

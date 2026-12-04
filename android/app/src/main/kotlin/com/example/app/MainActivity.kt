package com.example.app

import android.content.Intent
import android.media.MediaPlayer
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
///                 diagnose -> Map（M5 阶段 C：引擎/英文语音诊断快照）
///                 installVoiceData -> Boolean（M5 阶段 C：拉起系统
///                     TTS 语音数据安装页）
///                 playUrl {url} -> Boolean（M5 阶段 D：MediaPlayer 播
///                     在线发音音频，如有道词典发音）
///                 stopAudio -> null（M5 阶段 D：停 playUrl 的播放）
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
    private var mediaPlayer: MediaPlayer? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        channel = ch

        tts = TextToSpeech(this) { status ->
            if (status == TextToSpeech.SUCCESS) {
                // 英文就绪判定（M5 阶段 C 放宽）：美音或英音任一可用即就绪，
                // 只有美音装了数据、英音没装时不再误判不可用。
                fun langOk(r: Int?): Boolean =
                    r != null && r != TextToSpeech.LANG_MISSING_DATA &&
                        r != TextToSpeech.LANG_NOT_SUPPORTED
                var ok = langOk(tts?.setLanguage(Locale.US))
                if (!ok) {
                    ok = langOk(tts?.setLanguage(Locale.UK))
                }
                ttsReady = ok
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
                "diagnose" -> result.success(buildDiagnosis())
                "installVoiceData" -> {
                    // 拉起系统 TTS 语音数据安装页（用户在那里装英文语音包）。
                    try {
                        val intent = Intent(TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA)
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "playUrl" -> {
                    val url = call.argument<String>("url") ?: ""
                    if (url.isEmpty()) {
                        result.success(false)
                    } else {
                        playUrl(url, result)
                    }
                }
                "stopAudio" -> {
                    releasePlayer()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /// TTS 诊断快照（M5 阶段 C）：区分「没装引擎 / 装了引擎但英文语音
    /// 数据缺失 / 一切就绪」三种情况，Dart 侧据此给对应人话指引。
    /// isLanguageAvailable 返回值：>=0 可用，LANG_MISSING_DATA(-1) 缺数据，
    /// LANG_NOT_SUPPORTED(-2) 不支持。
    private fun buildDiagnosis(): Map<String, Any> {
        val engine = tts
        if (engine == null) {
            return mapOf(
                "enginePresent" to false,
                "engineName" to "",
                "engineCount" to 0,
                "englishAvailable" to false,
                "englishMissingData" to false,
                "ready" to false,
            )
        }
        val engines = engine.engines
        val us = engine.isLanguageAvailable(Locale.US)
        val uk = engine.isLanguageAvailable(Locale.UK)
        return mapOf(
            "enginePresent" to engines.isNotEmpty(),
            "engineName" to (engine.defaultEngine ?: ""),
            "engineCount" to engines.size,
            "englishAvailable" to (us >= 0 || uk >= 0),
            "englishMissingData" to
                (us == TextToSpeech.LANG_MISSING_DATA ||
                    uk == TextToSpeech.LANG_MISSING_DATA),
            "ready" to ttsReady,
        )
    }

    /// 在线音频播放（M5 阶段 D）：MediaPlayer 异步准备，准备好即播；
    /// 播完/出错自动释放。新一次播放先释放上一个实例。
    private fun playUrl(url: String, result: MethodChannel.Result) {
        releasePlayer()
        try {
            val player = MediaPlayer()
            mediaPlayer = player
            player.setDataSource(url)
            player.setOnPreparedListener { it.start() }
            player.setOnCompletionListener { releasePlayer() }
            player.setOnErrorListener { _, _, _ ->
                releasePlayer()
                true
            }
            player.prepareAsync()
            result.success(true)
        } catch (e: Exception) {
            releasePlayer()
            result.success(false)
        }
    }

    private fun releasePlayer() {
        try {
            mediaPlayer?.stop()
        } catch (e: Exception) {
            // 未进入播放状态时 stop 会抛 IllegalStateException，忽略即可。
        }
        mediaPlayer?.release()
        mediaPlayer = null
    }

    private fun notifyDone(utteranceId: String?) {
        runOnUiThread {
            channel?.invokeMethod("onUtteranceDone", mapOf("id" to (utteranceId ?: "")))
        }
    }

    override fun onDestroy() {
        releasePlayer()
        tts?.stop()
        tts?.shutdown()
        super.onDestroy()
    }
}

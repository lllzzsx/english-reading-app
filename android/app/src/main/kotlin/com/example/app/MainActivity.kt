package com.example.app

import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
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
///                 speakWord {text, locale} -> Boolean（M6：查词发音兜底，
///                     按 'en-US'/'en-GB' 口音念单个词，口音缺数据时互退）
///                 stop -> null
///                 diagnose -> Map（M5 阶段 C 诊断；M5 修复后改为实例无关
///                     的枚举 + 新绑默认引擎的探针实例异步回填，见
///                     handleDiagnose）
///                 installVoiceData -> Boolean（拉起系统 TTS 语音数据安装页）
///                 playUrl {url} -> Boolean（M5 阶段 D：MediaPlayer 播
///                     在线发音音频，如有道词典发音）
///                 stopAudio -> null（停 playUrl 的播放）
/// - 原生 -> Dart：onUtteranceDone {id}（一段读完/出错，Dart 侧据此推进下一段）
///
/// 引擎绑定原则（M5 真机 bug 修复）：不在启动时把唯一实例钉死在当时的
/// 默认引擎上。枚举引擎走 PackageManager（不依赖任何已绑实例），默认
/// 引擎包名读 Settings.Secure；朗读实例记录自己绑定的包名，默认引擎
/// 变了就关掉重绑——用户在系统设置里换引擎后不用重启 App。
/// 系统没装 TTS 引擎或初始化失败时 isAvailable 返回 false，
/// Dart 侧给友好提示，不崩溃。Android TTS 没有真暂停，暂停由 Dart 侧
/// 用 stop + 记住段号实现（恢复时从当前段重读）。
class MainActivity : FlutterActivity() {
    private val channelName = "reading_app/tts"
    private var channel: MethodChannel? = null

    /// 朗读专用实例与它绑定的引擎包名。包名对不上当前系统默认引擎时，
    /// 先重绑再开口（ensureSpeakEngine）。
    private var tts: TextToSpeech? = null
    private var ttsEnginePkg: String? = null
    private var ttsReady = false

    private var mediaPlayer: MediaPlayer? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        channel = ch

        createSpeakEngine(defaultEnginePackage())

        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "isAvailable" -> {
                    ensureSpeakEngine()
                    result.success(ttsReady)
                }
                "speak" -> {
                    val text = call.argument<String>("text") ?: ""
                    val id = call.argument<String>("id") ?: ""
                    // 开口前先对齐引擎：默认引擎被用户换过就先重绑。
                    // 刚重绑的实例还没 init 完，ttsReady=false，本次返回
                    // false，Dart 侧重试/下一次开口即正常。
                    ensureSpeakEngine()
                    if (!ttsReady || text.isEmpty()) {
                        result.success(false)
                    } else {
                        // 文章朗读固定美音优先：speakWord 可能刚把共享
                        // 实例的语言切到英音，开口前先拨回来。
                        fun langOk(r: Int?): Boolean =
                            r != null && r != TextToSpeech.LANG_MISSING_DATA &&
                                r != TextToSpeech.LANG_NOT_SUPPORTED
                        if (!langOk(tts?.setLanguage(Locale.US))) {
                            tts?.setLanguage(Locale.UK)
                        }
                        // M10：朗读模式可带语速/声音名。顺序必须是
                        // 先语言后声音——setLanguage 会把声音重置成
                        // 该语言的默认声音，先设的声音会被冲掉。
                        // 语速/音调（M10b）在语言之后、声音之前应用。
                        // 每次开口都重应用，无状态、换段不丢设置。
                        val rate = call.argument<Double>("rate")
                        if (rate != null) {
                            tts?.setSpeechRate(rate.toFloat().coerceIn(0.5f, 2.0f))
                        }
                        val pitch = call.argument<Double>("pitch")
                        if (pitch != null) {
                            tts?.setPitch(pitch.toFloat().coerceIn(0.5f, 2.0f))
                        }
                        val voiceName = call.argument<String>("voice")
                        if (!voiceName.isNullOrEmpty()) {
                            applyVoiceByName(voiceName)
                        }
                        val params = Bundle()
                        params.putString(TextToSpeech.Engine.KEY_PARAM_UTTERANCE_ID, id)
                        val rc = tts?.speak(text, TextToSpeech.QUEUE_FLUSH, params, id)
                        result.success(rc == TextToSpeech.SUCCESS)
                    }
                }
                "setRate" -> {
                    // M10：只设语速（朗读模式滑杆实时调速时用；
                    // speak 带 rate 参数时也会应用，两条路一致）。
                    val rate = call.argument<Double>("rate") ?: 1.0
                    ensureSpeakEngine()
                    val rc = tts?.setSpeechRate(rate.toFloat().coerceIn(0.5f, 2.0f))
                    result.success(rc == TextToSpeech.SUCCESS)
                }
                "setPitch" -> {
                    // M10b：只设音调（与 setRate 同构；speak 带 pitch
                    // 参数时也会应用）。注意 setSpeechRate/setPitch 是
                    // 实例级设置，引擎被 ensureSpeakEngine 重绑后要靠
                    // speak 时随参重应用兜底，Dart 侧每次开口都带参。
                    val pitch = call.argument<Double>("pitch") ?: 1.0
                    ensureSpeakEngine()
                    val rc = tts?.setPitch(pitch.toFloat().coerceIn(0.5f, 2.0f))
                    result.success(rc == TextToSpeech.SUCCESS)
                }
                "setVoice" -> {
                    val name = call.argument<String>("name") ?: ""
                    ensureSpeakEngine()
                    result.success(name.isNotEmpty() && applyVoiceByName(name))
                }
                "listVoices" -> {
                    // M10：枚举当前引擎的英文声音（en-* 的 Voice）。
                    // 引擎没就绪/没有任何英文声音时返回空列表，
                    // Dart 侧据此隐藏声音选择，不假装可换。
                    ensureSpeakEngine()
                    val out = mutableListOf<Map<String, String>>()
                    if (ttsReady) {
                        try {
                            val voices = tts?.voices ?: emptySet()
                            for (v in voices) {
                                val tag = v.locale.toLanguageTag()
                                if (tag.startsWith("en")) {
                                    out.add(mapOf("name" to v.name, "locale" to tag))
                                }
                            }
                        } catch (e: Exception) {
                            // 个别引擎的 voices 枚举会抛错：当没有处理。
                        }
                    }
                    out.sortBy { it["name"] }
                    result.success(out)
                }
                "stop" -> {
                    tts?.stop()
                    result.success(null)
                }
                "speakWord" -> {
                    // 查词发音兜底（M6）：有道在线发音播不出来时，
                    // 用系统 TTS 直接念单词本体。locale 由 Dart 传
                    // 'en-US'（美音）/ 'en-GB'（英音）；请求的口音没装
                    // 语音数据时退到另一种英语口音，都不行才报 false。
                    val text = call.argument<String>("text") ?: ""
                    val localeTag = call.argument<String>("locale") ?: "en-US"
                    ensureSpeakEngine()
                    if (!ttsReady || text.isEmpty()) {
                        result.success(false)
                    } else {
                        val wanted =
                            if (localeTag == "en-GB") Locale.UK else Locale.US
                        val fallback =
                            if (localeTag == "en-GB") Locale.US else Locale.UK
                        fun langOk(r: Int?): Boolean =
                            r != null && r != TextToSpeech.LANG_MISSING_DATA &&
                                r != TextToSpeech.LANG_NOT_SUPPORTED
                        var ok = langOk(tts?.setLanguage(wanted))
                        if (!ok) ok = langOk(tts?.setLanguage(fallback))
                        if (!ok) {
                            result.success(false)
                        } else {
                            val params = Bundle()
                            params.putString(
                                TextToSpeech.Engine.KEY_PARAM_UTTERANCE_ID, "word")
                            val rc = tts?.speak(
                                text, TextToSpeech.QUEUE_FLUSH, params, "word")
                            result.success(rc == TextToSpeech.SUCCESS)
                        }
                    }
                }
                "diagnose" -> handleDiagnose(result)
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

        // 应用信息 / 自更新通道（M21，与 lib/update.dart 对齐）：
        // - getVersion -> {name, code}：PackageManager 口径的本机版本，
        //   Dart 侧拿 code 与版本清单里的 build 比大小。
        // - canInstall -> Boolean：Android 8+ 的「安装未知应用」逐应用
        //   开关状态；8 以下没有这个开关，恒 true。
        // - openInstallSettings -> 拉起该开关的系统设置页（定位本 App）。
        // - installApk {path} -> Boolean：用 FileProvider 把缓存目录里
        //   下好的 APK 递给系统安装器（覆盖安装，签名一致才会被接受）。
        val appCh = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "reading_app/app")
        appCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "getVersion" -> {
                    try {
                        @Suppress("DEPRECATION")
                        val info =
                            packageManager.getPackageInfo(packageName, 0)
                        val code = if (Build.VERSION.SDK_INT >= 28) {
                            info.longVersionCode
                        } else {
                            @Suppress("DEPRECATION")
                            info.versionCode.toLong()
                        }
                        result.success(
                            mapOf(
                                "name" to (info.versionName ?: ""),
                                "code" to code,
                            ))
                    } catch (e: Exception) {
                        result.success(null)
                    }
                }
                "canInstall" -> {
                    val ok = if (Build.VERSION.SDK_INT >= 26) {
                        packageManager.canRequestPackageInstalls()
                    } else {
                        true
                    }
                    result.success(ok)
                }
                "openInstallSettings" -> {
                    try {
                        val intent =
                            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES)
                        intent.data = Uri.parse("package:$packageName")
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "installApk" -> {
                    val path = call.argument<String>("path") ?: ""
                    var ok = false
                    try {
                        val file = File(path)
                        if (file.exists()) {
                            val uri = FileProvider.getUriForFile(
                                this, "$packageName.fileprovider", file)
                            val intent = Intent(Intent.ACTION_VIEW)
                            intent.setDataAndType(
                                uri, "application/vnd.android.package-archive")
                            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                            ok = true
                        }
                    } catch (e: Exception) {
                        ok = false
                    }
                    result.success(ok)
                }
                else -> result.notImplemented()
            }
        }
    }

    // ---- 引擎枚举（不依赖任何已绑实例） ----

    /// 已装 TTS 引擎的包名列表。走 PackageManager 查 TTS_SERVICE 意图，
    /// 哪怕朗读实例绑坏了/绑在旧引擎上，这个列表也是真实的。
    /// （AndroidManifest 里已为该意图声明 <queries>，否则 Android 11+
    /// 包可见性会把结果过滤成空。）
    private fun installedEnginePackages(): List<String> {
        return try {
            val intent = Intent(TextToSpeech.Engine.INTENT_ACTION_TTS_SERVICE)
            packageManager
                .queryIntentServices(intent, PackageManager.MATCH_ALL)
                .map { it.serviceInfo.packageName }
                .distinct()
        } catch (e: Exception) {
            emptyList()
        }
    }

    /// 系统当前默认 TTS 引擎包名（Settings.Secure 的 tts_default_synth）。
    private fun defaultEnginePackage(): String {
        return try {
            Settings.Secure.getString(contentResolver, Settings.Secure.TTS_DEFAULT_SYNTH)
                ?: ""
        } catch (e: Exception) {
            ""
        }
    }

    /// 引擎的可读名（应用标签），查不到退回包名本身。
    private fun engineLabel(pkg: String): String {
        if (pkg.isEmpty()) return ""
        return try {
            val info = packageManager.getApplicationInfo(pkg, 0)
            packageManager.getApplicationLabel(info).toString()
        } catch (e: Exception) {
            pkg
        }
    }

    // ---- 朗读实例（按默认引擎重绑） ----

    /// 若朗读实例绑的不是当前默认引擎，关掉并按当前默认引擎重建。
    private fun ensureSpeakEngine() {
        val current = defaultEnginePackage()
        if (tts == null || ttsEnginePkg != current) {
            createSpeakEngine(current)
        }
    }

    /// （重）建朗读实例，显式绑到 [pkg]（空串 = 系统默认的两参构造）。
    /// init 回调里重新计算 ttsReady（英文判定与原口径一致：美音或英音
    /// 任一可用即就绪）；已被更新实例取代的旧回调直接忽略。
    private fun createSpeakEngine(pkg: String) {
        try {
            tts?.stop()
            tts?.shutdown()
        } catch (e: Exception) {
            // 旧实例状态异常时 shutdown 抛错也无所谓，反正要换新的。
        }
        tts = null
        ttsReady = false
        ttsEnginePkg = pkg
        var instance: TextToSpeech? = null
        val listener = TextToSpeech.OnInitListener { status ->
            val inst = instance
            if (inst != null && inst === tts) {
                if (status == TextToSpeech.SUCCESS) {
                    fun langOk(r: Int?): Boolean =
                        r != null && r != TextToSpeech.LANG_MISSING_DATA &&
                            r != TextToSpeech.LANG_NOT_SUPPORTED
                    var ok = langOk(inst.setLanguage(Locale.US))
                    if (!ok) {
                        ok = langOk(inst.setLanguage(Locale.UK))
                    }
                    ttsReady = ok
                    inst.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(utteranceId: String?) {}

                        // M10：词级进度。引擎合成到哪个字符范围就回调
                        // 一次，转发给 Dart 做 karaoke 高亮。注意：不是
                        // 所有引擎/声音都发范围事件（某些第三方引擎
                        // 永远不发），Dart 侧等不到就降级为段落级进度，
                        // 这里只管如实转发。
                        override fun onRangeStart(
                            utteranceId: String?,
                            start: Int,
                            end: Int,
                            frame: Int
                        ) {
                            notifyRange(utteranceId, start, end)
                        }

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
        }
        instance = try {
            if (pkg.isEmpty()) {
                TextToSpeech(this, listener)
            } else {
                TextToSpeech(this, listener, pkg)
            }
        } catch (e: Exception) {
            ttsReady = false
            null
        }
        tts = instance
    }

    // ---- 诊断（异步：探针实例新绑默认引擎） ----

    /// TTS 诊断：先用 PackageManager 拿「装没装引擎、默认是谁」这些硬
    /// 事实，再建一个全新探针实例显式绑当前默认引擎查英文语音可用性，
    /// init 回调里回填 result；4 秒超时还没回调，就带着 PM 事实 +
    /// bindFailed=true 先返回，绝不让设置页干等。顺带把朗读实例重绑
    /// 到当前默认引擎（切引擎后朗读立即跟上）。
    /// isLanguageAvailable 返回值：>=0 可用，LANG_MISSING_DATA(-1) 缺数据，
    /// LANG_NOT_SUPPORTED(-2) 不支持。
    private fun handleDiagnose(result: MethodChannel.Result) {
        val engines = installedEnginePackages()
        val defaultPkg = defaultEnginePackage()
        val base = mutableMapOf<String, Any>(
            "enginePresent" to engines.isNotEmpty(),
            "engineName" to engineLabel(defaultPkg),
            "engineCount" to engines.size,
            "englishAvailable" to false,
            "englishMissingData" to false,
            "ready" to false,
            "bindFailed" to false,
        )
        if (engines.isEmpty()) {
            result.success(base)
            return
        }
        // 诊断顺带对齐朗读实例的绑定。
        ensureSpeakEngine()

        var probe: TextToSpeech? = null
        var completed = false
        val handler = Handler(Looper.getMainLooper())
        val timeout = Runnable {
            if (!completed) {
                completed = true
                base["bindFailed"] = true
                try {
                    probe?.shutdown()
                } catch (e: Exception) {
                    // 探针没绑成时 shutdown 抛错，忽略。
                }
                result.success(base)
            }
        }
        handler.postDelayed(timeout, 4000)
        var probeInstance: TextToSpeech? = null
        val listener = TextToSpeech.OnInitListener { status ->
            if (!completed) {
                completed = true
                handler.removeCallbacks(timeout)
                val p = probeInstance
                if (status == TextToSpeech.SUCCESS && p != null) {
                    val us = p.isLanguageAvailable(Locale.US)
                    val uk = p.isLanguageAvailable(Locale.UK)
                    base["englishAvailable"] = (us >= 0 || uk >= 0)
                    base["englishMissingData"] =
                        (us == TextToSpeech.LANG_MISSING_DATA ||
                            uk == TextToSpeech.LANG_MISSING_DATA)
                    base["ready"] = (us >= 0 || uk >= 0)
                } else {
                    base["bindFailed"] = true
                }
                try {
                    p?.shutdown()
                } catch (e: Exception) {
                    // 同上，忽略。
                }
                result.success(base)
            }
        }
        probeInstance = try {
            if (defaultPkg.isEmpty()) {
                TextToSpeech(this, listener)
            } else {
                TextToSpeech(this, listener, defaultPkg)
            }
        } catch (e: Exception) {
            null
        }
        probe = probeInstance
        if (probeInstance == null) {
            // 构造当场抛错：不等超时，直接按绑定失败返回。
            if (!completed) {
                completed = true
                handler.removeCallbacks(timeout)
                base["bindFailed"] = true
                result.success(base)
            }
        }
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

    private fun notifyRange(utteranceId: String?, start: Int, end: Int) {
        runOnUiThread {
            channel?.invokeMethod(
                "onRangeStart",
                mapOf("id" to (utteranceId ?: ""), "start" to start, "end" to end)
            )
        }
    }

    /// 按声音名在当前引擎里找 Voice 并设上（M10）。找到并设置成功
    /// 返回 true；引擎没就绪/没这个声音/枚举抛错都返回 false。
    private fun applyVoiceByName(name: String): Boolean {
        val engine = tts ?: return false
        return try {
            val voice = engine.voices?.firstOrNull { it.name == name } ?: return false
            engine.setVoice(voice) == TextToSpeech.SUCCESS
        } catch (e: Exception) {
            false
        }
    }

    override fun onDestroy() {
        releasePlayer()
        tts?.stop()
        tts?.shutdown()
        super.onDestroy()
    }
}

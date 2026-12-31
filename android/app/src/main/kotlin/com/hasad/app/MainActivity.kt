package com.hasad.app

import android.Manifest
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.speech.tts.TextToSpeech
import android.speech.tts.Voice
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.MediaPlayer
import java.io.ByteArrayOutputStream
import java.io.File
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

class MainActivity : FlutterActivity() {
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var player: MediaPlayer? = null
    private var playResult: MethodChannel.Result? = null
    // تسجيل خام لتفريغ TinyASR على الجهاز: الصوت في الذاكرة فقط،
    // لا يُحفظ في ملف ولا يغادر الهاتف.
    private var audioRecord: AudioRecord? = null
    private var audioThread: Thread? = null
    @Volatile private var audioRecording = false
    private var audioBuffer = ByteArrayOutputStream()

    private fun startAudioRecording(): Boolean {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 4102)
            return false
        }
        stopAudioRecording(discard = true)
        val sampleRate = 16000
        val minBuffer = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minBuffer <= 0) return false
        val recorder = try {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                maxOf(minBuffer, sampleRate * 2)
            )
        } catch (_: Exception) {
            return false
        }
        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            return false
        }
        audioBuffer = ByteArrayOutputStream()
        audioRecord = recorder
        audioRecording = true
        recorder.startRecording()
        audioThread = Thread {
            val chunk = ByteArray(3200) // 0.1 ثانية
            // حد أقصى 30 ثانية: 16000 عينة × 2 بايت × 30.
            while (audioRecording && audioBuffer.size() < 960000) {
                val read = try {
                    recorder.read(chunk, 0, chunk.size)
                } catch (_: Exception) {
                    -1
                }
                if (read > 0) {
                    synchronized(audioBuffer) { audioBuffer.write(chunk, 0, read) }
                } else if (read < 0) {
                    break
                }
            }
        }.apply { start() }
        return true
    }

    private fun stopAudioRecording(discard: Boolean = false): ByteArray {
        audioRecording = false
        try { audioRecord?.stop() } catch (_: Exception) {}
        try { audioThread?.join(500) } catch (_: Exception) {}
        audioThread = null
        try { audioRecord?.release() } catch (_: Exception) {}
        audioRecord = null
        val bytes = synchronized(audioBuffer) { audioBuffer.toByteArray() }
        audioBuffer = ByteArrayOutputStream()
        return if (discard) ByteArray(0) else bytes
    }

    private fun stopPlayer(complete: Boolean) {
        try { player?.stop() } catch (_: Exception) {}
        try { player?.release() } catch (_: Exception) {}
        player = null
        val pending = playResult
        playResult = null
        if (complete) pending?.success(false)
    }

    private enum class VoiceGender {
        MALE,
        FEMALE,
        UNKNOWN
    }

    private fun voiceMetadata(voice: Voice): String {
        val features = try {
            voice.features.orEmpty().joinToString(separator = " ")
        } catch (_: Exception) {
            ""
        }
        return listOf(
            voice.name.orEmpty(),
            features,
            voice.locale.toLanguageTag(),
            voice.locale.getDisplayName(Locale.ENGLISH)
        ).joinToString(separator = " ").lowercase(Locale.ROOT)
    }

    private fun metadataTokens(metadata: String): Set<String> =
        metadata.split(Regex("[^\\p{L}\\p{N}]+"))
            .filter { it.isNotBlank() }
            .toSet()

    private fun detectVoiceGender(voice: Voice): VoiceGender {
        // Android لا يكشف جنس الصوت رسميًا؛ لذلك نعتمد فقط على ما يعلنه
        // المحرك في اسم الصوت أو خصائصه، ولا نفترض الجنس من ترتيب القائمة.
        val metadata = voiceMetadata(voice)
        val tokens = metadataTokens(metadata)

        val femaleMarkers = setOf(
            "female", "feminine", "woman", "girl",
            "أنثى", "نسائي", "امرأة",
            "salma", "zariyah", "fatima", "rana", "maryam", "amina",
            "reem", "iman", "laila", "hoda", "huda", "sara", "sarah",
            "noura", "amal", "aysha", "aisha"
        )
        if (tokens.any { token ->
                token in femaleMarkers ||
                    femaleMarkers.any { marker ->
                        marker.length >= 5 && token.startsWith(marker)
                    }
            }
        ) {
            return VoiceGender.FEMALE
        }

        val maleMarkers = setOf(
            "male", "masculine", "man", "boy",
            "رجالي", "رجل", "ذكر",
            "shakir", "hamed", "hamdan", "bassel", "saleh", "ismael",
            "jamal", "omar", "abdullah", "ahmed", "mohamed", "muhammad",
            "khaled", "tarek", "youssef", "mahmoud", "karim", "hassan",
            "mostafa", "ramy", "yehia", "naayf", "fahed", "fahd", "moaz"
        )
        if ("ali" in tokens || tokens.any { token ->
                token in maleMarkers ||
                    maleMarkers.any { marker ->
                        marker.length >= 5 && token.startsWith(marker)
                    }
            }
        ) {
            return VoiceGender.MALE
        }

        return VoiceGender.UNKNOWN
    }

    private fun isArabicVoice(voice: Voice): Boolean {
        val language = voice.locale.language.lowercase(Locale.ROOT)
        val name = voice.name.orEmpty().lowercase(Locale.ROOT)
        return language == "ar" || language == "arz" ||
            name.startsWith("ar-") || name.startsWith("ar_") ||
            name.startsWith("arz-") || name.startsWith("arz_")
    }

    private fun isEgyptianVoice(voice: Voice): Boolean {
        val language = voice.locale.language.lowercase(Locale.ROOT)
        val country = voice.locale.country.uppercase(Locale.ROOT)
        val metadata = voiceMetadata(voice)
        val tokens = metadataTokens(metadata)
        return country == "EG" || language == "arz" || "arz" in tokens ||
            "egypt" in tokens || "egyptian" in tokens ||
            "مصر" in tokens || "مصري" in tokens ||
            metadata.contains("ar-eg") || metadata.contains("ar_eg")
    }

    private fun voiceScore(voice: Voice, dialect: String = "egyptian", persona: String = "engineer"): Int {
        val egyptian = isEgyptianVoice(voice)
        val gender = detectVoiceGender(voice)

        // الأولوية حسب النبرة المختارة: مهندس زراعي ذكر (الافتراضي)
        // أو مرشدة زراعية أنثى. الصوت غير المعلن جنسه يسبق الجنس
        // الآخر، ولا ندّعي جنسًا لم يعلنه المحرك.
        // مصري: مصري أولًا. فصحى: عربي غير مصري أولًا.
        val preferredRegion = if (dialect == "fusha") !egyptian else egyptian
        val wanted = if (persona == "guide") VoiceGender.FEMALE else VoiceGender.MALE
        var score = when {
            preferredRegion && gender == wanted -> 4000
            gender == wanted -> 3000
            preferredRegion && gender == VoiceGender.UNKNOWN -> 2000
            gender == VoiceGender.UNKNOWN -> 1000
            preferredRegion -> 500
            else -> 0
        }

        // عند تساوي الفئة نختار الأوضح والأسرع استجابة، ونفضّل الصوت المحلي
        // حتى لا يتوقف النطق على الشبكة.
        score += voice.quality / 10
        score -= voice.latency / 20
        if (voice.isNetworkConnectionRequired) {
            score -= 15
        } else {
            score += 10
        }
        return score
    }

    private fun rankedArabicVoices(engine: TextToSpeech, dialect: String = "egyptian", persona: String = "engineer"): List<Voice> {
        val voices = try {
            engine.voices.orEmpty()
        } catch (_: Exception) {
            emptySet()
        }

        return voices
            .filter { voice ->
                isArabicVoice(voice) &&
                    TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in
                    voice.features.orEmpty()
            }
            .sortedWith(
                compareByDescending<Voice> { voiceScore(it, dialect, persona) }
                    .thenByDescending { it.quality }
                    .thenBy { it.latency }
                    .thenBy { it.name.orEmpty() }
            )
    }

    private fun configureArabicVoice(
        dialect: String = "egyptian",
        voiceName: String? = null,
        persona: String = "engineer",
        rate: Float = 1.0f
    ): Boolean {
        val engine = tts ?: return false
        val egyptian = if (dialect == "fusha") Locale("ar") else Locale("ar", "EG")
        var languageResult = TextToSpeech.LANG_NOT_SUPPORTED
        var selectedVoice = false

        // اضبط لغة الصوت المرشح أولًا، ثم عيّن الصوت نفسه؛ فاستدعاء
        // setLanguage بعد setVoice قد يعيد المحرك إلى الصوت الافتراضي.
        val ranked = rankedArabicVoices(engine, dialect, persona)
        val ordered = if (voiceName.isNullOrBlank()) ranked
            else ranked.sortedByDescending { it.name == voiceName }
        for (voice in ordered) {
            val result = try {
                engine.setLanguage(voice.locale)
            } catch (_: Exception) {
                TextToSpeech.LANG_NOT_SUPPORTED
            }
            if (result == TextToSpeech.LANG_MISSING_DATA ||
                result == TextToSpeech.LANG_NOT_SUPPORTED
            ) {
                continue
            }

            languageResult = result
            val voiceResult = try {
                engine.setVoice(voice)
            } catch (_: Exception) {
                TextToSpeech.ERROR
            }
            if (voiceResult == TextToSpeech.SUCCESS) {
                selectedVoice = true
                break
            }
        }

        if (!selectedVoice) {
            languageResult = engine.setLanguage(egyptian)
            if (languageResult == TextToSpeech.LANG_MISSING_DATA ||
                languageResult == TextToSpeech.LANG_NOT_SUPPORTED
            ) {
                languageResult = engine.setLanguage(Locale("ar"))
            }
        }

        // سرعة القراءة المختارة فوق أساس أبطأ قليلًا، ونبرة حسب الشخصية.
        engine.setSpeechRate((0.82f * rate).coerceIn(0.4f, 1.6f))
        engine.setPitch(if (persona == "guide") 1.05f else 0.96f)
        return languageResult != TextToSpeech.LANG_MISSING_DATA &&
            languageResult != TextToSpeech.LANG_NOT_SUPPORTED
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        tts = TextToSpeech(this) { status ->
            ttsReady = status == TextToSpeech.SUCCESS && configureArabicVoice()
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hasad/tts")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "speak" -> {
                        val text = call.argument<String>("text")?.trim().orEmpty()
                        val dialect = call.argument<String>("dialect") ?: "egyptian"
                        val voiceName = call.argument<String>("voiceName")
                        val persona = call.argument<String>("persona") ?: "engineer"
                        val rate = (call.argument<Double>("rate") ?: 1.0).toFloat()
                        if (!ttsReady || text.isBlank()) {
                            result.success(false)
                        } else {
                            // أعد ضبط العربية والسرعة قبل كل رد، فقد يغيّر
                            // المستخدم محرك الصوت أو إعداداته بين الردود.
                            ttsReady = configureArabicVoice(dialect, voiceName, persona, rate)
                            if (!ttsReady) {
                                result.success(false)
                                return@setMethodCallHandler
                            }

                            // انطق كل جملة وحدها مع وقفة قصيرة بينها.
                            val sentences = text
                                .split(Regex("(?<=[.!؟?])\\s+"))
                                .map { it.trim() }
                                .filter { it.isNotEmpty() }
                            var code = TextToSpeech.ERROR
                            sentences.forEachIndexed { index, sentence ->
                                val mode = if (index == 0) {
                                    TextToSpeech.QUEUE_FLUSH
                                } else {
                                    TextToSpeech.QUEUE_ADD
                                }
                                code = tts?.speak(
                                    sentence,
                                    mode,
                                    null,
                                    "hasad-voice-$index"
                                ) ?: TextToSpeech.ERROR
                                if (index < sentences.lastIndex) {
                                    tts?.playSilentUtterance(
                                        280L,
                                        TextToSpeech.QUEUE_ADD,
                                        "hasad-pause-$index"
                                    )
                                }
                            }
                            result.success(code == TextToSpeech.SUCCESS)
                        }
                    }
                    "listVoices" -> {
                        val engine = tts
                        if (!ttsReady || engine == null) {
                            result.success(emptyList<Map<String, String>>())
                        } else {
                            val list = rankedArabicVoices(engine).map { voice ->
                                val gender = when (detectVoiceGender(voice)) {
                                    VoiceGender.MALE -> "رجل"
                                    VoiceGender.FEMALE -> "امرأة"
                                    VoiceGender.UNKNOWN -> "غير معلن"
                                }
                                val region = if (isEgyptianVoice(voice)) "مصري" else "عربي"
                                mapOf(
                                    "name" to voice.name.orEmpty(),
                                    "label" to "$region - $gender - ${voice.name.orEmpty()}"
                                )
                            }
                            result.success(list)
                        }
                    }
                    "playFile" -> {
                        // تشغيل صوت الرجل عالي الجودة القادم من الخادم.
                        val path = call.argument<String>("path").orEmpty()
                        val rate = (call.argument<Double>("rate") ?: 1.0).toFloat()
                        tts?.stop()
                        stopPlayer(true)
                        if (path.isBlank() || !File(path).exists()) {
                            result.success(false)
                        } else {
                            try {
                                val mp = MediaPlayer()
                                player = mp
                                playResult = result
                                mp.setDataSource(path)
                                mp.setOnCompletionListener {
                                    val pending = playResult
                                    playResult = null
                                    try { mp.release() } catch (_: Exception) {}
                                    if (player === mp) player = null
                                    pending?.success(true)
                                }
                                mp.setOnErrorListener { _, _, _ ->
                                    stopPlayer(true)
                                    true
                                }
                                mp.prepare()
                                if (Build.VERSION.SDK_INT >= 23 && rate != 1.0f) {
                                    try {
                                        mp.playbackParams = mp.playbackParams
                                            .setSpeed(rate.coerceIn(0.5f, 1.6f))
                                    } catch (_: Exception) {}
                                }
                                mp.start()
                            } catch (_: Exception) {
                                stopPlayer(true)
                            }
                        }
                    }
                    "stop" -> {
                        tts?.stop()
                        stopPlayer(true)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hasad/tinyasr_audio")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> result.success(startAudioRecording())
                    "stop" -> result.success(stopAudioRecording())
                    "cancel" -> {
                        stopAudioRecording(discard = true)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hasad/secure_store")
            .setMethodCallHandler { call, result ->
                val key = call.argument<String>("key").orEmpty()
                if (key.isBlank()) {
                    result.success(false)
                    return@setMethodCallHandler
                }
                when (call.method) {
                    "write" -> result.success(
                        SecureStore.write(
                            this,
                            key,
                            call.argument<String>("value").orEmpty()
                        )
                    )
                    "read" -> result.success(SecureStore.read(this, key))
                    "delete" -> result.success(SecureStore.delete(this, key))
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hasad/notifications")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestPermission" -> {
                        if (Build.VERSION.SDK_INT >= 33 &&
                            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            requestPermissions(
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                4101
                            )
                            result.success(false)
                        } else {
                            result.success(true)
                        }
                    }
                    "schedule" -> {
                        val id = call.argument<Int>("id") ?: 1
                        val title = call.argument<String>("title") ?: "حصاد"
                        val body = call.argument<String>("body") ?: "عندك مهمة زراعية."
                        val at = call.argument<Long>("epochMillis") ?: 0L
                        if (at <= System.currentTimeMillis()) {
                            result.success(false)
                        } else {
                            val intent = Intent(this, NotificationReceiver::class.java).apply {
                                putExtra("id", id)
                                putExtra("title", title)
                                putExtra("body", body)
                            }
                            val pending = PendingIntent.getBroadcast(
                                this,
                                id,
                                intent,
                                PendingIntent.FLAG_UPDATE_CURRENT or
                                    PendingIntent.FLAG_IMMUTABLE
                            )
                            val alarm =
                                getSystemService(Context.ALARM_SERVICE) as AlarmManager
                            try {
                                // تذكيرات زراعية لا تحتاج صلاحية المنبه الدقيق؛
                                // نافذة 15 دقيقة تكفي وتقلل الصلاحيات.
                                alarm.setWindow(
                                    AlarmManager.RTC_WAKEUP,
                                    at,
                                    15 * 60 * 1000L,
                                    pending
                                )
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                    }
                    "cancel" -> {
                        val id = call.argument<Int>("id") ?: 1
                        val intent = Intent(this, NotificationReceiver::class.java)
                        val pending = PendingIntent.getBroadcast(
                            this,
                            id,
                            intent,
                            PendingIntent.FLAG_UPDATE_CURRENT or
                                PendingIntent.FLAG_IMMUTABLE
                        )
                        val alarm =
                            getSystemService(Context.ALARM_SERVICE) as AlarmManager
                        alarm.cancel(pending)
                        result.success(true)
                    }
                    "showNow" -> {
                        NotificationReceiver.show(
                            this,
                            call.argument<Int>("id") ?: 1,
                            call.argument<String>("title") ?: "حصاد",
                            call.argument<String>("body") ?: "عندك تنبيه زراعي."
                        )
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        stopAudioRecording(discard = true)
        stopPlayer(true)
        tts?.stop()
        tts?.shutdown()
        super.onDestroy()
    }
}

package com.hasad.app

import android.speech.tts.TextToSpeech
import android.speech.tts.Voice
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

class MainActivity : FlutterActivity() {
    private var tts: TextToSpeech? = null
    private var ttsReady = false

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

    private fun voiceScore(voice: Voice): Int {
        val egyptian = isEgyptianVoice(voice)
        val gender = detectVoiceGender(voice)

        // الأولوية المطلوبة: مصري رجالي، ثم عربي رجالي، ثم أي عربي واضح.
        // الصوت غير المعلن جنسه يسبق الصوت المعلن أنه نسائي، لكن لا ندّعي
        // أنه رجالي ما لم يعلن المحرك ذلك في الاسم أو الخصائص.
        var score = when {
            egyptian && gender == VoiceGender.MALE -> 4000
            gender == VoiceGender.MALE -> 3000
            egyptian && gender == VoiceGender.UNKNOWN -> 2000
            gender == VoiceGender.UNKNOWN -> 1000
            egyptian -> 500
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

    private fun rankedArabicVoices(engine: TextToSpeech): List<Voice> {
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
                compareByDescending<Voice> { voiceScore(it) }
                    .thenByDescending { it.quality }
                    .thenBy { it.latency }
                    .thenBy { it.name.orEmpty() }
            )
    }

    private fun configureArabicVoice(): Boolean {
        val engine = tts ?: return false
        val egyptian = Locale("ar", "EG")
        var languageResult = TextToSpeech.LANG_NOT_SUPPORTED
        var selectedVoice = false

        // اضبط لغة الصوت المرشح أولًا، ثم عيّن الصوت نفسه؛ فاستدعاء
        // setLanguage بعد setVoice قد يعيد المحرك إلى الصوت الافتراضي.
        for (voice in rankedArabicVoices(engine)) {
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

        // سرعة أبطأ قليلًا ونبرة طبيعية حتى يسمع المزارع كل خطوة بوضوح.
        engine.setSpeechRate(0.82f)
        engine.setPitch(0.96f)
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
                        if (!ttsReady || text.isBlank()) {
                            result.success(false)
                        } else {
                            // أعد ضبط العربية والسرعة قبل كل رد، فقد يغيّر
                            // المستخدم محرك الصوت أو إعداداته بين الردود.
                            ttsReady = configureArabicVoice()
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
                    "stop" -> {
                        tts?.stop()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        tts?.stop()
        tts?.shutdown()
        super.onDestroy()
    }
}

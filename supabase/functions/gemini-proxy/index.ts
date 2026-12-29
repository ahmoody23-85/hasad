import {
  cleanText,
  env,
  fail,
  HttpError,
  json,
  rateLimit,
  readJson,
  optionalUser,
  serve,
} from "../_shared/hasad.ts";

function extractText(data: Record<string, unknown>): string {
  const candidates = data.candidates;
  if (!Array.isArray(candidates) || !candidates.length) return "";
  const first = candidates[0] as Record<string, unknown>;
  const content = first.content as Record<string, unknown> | undefined;
  const parts = content?.parts;
  if (!Array.isArray(parts)) return "";
  return parts
    .map((part) => cleanText((part as Record<string, unknown>).text, 20000))
    .filter(Boolean)
    .join("\n")
    .trim();
}

// حد معدل ذاكري أشد للضيوف (لكل جهاز/IP) فوق حد قاعدة البيانات.
const guestHits = new Map<string, number[]>();
function guestRateLimit(req: Request): void {
  const guestId = (req.headers.get("x-hasad-guest-id") ?? "unknown")
    .slice(0, 80);
  const ip = (req.headers.get("x-forwarded-for") ?? "").split(",")[0].trim() ||
    "unknown";
  const now = Date.now();
  for (const key of [`g:${guestId}`, `ip:${ip}`]) {
    const hits = (guestHits.get(key) ?? []).filter((t) => now - t < 3_600_000);
    if (hits.length >= 15) {
      throw new HttpError(
        429,
        "guest_rate_limited",
        "وصلت لحد استخدام الضيف المؤقت. استنى شوية أو سجّل بالإيميل لحد أكبر.",
      );
    }
    hits.push(now);
    guestHits.set(key, hits);
  }
  if (guestHits.size > 5000) guestHits.clear();
}


// صوت عالي الجودة عبر Gemini TTS بالمفتاح الحالي على الخادم.
// النبرة: مهندس زراعي (ذكر، الافتراضي) أو مرشدة زراعية (أنثى)،
// وسرعة القراءة: بطيء أو متوسط أو سريع. كل اختيار يغيّر الصوت فعلًا.
function extractAudio(data: Record<string, unknown>): { data: string; mimeType: string } | null {
  const candidates = data.candidates;
  if (!Array.isArray(candidates) || !candidates.length) return null;
  const content = (candidates[0] as Record<string, unknown>).content as
    | Record<string, unknown>
    | undefined;
  const parts = content?.parts;
  if (!Array.isArray(parts)) return null;
  for (const part of parts) {
    const inline = (part as Record<string, unknown>).inlineData as
      | Record<string, unknown>
      | undefined;
    const audio = typeof inline?.data === "string" ? inline.data : "";
    if (audio) {
      return {
        data: audio,
        mimeType: typeof inline?.mimeType === "string"
          ? inline.mimeType
          : "audio/L16;codec=pcm;rate=24000",
      };
    }
  }
  return null;
}

async function handleTts(
  key: string,
  body: Record<string, unknown>,
): Promise<Response> {
  const text = cleanText(body.text, 1200);
  if (!text) {
    throw new HttpError(400, "invalid_request", "نص النطق فارغ.");
  }
  const fusha = body.dialect === "fusha";
  const guide = body.persona === "guide";
  const speed = body.speed === "slow" || body.speed === "fast"
    ? body.speed
    : "medium";
  // أصوات Gemini الجاهزة: Charon وOrus رجاليان، Kore وAoede نسائيان.
  const voice = guide
    ? (fusha ? "Aoede" : "Kore")
    : (fusha ? "Orus" : "Charon");
  // لا تُرسل أي تعليمات نصية مع النص المنطوق إطلاقًا، لا عربية ولا
  // إنجليزية، ولا في تعليمات نظام: المحتوى هو النص وحده حرفيًا.
  // اللهجة من إعداد لغة النموذج، والنبرة من اسم الصوت، والسرعة
  // يطبقها التطبيق على تشغيل الملف الصوتي.
  const models = (env("GEMINI_TTS_MODELS") ||
    "gemini-3.8-flash-lite-tts,gemini-3.8-flash-tts,gemini-3.1-flash-tts-preview,gemini-2.5-flash-preview-tts")
    .split(",")
    .map((item) => item.trim())
    .filter(Boolean)
    .slice(0, 4);
  // إعدادات لغة فقط، بلا أي نص تعليمات: مصرية ثم عربية عامة ثم
  // اكتشاف تلقائي، حتى لا يرفض نموذج قديم رمز اللهجة.
  const languageCodes: (string | undefined)[] = fusha
    ? ["ar", undefined]
    : ["ar-EG", "ar", undefined];
  let lastStatus = 0;
  for (const model of models) {
   for (const languageCode of languageCodes) {
    const requestBody = {
      contents: [{ parts: [{ text }] }],
      generationConfig: {
        responseModalities: ["AUDIO"],
        speechConfig: {
          ...(languageCode ? { languageCode } : {}),
          voiceConfig: { prebuiltVoiceConfig: { voiceName: voice } },
        },
      },
    };
    const response = await fetch(
      `https://generativelanguage.googleapis.com/v1beta/models/${
        encodeURIComponent(model)
      }:generateContent`,
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "x-goog-api-key": key,
        },
        body: JSON.stringify(requestBody),
        signal: AbortSignal.timeout(60_000),
      },
    );
    lastStatus = response.status;
    if (response.ok) {
      const data = await response.json() as Record<string, unknown>;
      const audio = extractAudio(data);
      if (audio) {
        return json({
          ok: true,
          audioBase64: audio.data,
          mimeType: audio.mimeType,
          model,
          voice,
          persona: guide ? "guide" : "engineer",
          speed,
        });
      }
      continue;
    }
    if (![400, 404, 429, 500, 503].includes(response.status)) break;
    if (response.status === 429 || response.status === 503) {
      await new Promise((r) => setTimeout(r, 800));
      break;
    }
    // 400/404: جرّب إعداد اللغة التالي ثم النموذج التالي.
   }
  }
  console.error("gemini-proxy tts failed", { lastStatus });
  return fail(
    lastStatus === 429 ? 429 : 502,
    lastStatus === 429 ? "ai_rate_limited" : "tts_unavailable",
    "الصوت عالي الجودة مش متاح دلوقتي.",
  );
}

serve(async (req) => {
  const user = await optionalUser(req);
  const isGuest = !user || user.is_anonymous === true;
  if (isGuest) guestRateLimit(req);
  if (!user) {
    // ضيف بالمفتاح العام: لا صف ملف شخصي، فلا حد قاعدة بيانات.
  } else try {
    await rateLimit(user.id, "gemini-proxy", isGuest ? 15 : 30, 60);
  } catch (error) {
    // حد المعدل الحقيقي يوقف الطلب، أما عطل عدّاد المعدل نفسه
    // (قاعدة بيانات/صلاحيات) فلا يحجب خدمة الذكاء عن المزارع.
    if (error instanceof HttpError && error.status === 429) throw error;
    console.error("rate limit check failed, continuing", {
      message: error instanceof Error ? error.message.slice(0, 200) : "unknown",
    });
  }
  const key = env("GEMINI_API_KEY");
  if (!key) {
    return fail(
      503,
      "gemini_not_configured",
      "خدمة الذكاء غير مهيأة على الخادم بعد.",
    );
  }
  const body = await readJson(req, 12_000_000);
  if (body.mode === "tts") return handleTts(key, body);
  const request = body.request;
  if (!request || typeof request !== "object" || Array.isArray(request)) {
    throw new HttpError(400, "invalid_request", "طلب الذكاء غير صالح.");
  }
  const raw = request as Record<string, unknown>;
  if (!Array.isArray(raw.contents) || raw.contents.length > 20) {
    throw new HttpError(400, "invalid_request", "محتوى طلب الذكاء غير صالح.");
  }
  const generation = raw.generationConfig &&
      typeof raw.generationConfig === "object" &&
      !Array.isArray(raw.generationConfig)
    ? raw.generationConfig as Record<string, unknown>
    : {};
  const safeRequest: Record<string, unknown> = {
    contents: raw.contents,
    generationConfig: {
      ...(generation.responseMimeType === "application/json"
        ? { responseMimeType: "application/json" }
        : {}),
      ...(typeof generation.temperature === "number"
        ? { temperature: Math.min(1, Math.max(0, generation.temperature)) }
        : {}),
      ...(typeof generation.maxOutputTokens === "number"
        ? {
          maxOutputTokens: Math.min(
            4096,
            Math.max(128, Math.floor(generation.maxOutputTokens)),
          ),
        }
        : {}),
    },
  };
  const systemInstruction = raw.systemInstruction ?? raw.system_instruction;
  if (
    systemInstruction &&
    typeof systemInstruction === "object" &&
    !Array.isArray(systemInstruction)
  ) {
    safeRequest.systemInstruction = systemInstruction;
  }

  const models = (env("GEMINI_MODELS") ||
    "gemini-3.5-flash-lite,gemini-3.1-flash-lite,gemini-3.8-flash,gemini-3.6-flash,gemini-4-hydrogen")
    .split(",")
    .map((item) => item.trim())
    .filter(Boolean)
    .slice(0, 6);
  let lastStatus = 0;
  const attempts: Array<{ model: string; status: number }> = [];
  // حد إجمالي صارم: تجربة 5 نماذج × جولتين × 60 ثانية كانت تعلّق
  // الفحص دقائق. كل الطلب ينتهي خلال 35 ثانية بنتيجة أو خطأ واضح.
  const deadline = Date.now() + 35_000;
  for (let pass = 0; pass < 2; pass++) {
   if (pass > 0) await new Promise((r) => setTimeout(r, 2500));
   for (const model of models) {
    const remaining = deadline - Date.now();
    if (remaining < 3_000) break;
    let response: Response;
    try {
      response = await fetch(
        `https://generativelanguage.googleapis.com/v1beta/models/${
          encodeURIComponent(model)
        }:generateContent`,
        {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
            "x-goog-api-key": key,
          },
          body: JSON.stringify(safeRequest),
          signal: AbortSignal.timeout(Math.min(25_000, remaining)),
        },
      );
    } catch (_) {
      // مهلة نموذج واحد لا تُسقط الطلب كله بخطأ عام.
      lastStatus = 503;
      attempts.push({ model, status: 0 });
      continue;
    }
    lastStatus = response.status;
    attempts.push({ model, status: response.status });
    if (response.ok) {
      const data = await response.json() as Record<string, unknown>;
      const text = extractText(data);
      if (!text) {
        return fail(502, "empty_ai_response", "لم ترجع خدمة الذكاء بنتيجة واضحة.");
      }
      return json({ ok: true, text, model });
    }
    // 404/429/500/503: جرّب النموذج التالي. غيرها خطأ في الطلب نفسه.
    if (![404, 429, 500, 503].includes(response.status)) {
      return fail(
        502,
        "ai_request_failed",
        "تعذر تنفيذ طلب الذكاء. حاول مرة أخرى.",
      );
    }
    if (response.status === 429 || response.status === 503) {
      await new Promise((r) => setTimeout(r, 800));
    }
   }
   // لا تعيد الجولة الثانية إلا عند انشغال/حد معدل فعلي.
   if (lastStatus !== 429 && lastStatus !== 503) break;
  }
  console.error("gemini-proxy all models failed", { attempts });
  return fail(
    lastStatus === 429 ? 429 : 502,
    lastStatus === 429 ? "ai_rate_limited" : "ai_unavailable",
    lastStatus === 429
      ? "وصلنا لحد الاستخدام المؤقت. استنى دقيقة وحاول تاني."
      : "خدمة الذكاء مشغولة أو غير متاحة مؤقتًا. حاول بعد قليل.",
  );
});

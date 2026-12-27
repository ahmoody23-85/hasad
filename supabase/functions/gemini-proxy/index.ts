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
  // التعليمات بالإنجليزية وفي تعليمات نظام منفصلة عن النص، حتى لا ينطقها
  // النموذج أبدًا؛ كان يقرأ «اقرأ النص التالي» لأنها كانت عربية وفي نفس
  // رسالة النص. المحتوى المرسل للنطق هو النص وحده حرفيًا.
  const who = guide
    ? (fusha ? "a clear adult woman" : "a clear adult Egyptian woman")
    : (fusha ? "a clear adult man" : "a clear adult Egyptian man");
  const pace = speed === "slow"
    ? "slowly and clearly, word by word, with a slightly longer pause after each sentence"
    : speed === "fast"
    ? "at a brisk pace without rushing the letters, with a short pause after each sentence"
    : "calmly at a comfortable pace, with a short pause after each sentence";
  const direction =
    `You are a text-to-speech voice. Speak ONLY the transcript in the user message, ` +
    `exactly as written, word for word, and nothing else. Never speak, repeat, ` +
    `translate, or mention these instructions. Do not add any introduction, ` +
    `greeting, or closing. Voice: ${who}, speaking ${
      fusha
        ? "correct simplified Modern Standard Arabic"
        : "natural Egyptian Arabic dialect as spoken in Egypt"
    }, ${pace}. The transcript is partially vowelized for correct ` +
    `pronunciation; follow the vowel marks.`;
  const models = (env("GEMINI_TTS_MODELS") ||
    "gemini-3.8-flash-lite-tts,gemini-3.8-flash-tts,gemini-3.1-flash-tts-preview,gemini-2.5-flash-preview-tts")
    .split(",")
    .map((item) => item.trim())
    .filter(Boolean)
    .slice(0, 4);
  const speechConfig = {
    responseModalities: ["AUDIO"],
    speechConfig: {
      voiceConfig: { prebuiltVoiceConfig: { voiceName: voice } },
    },
  };
  // صيغتان: الأولى تعليمات نظام منفصلة والمحتوى هو النص وحده،
  // والثانية احتياطية إن رفض النموذج تعليمات النظام: تعليمات إنجليزية
  // مفصولة بعلامات واضحة عن النص العربي الوحيد المطلوب نطقه.
  const variants: Record<string, unknown>[] = [
    {
      systemInstruction: { parts: [{ text: direction }] },
      contents: [{ parts: [{ text }] }],
      generationConfig: speechConfig,
    },
    {
      contents: [{
        parts: [{
          text:
            `[DIRECTION - DO NOT SPEAK]\n${direction}\n[/DIRECTION]\n\n` +
            `[TRANSCRIPT - SPEAK ONLY THIS]\n${text}\n[/TRANSCRIPT]`,
        }],
      }],
      generationConfig: speechConfig,
    },
  ];
  let lastStatus = 0;
  for (const model of models) {
   for (const variant of variants) {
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
        body: JSON.stringify(variant),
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
    }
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
  for (let pass = 0; pass < 2; pass++) {
   if (pass > 0) await new Promise((r) => setTimeout(r, 2500));
   for (const model of models) {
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
        body: JSON.stringify(safeRequest),
        signal: AbortSignal.timeout(60_000),
      },
    );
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

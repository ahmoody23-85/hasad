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

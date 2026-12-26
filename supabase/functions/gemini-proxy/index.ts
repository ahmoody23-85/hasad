import {
  cleanText,
  env,
  fail,
  HttpError,
  json,
  rateLimit,
  readJson,
  requireUser,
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

serve(async (req) => {
  const user = await requireUser(req);
  await rateLimit(user.id, "gemini-proxy", 30, 60);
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
  if (
    raw.system_instruction &&
    typeof raw.system_instruction === "object" &&
    !Array.isArray(raw.system_instruction)
  ) {
    safeRequest.system_instruction = raw.system_instruction;
  }

  const models = (env("GEMINI_MODELS") ||
    "gemini-3.1-flash-lite,gemini-3.5-flash-lite,gemini-3.6-flash,gemini-3.8-flash")
    .split(",")
    .map((item) => item.trim())
    .filter(Boolean)
    .slice(0, 5);
  let lastStatus = 0;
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
    if (response.ok) {
      const data = await response.json() as Record<string, unknown>;
      const text = extractText(data);
      if (!text) {
        return fail(502, "empty_ai_response", "لم ترجع خدمة الذكاء بنتيجة واضحة.");
      }
      return json({ ok: true, text, model });
    }
    if (![404, 429, 503].includes(response.status)) break;
  }
  return fail(
    lastStatus === 429 ? 429 : 502,
    "ai_unavailable",
    "خدمة الذكاء مشغولة أو غير متاحة مؤقتًا. حاول بعد قليل.",
  );
});

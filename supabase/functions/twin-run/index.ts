import {
  cleanNumber,
  cleanText,
  db,
  HttpError,
  isAdmin,
  isCron,
  isUuid,
  json,
  readJson,
  requireUser,
  serve,
} from "../_shared/hasad.ts";

serve(async (req) => {
  const cron = isCron(req);
  const user = cron ? null : await requireUser(req);
  const body = await readJson(req);
  const scenarioId = cleanText(body.scenario_id, 80);
  const query = isUuid(scenarioId)
    ? `select=*&id=eq.${scenarioId}&limit=1`
    : "select=*&status=eq.queued&order=queued_at.asc&limit=1";
  const scenario = await db.one("twin_scenarios", query);
  if (!scenario) return json({ ok: true, processed: 0, message: "لا توجد سيناريوهات منتظرة." });
  const ownerId = String(scenario.owner_id);
  if (user && ownerId !== user.id && !(await isAdmin(user.id))) {
    throw new HttpError(403, "forbidden", "هذا السيناريو لا يخص حسابك.");
  }
  const id = String(scenario.id);
  await db.update("twin_scenarios", `id=eq.${id}`, {
    status: "running",
    error_message: null,
  });
  try {
    const inputs = scenario.inputs && typeof scenario.inputs === "object"
      ? scenario.inputs as Record<string, unknown>
      : {};
    const temperature = cleanNumber(inputs.temperature_c ?? inputs.temperature);
    const rain = cleanNumber(inputs.rain_mm ?? inputs.rainfall_mm);
    const wind = cleanNumber(inputs.wind_kmh ?? inputs.wind_speed_kmh);
    const humidity = cleanNumber(inputs.humidity_pct);
    if (temperature === null && rain === null && wind === null && humidity === null) {
      throw new Error("missing scenario inputs");
    }
    const risks: Array<{ type: string; level: string; reason: string }> = [];
    if (temperature !== null && temperature <= 5) {
      risks.push({ type: "frost", level: "high", reason: "حرارة منخفضة قد تضر الشتلات الحساسة." });
    }
    if (temperature !== null && temperature >= 40) {
      risks.push({ type: "heat", level: "high", reason: "حرارة مرتفعة ترفع فقد الماء." });
    }
    if (rain !== null && rain >= 20) {
      risks.push({ type: "rain", level: "medium", reason: "مطر غزير قد يؤثر في الصرف والعمليات." });
    }
    if (wind !== null && wind >= 30) {
      risks.push({ type: "wind", level: "medium", reason: "رياح قوية؛ أجل الرش وراجع التدعيم." });
    }
    if (humidity !== null && humidity >= 85) {
      risks.push({ type: "humidity", level: "medium", reason: "رطوبة مرتفعة قد تساعد بعض الأمراض الفطرية." });
    }
    const results = {
      model: "hasad-qualitative-twin-v1",
      calibrated: false,
      risks,
      overall_level: risks.some((risk) => risk.level === "high")
        ? "high"
        : risks.length
        ? "medium"
        : "low",
      assumptions: cleanText(scenario.assumptions, 4000) ||
        "تقدير نوعي من مدخلات المستخدم فقط، وليس قياسًا ميدانيًا أو نموذج محصول معايرًا.",
      inputs_used: { temperature, rain, wind, humidity },
      generated_at: new Date().toISOString(),
    };
    await db.update("twin_scenarios", `id=eq.${id}`, {
      status: "completed",
      results,
      finished_at: new Date().toISOString(),
    });
    return json({ ok: true, processed: 1, scenario_id: id, results });
  } catch {
    await db.update("twin_scenarios", `id=eq.${id}`, {
      status: "failed",
      error_message: "مدخلات السيناريو ناقصة أو غير صالحة.",
      finished_at: new Date().toISOString(),
    });
    return json({
      ok: false,
      processed: 1,
      scenario_id: id,
      code: "invalid_inputs",
      message: "مدخلات السيناريو ناقصة أو غير صالحة.",
    }, 422);
  }
});

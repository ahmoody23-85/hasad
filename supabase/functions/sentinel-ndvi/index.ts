import {
  cleanNumber,
  cleanText,
  db,
  env,
  fail,
  HttpError,
  isAdmin,
  isCron,
  isUuid,
  json,
  readJson,
  requireUser,
  serve,
} from "../_shared/hasad.ts";

// محوّل مزود صريح: لا نخترع NDVI. عند اختيار Copernicus/Sentinel Hub أو
// مزود آخر، اضبط SENTINEL_NDVI_ENDPOINT وSENTINEL_API_KEY على الخادم.
// العقد المتوقع من المزود:
// POST {boundary_geojson, from, to, max_cloud_cover_pct}
// -> {scene_id, acquired_at, cloud_cover_pct, ndvi_mean, ndvi_min,
//     ndvi_max, ndwi_mean, evi_mean, source_url}
// أو {status:"no_clear_scene", acquired_at, cloud_cover_pct}
serve(async (req) => {
  const cron = isCron(req);
  const user = cron ? null : await requireUser(req);
  const endpoint = env("SENTINEL_NDVI_ENDPOINT");
  const apiKey = env("SENTINEL_API_KEY");
  if (!endpoint || !apiKey) {
    return fail(
      503,
      "sentinel_not_configured",
      "الاستشعار عن بعد غير مهيأ بمزود وحساب معتمدين بعد؛ لن تُعرض قيمة NDVI مخترعة.",
    );
  }
  const body = await readJson(req, 2_000_000);
  const plotId = cleanText(body.plot_id, 80);
  if (!isUuid(plotId)) {
    throw new HttpError(400, "plot_required", "اختر قطعة أرض صالحة.");
  }
  const plot = await db.one(
    "land_plots",
    `select=id,owner_id,boundary_geojson&id=eq.${plotId}&limit=1`,
  );
  if (!plot) throw new HttpError(404, "plot_not_found", "قطعة الأرض غير موجودة.");
  const ownerId = String(plot.owner_id);
  if (user && ownerId !== user.id && !(await isAdmin(user.id))) {
    throw new HttpError(403, "forbidden", "هذه القطعة لا تخص حسابك.");
  }
  if (!plot.boundary_geojson) {
    throw new HttpError(
      422,
      "boundary_missing",
      "حدود القطعة غير مرسومة؛ لا يمكن حساب NDVI دون حدود حقيقية.",
    );
  }
  const to = cleanText(body.to, 40) || new Date().toISOString();
  const from = cleanText(body.from, 40) ||
    new Date(Date.now() - 30 * 86_400_000).toISOString();
  const maxCloud = Math.min(
    100,
    Math.max(0, cleanNumber(body.max_cloud_cover_pct) ?? 30),
  );
  const response = await fetch(endpoint, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${apiKey}`,
    },
    body: JSON.stringify({
      boundary_geojson: plot.boundary_geojson,
      from,
      to,
      max_cloud_cover_pct: maxCloud,
    }),
    signal: AbortSignal.timeout(90_000),
  });
  if (!response.ok) {
    throw new HttpError(502, "sentinel_unavailable", "تعذر جلب مشهد Sentinel الآن.");
  }
  const data = await response.json() as Record<string, unknown>;
  const acquiredAt = cleanText(data.acquired_at, 80);
  if (!acquiredAt || Number.isNaN(Date.parse(acquiredAt))) {
    throw new HttpError(502, "sentinel_invalid", "رجع المزود ببيانات ناقصة.");
  }
  const cloud = cleanNumber(data.cloud_cover_pct);
  const noClear = data.status === "no_clear_scene" ||
    (cloud !== null && cloud > maxCloud);
  const ndvi = cleanNumber(data.ndvi_mean);
  if (!noClear && (ndvi === null || ndvi < -1 || ndvi > 1)) {
    throw new HttpError(502, "sentinel_invalid", "قيمة NDVI من المزود غير صالحة.");
  }
  const inserted = await db.insert("satellite_observations", {
    plot_id: plotId,
    owner_id: ownerId,
    provider: "sentinel-2",
    scene_id: cleanText(data.scene_id, 200) || null,
    acquired_at: new Date(acquiredAt).toISOString(),
    cloud_cover_pct: cloud,
    ndvi_mean: noClear ? null : ndvi,
    ndvi_min: noClear ? null : cleanNumber(data.ndvi_min),
    ndvi_max: noClear ? null : cleanNumber(data.ndvi_max),
    ndwi_mean: noClear ? null : cleanNumber(data.ndwi_mean),
    evi_mean: noClear ? null : cleanNumber(data.evi_mean),
    source_url: cleanText(data.source_url, 1000) || null,
    processing_status: noClear ? "no_clear_scene" : "completed",
    processing_notes: noClear
      ? "لا يوجد مشهد واضح ضمن حد الغيوم المعلن."
      : "قيمة مزود Sentinel-2 كما وردت، مع تاريخ المشهد ونسبة الغيوم.",
    metadata: { from, to, max_cloud_cover_pct: maxCloud },
  });
  return json({
    ok: true,
    status: noClear ? "no_clear_scene" : "completed",
    observation: inserted[0] ?? null,
  });
});

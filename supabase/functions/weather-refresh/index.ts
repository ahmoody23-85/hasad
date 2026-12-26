import {
  cleanNumber,
  cleanText,
  db,
  HttpError,
  isAdmin,
  isCron,
  isUuid,
  json,
  rateLimit,
  readJson,
  requireUser,
  serve,
} from "../_shared/hasad.ts";

serve(async (req) => {
  const cron = isCron(req);
  const user = cron ? null : await requireUser(req);
  if (user) await rateLimit(user.id, "weather-refresh", 30, 60);
  const body = await readJson(req);
  const farmId = cleanText(body.farm_id, 80);
  const plotId = cleanText(body.plot_id, 80);
  if (!isUuid(farmId) && !isUuid(plotId)) {
    throw new HttpError(400, "location_required", "اختر مزرعة أو قطعة أرض.");
  }
  let ownerId = "";
  let latitude: number | null = null;
  let longitude: number | null = null;
  if (isUuid(plotId)) {
    const plot = await db.one(
      "land_plots",
      `select=id,owner_id,centroid_latitude,centroid_longitude&id=eq.${plotId}&limit=1`,
    );
    if (!plot) throw new HttpError(404, "plot_not_found", "قطعة الأرض غير موجودة.");
    ownerId = String(plot.owner_id);
    latitude = cleanNumber(plot.centroid_latitude);
    longitude = cleanNumber(plot.centroid_longitude);
  } else {
    const farm = await db.one(
      "farms",
      `select=id,owner_id,latitude,longitude&id=eq.${farmId}&limit=1`,
    );
    if (!farm) throw new HttpError(404, "farm_not_found", "المزرعة غير موجودة.");
    ownerId = String(farm.owner_id);
    latitude = cleanNumber(farm.latitude);
    longitude = cleanNumber(farm.longitude);
  }
  if (user && ownerId !== user.id && !(await isAdmin(user.id))) {
    throw new HttpError(403, "forbidden", "هذا الموقع لا يخص حسابك.");
  }
  if (latitude === null || longitude === null) {
    throw new HttpError(
      422,
      "coordinates_missing",
      "لا توجد إحداثيات موثقة لهذا الموقع؛ لن نخترع موقعًا.",
    );
  }
  const url = new URL("https://api.open-meteo.com/v1/forecast");
  url.searchParams.set("latitude", String(latitude));
  url.searchParams.set("longitude", String(longitude));
  url.searchParams.set(
    "hourly",
    "temperature_2m,relative_humidity_2m,precipitation,wind_speed_10m,et0_fao_evapotranspiration",
  );
  url.searchParams.set("forecast_days", "3");
  url.searchParams.set("timezone", "Africa/Cairo");
  const response = await fetch(url, { signal: AbortSignal.timeout(30_000) });
  if (!response.ok) {
    throw new HttpError(502, "weather_unavailable", "تعذر جلب الطقس الآن.");
  }
  const data = await response.json() as Record<string, unknown>;
  const hourly = data.hourly as Record<string, unknown> | undefined;
  const times = Array.isArray(hourly?.time) ? hourly.time : [];
  const pick = (name: string, index: number) => {
    const values = hourly?.[name];
    return Array.isArray(values) ? cleanNumber(values[index]) : null;
  };
  const rows = times.slice(0, 72).map((time, index) => ({
    owner_id: ownerId,
    farm_id: isUuid(farmId) ? farmId : null,
    plot_id: isUuid(plotId) ? plotId : null,
    source_name: "Open-Meteo",
    source_url: "https://open-meteo.com/",
    kind: "forecast",
    observed_at: new Date().toISOString(),
    forecast_for: new Date(String(time)).toISOString(),
    temperature_c: pick("temperature_2m", index),
    humidity_pct: pick("relative_humidity_2m", index),
    rainfall_mm: pick("precipitation", index),
    wind_speed_kmh: pick("wind_speed_10m", index),
    et0_mm: pick("et0_fao_evapotranspiration", index),
    metadata: {
      attribution: "Weather data by Open-Meteo, CC BY 4.0",
      timezone: data.timezone ?? "Africa/Cairo",
    },
  }));
  if (!rows.length) {
    throw new HttpError(502, "weather_empty", "لم يرجع مزود الطقس ببيانات.");
  }
  await db.insert("weather_observations", rows);
  return json({
    ok: true,
    source: "Open-Meteo",
    attribution: "Weather data by Open-Meteo, CC BY 4.0",
    inserted: rows.length,
    fetched_at: new Date().toISOString(),
  });
});

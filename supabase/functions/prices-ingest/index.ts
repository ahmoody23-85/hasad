import {
  cleanNumber,
  cleanText,
  db,
  env,
  HttpError,
  json,
  readJson,
  requireAdminOrCron,
  serve,
} from "../_shared/hasad.ts";

serve(async (req) => {
  const { user } = await requireAdminOrCron(req);
  const body = await readJson(req, 2_000_000);
  const observations = Array.isArray(body.observations)
    ? body.observations.slice(0, 200)
    : [];
  if (!observations.length) {
    throw new HttpError(
      400,
      "observations_required",
      "أرسل أرصاد أسعار موثقة بالمصدر والتاريخ والوحدة والسوق.",
    );
  }
  const trusted = new Set(
    env("PRICES_TRUSTED_SOURCE_NAMES")
      .split(",")
      .map((item) => item.trim())
      .filter(Boolean),
  );
  const rows: Record<string, unknown>[] = [];
  for (const raw of observations) {
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) continue;
    const item = raw as Record<string, unknown>;
    const product = cleanText(item.product_name ?? item.product, 160);
    const market = cleanText(item.market_name ?? item.market, 160);
    const governorate = cleanText(item.governorate, 80);
    const source = cleanText(item.source_name ?? item.source, 200);
    const sourceUrl = cleanText(item.source_url, 1000);
    const sourceType = cleanText(item.source_type, 40) || "market";
    const observed = cleanText(item.observed_at, 80);
    const min = cleanNumber(item.price_min);
    const max = cleanNumber(item.price_max) ?? min;
    const unit = cleanText(item.unit, 40);
    if (
      !product || !market || !governorate || source.length < 2 ||
      min === null || max === null || min <= 0 || max < min ||
      !observed || Number.isNaN(Date.parse(observed)) ||
      Date.parse(observed) > Date.now() + 86_400_000 ||
      !["kg", "ton", "ardab", "sack", "bag", "crate", "piece", "feddan", "liter", "other"]
        .includes(unit) ||
      (sourceUrl && !/^https?:\/\//.test(sourceUrl))
    ) {
      throw new HttpError(
        422,
        "invalid_price_observation",
        "كل سعر يحتاج منتجًا وسوقًا ومحافظة ومصدرًا وتاريخ رصد ووحدة وقيمة صالحة.",
      );
    }
    const verified = sourceType === "official" && trusted.has(source);
    rows.push({
      product_name: product,
      product_type: cleanText(item.product_type, 40) || "crop",
      market_name: market,
      governorate,
      center: cleanText(item.center, 120) || null,
      price_min: min,
      price_max: max,
      price_avg: cleanNumber(item.price_avg),
      currency: cleanText(item.currency, 3) || "EGP",
      unit,
      unit_label: cleanText(item.unit_label, 80) || null,
      unit_quantity: cleanNumber(item.unit_quantity) ?? 1,
      source_name: source,
      source_url: sourceUrl || null,
      source_type: [
          "official",
          "market",
          "factory",
          "company",
          "cooperative",
          "field_report",
        ].includes(sourceType)
        ? sourceType
        : "market",
      observed_at: new Date(observed).toISOString(),
      published_at: cleanText(item.published_at, 80)
        ? new Date(cleanText(item.published_at, 80)).toISOString()
        : null,
      verification_status: verified ? "verified" : "pending",
      submitted_by: user?.id ?? null,
      verified_by: verified ? user?.id ?? null : null,
      verified_at: verified ? new Date().toISOString() : null,
      client_observation_id: cleanText(item.client_observation_id, 128) || null,
      notes: cleanText(item.notes, 2000) || null,
    });
  }
  const inserted = await db.insert("price_observations", rows);
  return json({
    ok: true,
    inserted: inserted.length,
    verified: rows.filter((row) => row.verification_status === "verified").length,
    pending: rows.filter((row) => row.verification_status === "pending").length,
  });
});

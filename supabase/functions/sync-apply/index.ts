import {
  cleanNumber,
  cleanText,
  db,
  HttpError,
  isAdmin,
  isCron,
  json,
  readJson,
  requireUser,
  sanitize,
  serve,
} from "../_shared/hasad.ts";

type Row = Record<string, unknown>;

function payloadOf(row: Row): Row {
  const payload = row.payload;
  return payload && typeof payload === "object" && !Array.isArray(payload)
    ? sanitize(payload) as Row
    : {};
}

function unitCode(value: unknown): { unit: string; label: string | null } {
  const unit = cleanText(value, 40);
  const map: Record<string, string> = {
    "كيلو": "kg",
    "كجم": "kg",
    kg: "kg",
    "طن": "ton",
    ton: "ton",
    "أردب": "ardab",
    ardab: "ardab",
    "شيكارة": "sack",
    sack: "sack",
    "قفص": "crate",
    crate: "crate",
    "حبة": "piece",
    piece: "piece",
    "فدان": "feddan",
    feddan: "feddan",
    "لتر": "liter",
    liter: "liter",
  };
  return map[unit]
    ? { unit: map[unit], label: unit }
    : { unit: "other", label: unit || "وحدة أخرى" };
}

async function applyRow(row: Row): Promise<void> {
  const ownerId = String(row.owner_id);
  const kind = String(row.kind);
  const payload = payloadOf(row);
  const clientId = cleanText(
    payload.client_id ?? payload.id ?? row.client_event_id,
    128,
  ) || null;

  if (kind === "history_event" || kind === "event") {
    await db.insert("history_events", {
      owner_id: ownerId,
      client_event_id: clientId,
      event_type: cleanText(payload.type ?? payload.event_type, 80) || "event",
      title: cleanText(payload.title, 200) || "حدث من التطبيق",
      description: cleanText(payload.description ?? payload.body, 4000) || null,
      source: "sync",
      event_date: cleanText(payload.created_at ?? row.client_created_at, 80) ||
        new Date().toISOString(),
      metadata: sanitize(payload.metadata ?? {}),
    });
    return;
  }

  if (kind === "community_question") {
    const title = cleanText(payload.title, 180);
    const body = cleanText(payload.body, 4000);
    if (title.length < 8 || body.length < 20) {
      throw new Error("invalid community question");
    }
    await db.insert("community_questions", {
      author_id: ownerId,
      client_question_id: clientId,
      title,
      body,
      category: [
          "أمراض وآفات",
          "ري وتسميد",
          "تربة",
          "حصاد وتسويق",
          "عام",
        ].includes(cleanText(payload.category, 40))
        ? cleanText(payload.category, 40)
        : "عام",
      crop_name: cleanText(payload.crop ?? payload.crop_name, 120) || null,
      center: cleanText(payload.center, 120) || null,
      governorate: cleanText(payload.governorate, 80) || null,
      status: "pending_review",
    });
    return;
  }

  if (kind === "price_observation") {
    const product = cleanText(payload.product ?? payload.product_name, 160);
    const market = cleanText(payload.market ?? payload.market_name, 160);
    const governorate = cleanText(payload.governorate, 80);
    const source = cleanText(payload.source ?? payload.source_name, 200);
    const min = cleanNumber(payload.price_min ?? payload.priceMin);
    const max = cleanNumber(payload.price_max ?? payload.priceMax) ?? min;
    const observed = cleanText(payload.observed_at ?? payload.observedAt, 80);
    if (
      !product || !market || !governorate || source.length < 2 ||
      min === null || max === null || min <= 0 || max < min ||
      !observed || Number.isNaN(Date.parse(observed)) ||
      Date.parse(observed) > Date.now() + 86_400_000
    ) {
      throw new Error("invalid price observation");
    }
    const unit = unitCode(payload.unit);
    await db.insert("price_observations", {
      product_name: product,
      market_name: market,
      governorate,
      center: cleanText(payload.center, 120) || null,
      price_min: min,
      price_max: max,
      unit: unit.unit,
      unit_label: unit.label,
      source_name: source,
      source_type: "field_report",
      observed_at: new Date(observed).toISOString(),
      verification_status: "pending",
      submitted_by: ownerId,
      client_observation_id: clientId,
      notes: cleanText(payload.notes, 2000) || null,
    });
    return;
  }

  if (kind === "plant_scan") {
    const alternatives = Array.isArray(payload.alternatives)
      ? payload.alternatives.slice(0, 2)
      : [];
    await db.insert("plant_scans", {
      owner_id: ownerId,
      client_scan_id: clientId,
      crop_name: cleanText(payload.crop_name, 160) || null,
      disease_name: cleanText(payload.disease_name, 200) || null,
      severity: cleanText(payload.severity, 40).includes("عال")
        ? "high"
        : cleanText(payload.severity, 40).includes("متوسط")
        ? "medium"
        : cleanText(payload.severity, 40).includes("منخفض")
        ? "low"
        : payload.is_healthy === true
        ? "none"
        : "unknown",
      confidence: cleanNumber(payload.confidence),
      treatment: Array.isArray(payload.treatment_steps)
        ? payload.treatment_steps.map((item) => cleanText(item, 500)).join("\n")
        : cleanText(payload.treatment, 4000) || null,
      prevention: cleanText(payload.prevention_tip ?? payload.prevention, 2000) || null,
      alternatives,
      needs_clearer_photo: payload.needs_clearer_photo === true,
      notes: cleanText(payload.note ?? payload.notes, 4000) || null,
      status: "completed",
    });
    return;
  }

  if (kind === "farm_task" || kind === "task") {
    const title = cleanText(payload.title, 200);
    if (!title) throw new Error("invalid farm task");
    const type = cleanText(payload.type ?? payload.task_type, 40);
    await db.insert("farm_tasks", {
      owner_id: ownerId,
      client_task_id: clientId,
      task_type: [
          "irrigation",
          "fertilization",
          "scan",
          "treatment",
          "harvest",
          "planting",
          "pruning",
          "other",
        ].includes(type)
        ? type
        : "other",
      title,
      description: cleanText(payload.description, 2000) || null,
      due_date: cleanText(payload.due_date ?? payload.date, 20) || null,
      completed_at: payload.done === true ? new Date().toISOString() : null,
    });
    return;
  }

  if (kind === "crop_offer") {
    const crop = cleanText(payload.crop_name ?? payload.crop, 160);
    const quantity = cleanNumber(payload.quantity);
    const governorate = cleanText(payload.governorate, 80);
    if (!crop || quantity === null || quantity <= 0 || !governorate) {
      throw new Error("invalid crop offer");
    }
    const unit = unitCode(payload.unit);
    await db.insert("crop_offers", {
      seller_id: ownerId,
      client_offer_id: clientId,
      crop_name: crop,
      quantity,
      unit: unit.unit === "liter" ? "other" : unit.unit,
      unit_label: unit.label,
      price_per_unit: cleanNumber(payload.price_per_unit ?? payload.price),
      governorate,
      center: cleanText(payload.center, 120) || null,
      description: cleanText(payload.description, 4000) || null,
      status: "draft",
    });
    return;
  }

  if (kind === "pest_report") {
    const crop = cleanText(payload.crop_name ?? payload.crop, 160);
    const pest = cleanText(payload.pest_or_disease ?? payload.disease_name, 200);
    const governorate = cleanText(payload.governorate, 80);
    if (!crop || !pest || !governorate) throw new Error("invalid pest report");
    await db.insert("pest_reports", {
      reporter_id: ownerId,
      crop_name: crop,
      pest_or_disease: pest,
      severity: "unknown",
      governorate,
      center: cleanText(payload.center, 120) || null,
      share_anonymously: payload.share_anonymously !== false,
      notes: cleanText(payload.notes, 2000) || null,
    });
    return;
  }

  throw new HttpError(
    422,
    "unsupported_sync_kind",
    `نوع المزامنة ${kind} يحتاج ربطًا صريحًا قبل تطبيقه.`,
  );
}

serve(async (req) => {
  const cron = isCron(req);
  const user = cron ? null : await requireUser(req);
  const body = await readJson(req);
  const limit = Math.min(50, Math.max(1, Math.floor(cleanNumber(body.limit) ?? 25)));
  let query =
    `select=*&status=in.(pending,failed)&order=received_at.asc&limit=${limit}`;
  if (user && !(await isAdmin(user.id))) {
    query += `&owner_id=eq.${user.id}`;
  }
  const rows = await db.select<Row[]>("sync_outbox", query);
  let applied = 0;
  let failed = 0;
  let conflict = 0;
  for (const row of rows) {
    const id = String(row.id);
    const attempts = (cleanNumber(row.attempts) ?? 0) + 1;
    await db.update("sync_outbox", `id=eq.${id}`, {
      status: "processing",
      attempts,
    });
    try {
      await applyRow(row);
      await db.update("sync_outbox", `id=eq.${id}`, {
        status: "applied",
        applied_at: new Date().toISOString(),
        last_error: null,
      });
      applied++;
    } catch (error) {
      const message = error instanceof Error ? error.message : "sync failed";
      const duplicate = /duplicate|unique|23505/i.test(message);
      const unsupported = error instanceof HttpError &&
        error.code === "unsupported_sync_kind";
      await db.update("sync_outbox", `id=eq.${id}`, {
        status: duplicate ? "applied" : unsupported ? "conflict" : "failed",
        applied_at: duplicate ? new Date().toISOString() : null,
        last_error: duplicate ? null : message.slice(0, 500),
      });
      if (duplicate) applied++;
      else if (unsupported) conflict++;
      else failed++;
    }
  }
  return json({ ok: true, processed: rows.length, applied, failed, conflict });
});

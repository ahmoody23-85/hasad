import {
  cleanText,
  db,
  HttpError,
  isUuid,
  json,
  readJson,
  requireAdmin,
  serve,
} from "../_shared/hasad.ts";

serve(async (req) => {
  const admin = await requireAdmin(req);
  const body = await readJson(req);
  const targetType = cleanText(body.target_type, 60);
  const targetId = cleanText(body.target_id, 80);
  const action = cleanText(body.action, 40);
  const note = cleanText(body.note, 2000);
  if (!isUuid(targetId)) {
    throw new HttpError(400, "invalid_target", "معرّف العنصر غير صالح.");
  }
  const now = new Date().toISOString();
  let table = "";
  let update: Record<string, unknown> = {};
  let notifyUser = "";
  let title = "تحديث من مجتمع حصاد";

  if (targetType === "community_question") {
    table = "community_questions";
    const row = await db.one(table, `select=id,author_id&id=eq.${targetId}&limit=1`);
    if (!row) throw new HttpError(404, "not_found", "السؤال غير موجود.");
    notifyUser = String(row.author_id);
    if (action === "approve") {
      update = { status: "approved", approved_by: admin.id, approved_at: now, moderation_reasons: [] };
      title = "تم اعتماد سؤالك";
    } else if (action === "reject") {
      update = { status: "rejected", moderation_reasons: note ? [note] : [] };
      title = "لم يُعتمد سؤالك";
    } else if (action === "needs_edit") {
      update = { status: "needs_edit", moderation_reasons: note ? [note] : [] };
      title = "سؤالك يحتاج تعديلًا";
    } else if (action === "resolve") {
      update = { status: "resolved", resolved_at: now };
    } else if (action === "close") {
      update = { status: "closed" };
    }
  } else if (targetType === "community_answer") {
    table = "community_answers";
    const row = await db.one(table, `select=id,author_id&id=eq.${targetId}&limit=1`);
    if (!row) throw new HttpError(404, "not_found", "الإجابة غير موجودة.");
    notifyUser = String(row.author_id);
    const expert = await db.rpc<boolean>("is_verified_expert", {
      p_user_id: notifyUser,
    }).catch(() => false);
    if (action === "approve") {
      update = {
        status: "approved",
        reviewed_by: admin.id,
        reviewed_at: now,
        moderation_reasons: [],
        is_expert_answer: expert === true,
      };
      title = "تم اعتماد إجابتك";
    } else if (action === "reject") {
      update = { status: "rejected", reviewed_by: admin.id, reviewed_at: now, moderation_reasons: note ? [note] : [] };
    } else if (action === "needs_edit") {
      update = { status: "needs_edit", reviewed_by: admin.id, reviewed_at: now, moderation_reasons: note ? [note] : [] };
    }
  } else if (targetType === "price_observation") {
    table = "price_observations";
    const row = await db.one(table, `select=id,submitted_by&id=eq.${targetId}&limit=1`);
    if (!row) throw new HttpError(404, "not_found", "رصد السعر غير موجود.");
    notifyUser = cleanText(row.submitted_by, 80);
    if (action === "approve") {
      update = { verification_status: "verified", verified_by: admin.id, verified_at: now };
      title = "تم اعتماد رصد السعر";
    } else if (action === "reject") {
      update = { verification_status: "rejected", verified_by: admin.id, verified_at: now };
    }
  } else if (targetType === "expert_verification") {
    table = "expert_verifications";
    const row = await db.one(table, `select=user_id&user_id=eq.${targetId}&limit=1`);
    if (!row) throw new HttpError(404, "not_found", "طلب الخبير غير موجود.");
    notifyUser = targetId;
    if (action === "verify") {
      update = { status: "verified", reviewed_by: admin.id, reviewed_at: now };
      title = "تم اعتمادك خبيرًا في حصاد";
    } else if (action === "reject") {
      update = { status: "rejected", reviewed_by: admin.id, reviewed_at: now };
    } else if (action === "suspend") {
      update = { status: "suspended", reviewed_by: admin.id, reviewed_at: now };
    }
  } else if (targetType === "community_report") {
    table = "community_reports";
    const row = await db.one(table, `select=id,reporter_id&id=eq.${targetId}&limit=1`);
    if (!row) throw new HttpError(404, "not_found", "البلاغ غير موجود.");
    notifyUser = String(row.reporter_id);
    if (action === "resolve") {
      update = { status: "resolved", reviewed_by: admin.id, reviewed_at: now };
    } else if (action === "dismiss") {
      update = { status: "dismissed", reviewed_by: admin.id, reviewed_at: now };
    }
  } else {
    throw new HttpError(400, "invalid_target_type", "نوع عنصر الإشراف غير مدعوم.");
  }

  if (!Object.keys(update).length) {
    throw new HttpError(400, "invalid_action", "إجراء الإشراف غير صالح لهذا العنصر.");
  }
  const key = targetType === "expert_verification" ? "user_id" : "id";
  const updated = await db.update(table, `${key}=eq.${targetId}`, update);
  await db.insert("moderation_actions", {
    moderator_id: admin.id,
    target_type: targetType,
    target_id: targetId,
    action,
    note: note || null,
  });
  if (isUuid(notifyUser)) {
    await db.insert("notifications", {
      user_id: notifyUser,
      notification_type: "moderation",
      title,
      body: note || "راجع حالة العنصر داخل التطبيق.",
      entity_type: targetType,
      entity_id: targetId,
      data: { action },
    }).catch(() => undefined);
  }
  return json({ ok: true, updated: updated[0] ?? null });
});

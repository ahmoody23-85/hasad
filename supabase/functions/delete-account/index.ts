import {
  cleanText,
  db,
  deleteUserStoragePrefix,
  fail,
  HttpError,
  isAdmin,
  isUuid,
  json,
  readJson,
  requireUser,
  serve,
  serviceKey,
  supabaseUrl,
} from "../_shared/hasad.ts";

serve(async (req) => {
  const caller = await requireUser(req);
  const body = await readJson(req);
  const targetId = cleanText(body.user_id, 80) || caller.id;
  if (!isUuid(targetId)) {
    throw new HttpError(400, "invalid_user", "معرّف المستخدم غير صالح.");
  }
  if (targetId !== caller.id && !(await isAdmin(caller.id))) {
    throw new HttpError(403, "forbidden", "لا يمكنك حذف حساب مستخدم آخر.");
  }
  if (body.confirm !== "DELETE") {
    throw new HttpError(
      400,
      "confirmation_required",
      "يلزم تأكيد صريح لحذف الحساب.",
    );
  }
  const request = await db.one(
    "account_deletion_requests",
    `select=id,status,owner_id&owner_id=eq.${targetId}` +
      `&status=in.(pending,processing)&order=requested_at.asc&limit=1`,
  );
  if (!request) {
    return fail(
      409,
      "deletion_request_missing",
      "لا يوجد طلب حذف معلّق لهذا الحساب.",
    );
  }
  const requestId = String(request.id);
  await db.update(
    "account_deletion_requests",
    `id=eq.${requestId}`,
    { status: "processing" },
  );
  try {
    const deletedFiles = await deleteUserStoragePrefix(targetId);
    // حذف auth.users يفعّل cascade في الجداول الخاصة، ويحوّل مراجع العقود
    // القائمة إلى null وفق schema حتى لا تختفي سجلات الطرف الآخر.
    const response = await fetch(
      `${supabaseUrl()}/auth/v1/admin/users/${targetId}`,
      {
        method: "DELETE",
        headers: {
          apikey: serviceKey(),
          Authorization: `Bearer ${serviceKey()}`,
        },
      },
    );
    if (!response.ok && response.status !== 404) {
      throw new Error(`auth delete failed: ${response.status}`);
    }
    return json({
      ok: true,
      status: "completed",
      request_id: requestId,
      deleted_files: deletedFiles,
    });
  } catch (error) {
    await db.update(
      "account_deletion_requests",
      `id=eq.${requestId}`,
      {
        status: "pending",
        resolution_note: "تعذر إتمام الحذف مؤقتًا وسيعاد المحاولة.",
      },
    ).catch(() => undefined);
    throw error;
  }
});

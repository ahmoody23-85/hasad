import {
  cleanText,
  db,
  HttpError,
  isUuid,
  json,
  readJson,
  requireAdmin,
  serve,
  storageRequest,
} from "../_shared/hasad.ts";

serve(async (req) => {
  const admin = await requireAdmin(req);
  const body = await readJson(req);
  const assetId = cleanText(body.asset_id, 80);
  const targetBucket = cleanText(body.target_bucket, 80) || "public-media";
  if (!isUuid(assetId)) {
    throw new HttpError(400, "invalid_asset", "معرّف الصورة غير صالح.");
  }
  if (!["public-media", "plant-library"].includes(targetBucket)) {
    throw new HttpError(400, "invalid_bucket", "وجهة النشر غير مسموحة.");
  }
  const asset = await db.one(
    "media_assets",
    `select=*&id=eq.${assetId}&limit=1`,
  );
  if (!asset) throw new HttpError(404, "asset_not_found", "الصورة غير موجودة.");
  if (asset.moderation_status !== "approved") {
    throw new HttpError(409, "not_approved", "الصورة لم تُعتمد بعد.");
  }
  if (!cleanText(asset.license, 120) || !cleanText(asset.source_url, 1000)) {
    throw new HttpError(
      422,
      "license_source_required",
      "لا تُنشر صورة دون مصدر وترخيص موثقين.",
    );
  }
  if (asset.contains_people === true && asset.consent_confirmed !== true) {
    throw new HttpError(
      422,
      "consent_required",
      "الصورة تحتوي أشخاصًا ولا توجد موافقة مؤكدة.",
    );
  }
  const sourceBucket = String(asset.bucket);
  const sourcePath = String(asset.storage_path);
  const targetPath = cleanText(body.target_path, 1024) ||
    sourcePath.replace(/^approved\//, "");
  if (sourceBucket !== targetBucket || sourcePath !== targetPath) {
    const response = await storageRequest("object/copy", {
      method: "POST",
      body: JSON.stringify({
        bucketId: sourceBucket,
        sourceKey: sourcePath,
        destinationBucket: targetBucket,
        destinationKey: targetPath,
      }),
    });
    if (!response.ok && response.status !== 409) {
      throw new HttpError(
        502,
        "storage_copy_failed",
        "تعذر نسخ الصورة المعتمدة إلى وجهة النشر.",
      );
    }
  }
  const updated = await db.update("media_assets", `id=eq.${assetId}`, {
    bucket: targetBucket,
    storage_path: targetPath,
    is_public: true,
    moderated_by: admin.id,
    moderated_at: new Date().toISOString(),
  });
  await db.insert("moderation_actions", {
    moderator_id: admin.id,
    target_type: "media_asset",
    target_id: assetId,
    action: "approve",
    note: `نُشرت إلى ${targetBucket}/${targetPath}`,
  });
  return json({ ok: true, asset: updated[0] ?? null });
});

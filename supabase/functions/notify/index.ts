import {
  cleanText,
  db,
  env,
  HttpError,
  isUuid,
  json,
  readJson,
  requireAdminOrCron,
  sanitize,
  serve,
} from "../_shared/hasad.ts";

function base64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
}

async function fcmAccessToken(): Promise<{ token: string; projectId: string } | null> {
  const raw = env("FCM_SERVICE_ACCOUNT_JSON");
  if (!raw) return null;
  let account: Record<string, unknown>;
  try {
    account = JSON.parse(raw);
  } catch {
    throw new Error("invalid FCM service account JSON");
  }
  const projectId = cleanText(account.project_id, 200);
  const clientEmail = cleanText(account.client_email, 300);
  const privateKey = cleanText(account.private_key, 10000).replaceAll("\\n", "\n");
  if (!projectId || !clientEmail || !privateKey) {
    throw new Error("incomplete FCM service account");
  }
  const now = Math.floor(Date.now() / 1000);
  const header = base64Url(new TextEncoder().encode(JSON.stringify({
    alg: "RS256",
    typ: "JWT",
  })));
  const claim = base64Url(new TextEncoder().encode(JSON.stringify({
    iss: clientEmail,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  })));
  const pem = privateKey
    .replace("-----BEGIN PRIVATE KEY-----", "")
    .replace("-----END PRIVATE KEY-----", "")
    .replace(/\s/g, "");
  const keyBytes = Uint8Array.from(atob(pem), (char) => char.charCodeAt(0));
  const key = await crypto.subtle.importKey(
    "pkcs8",
    keyBytes,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = new Uint8Array(
    await crypto.subtle.sign(
      "RSASSA-PKCS1-v1_5",
      key,
      new TextEncoder().encode(`${header}.${claim}`),
    ),
  );
  const assertion = `${header}.${claim}.${base64Url(signature)}`;
  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  if (!response.ok) throw new Error(`FCM token failed: ${response.status}`);
  const data = await response.json() as Record<string, unknown>;
  const token = cleanText(data.access_token, 5000);
  if (!token) throw new Error("FCM token missing");
  return { token, projectId };
}

serve(async (req) => {
  await requireAdminOrCron(req);
  const body = await readJson(req);
  const userId = cleanText(body.user_id, 80);
  const title = cleanText(body.title, 200);
  const text = cleanText(body.body, 2000);
  const type = cleanText(body.notification_type, 80) || "hasad";
  if (!isUuid(userId) || !title) {
    throw new HttpError(400, "invalid_notification", "المستخدم وعنوان التنبيه مطلوبان.");
  }
  const inserted = await db.insert("notifications", {
    user_id: userId,
    notification_type: type,
    title,
    body: text || null,
    entity_type: cleanText(body.entity_type, 80) || null,
    entity_id: isUuid(body.entity_id) ? body.entity_id : null,
    data: sanitize(body.data ?? {}),
  });
  const tokens = await db.select<Array<Record<string, unknown>>>(
    "push_tokens",
    `select=id,token,platform&owner_id=eq.${userId}&limit=20`,
  );
  const fcm = await fcmAccessToken().catch(() => null);
  if (!fcm) {
    return json({
      ok: true,
      notification: inserted[0] ?? null,
      push_status: "not_configured",
      push_sent: 0,
      message: "أُنشئ تنبيه داخل التطبيق؛ إشعارات الهاتف تحتاج إعداد FCM.",
    });
  }
  let sent = 0;
  let removed = 0;
  for (const row of tokens) {
    const token = cleanText(row.token, 4096);
    if (!token) continue;
    const response = await fetch(
      `https://fcm.googleapis.com/v1/projects/${fcm.projectId}/messages:send`,
      {
        method: "POST",
        headers: {
          Authorization: `Bearer ${fcm.token}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          message: {
            token,
            notification: { title, body: text },
            data: { type },
            android: { priority: "normal" },
          },
        }),
      },
    );
    if (response.ok) sent++;
    else if ([400, 404].includes(response.status)) {
      await db.delete("push_tokens", `id=eq.${String(row.id)}`).catch(() => undefined);
      removed++;
    }
  }
  return json({
    ok: true,
    notification: inserted[0] ?? null,
    push_status: "sent",
    push_sent: sent,
    tokens_removed: removed,
  });
});

// أدوات مشتركة لدوال حصاد الخادمية.
// لا تُنشر هذه الشيفرة من التطبيق؛ تعمل فقط داخل Supabase Edge Functions.
// الأسرار تأتي من بيئة الدالة، ولا تُكتب هنا أو في Git.

export const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type, x-hasad-cron-secret, x-hasad-guest-id",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json; charset=utf-8" },
  });
}

export function fail(
  status: number,
  code: string,
  message: string,
): Response {
  return json({ ok: false, code, message }, status);
}

export function env(name: string): string {
  return Deno.env.get(name)?.trim() ?? "";
}

export function supabaseUrl(): string {
  return env("SUPABASE_URL").replace(/\/$/, "");
}

export function serviceKey(): string {
  return env("SUPABASE_SERVICE_ROLE_KEY") || env("SUPABASE_SECRET_KEY");
}

export function anonKey(): string {
  return env("SUPABASE_ANON_KEY") || env("SUPABASE_PUBLISHABLE_KEY");
}

export function configured(): boolean {
  return Boolean(supabaseUrl() && serviceKey());
}

export async function readJson(
  req: Request,
  maxBytes = 1_000_000,
): Promise<Record<string, unknown>> {
  const text = await req.text();
  if (new TextEncoder().encode(text).byteLength > maxBytes) {
    throw new HttpError(413, "payload_too_large", "حجم الطلب أكبر من المسموح.");
  }
  if (!text.trim()) return {};
  try {
    const parsed = JSON.parse(text);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      throw new Error("not object");
    }
    return parsed as Record<string, unknown>;
  } catch {
    throw new HttpError(400, "invalid_json", "جسم الطلب ليس JSON صالحًا.");
  }
}

export class HttpError extends Error {
  constructor(
    public status: number,
    public code: string,
    message: string,
  ) {
    super(message);
  }
}

export function handleError(error: unknown): Response {
  if (error instanceof HttpError) {
    return fail(error.status, error.code, error.message);
  }
  console.error("hasad function error", {
    name: error instanceof Error ? error.name : typeof error,
    message: error instanceof Error ? error.message.slice(0, 300) : "unknown",
  });
  return fail(500, "server_error", "حدث خطأ خادمي. حاول مرة أخرى لاحقًا.");
}

export function cleanText(value: unknown, max = 2000): string {
  return typeof value === "string" ? value.trim().slice(0, max) : "";
}

export function cleanNumber(value: unknown): number | null {
  const number = typeof value === "number" ? value : Number(value);
  return Number.isFinite(number) ? number : null;
}

export function isUuid(value: unknown): value is string {
  return typeof value === "string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
      .test(value);
}

export function sanitize(value: unknown, depth = 0): unknown {
  if (depth > 6) return null;
  if (Array.isArray(value)) return value.slice(0, 100).map((v) => sanitize(v, depth + 1));
  if (value && typeof value === "object") {
    const sensitive =
      /(password|passwd|secret|token|api[_-]?key|authorization|service[_-]?role|refresh|access[_-]?token|phone|mobile|email)/i;
    const result: Record<string, unknown> = {};
    for (const [key, item] of Object.entries(value as Record<string, unknown>)) {
      if (!sensitive.test(key)) result[key] = sanitize(item, depth + 1);
    }
    return result;
  }
  if (typeof value === "string") return value.slice(0, 8000);
  return value;
}

type DbOptions = {
  method?: string;
  query?: string;
  body?: unknown;
  prefer?: string;
};

export class Db {
  async request<T = unknown>(table: string, options: DbOptions = {}): Promise<T> {
    if (!configured()) {
      throw new HttpError(503, "not_configured", "الخادم غير مهيأ بعد.");
    }
    const response = await fetch(
      `${supabaseUrl()}/rest/v1/${table}${options.query ? `?${options.query}` : ""}`,
      {
        method: options.method ?? "GET",
        headers: {
          apikey: serviceKey(),
          Authorization: `Bearer ${serviceKey()}`,
          "Content-Type": "application/json",
          ...(options.prefer ? { Prefer: options.prefer } : {}),
        },
        body: options.body === undefined ? undefined : JSON.stringify(options.body),
      },
    );
    const text = await response.text();
    let data: unknown = null;
    try {
      data = text ? JSON.parse(text) : null;
    } catch {
      data = text;
    }
    if (!response.ok) {
      const detail = data && typeof data === "object"
        ? JSON.stringify(data).slice(0, 500)
        : String(data ?? "").slice(0, 500);
      throw new Error(`database ${table} ${response.status}: ${detail}`);
    }
    return data as T;
  }

  select<T = Record<string, unknown>[]>(
    table: string,
    query: string,
  ): Promise<T> {
    return this.request<T>(table, { query });
  }

  async one<T = Record<string, unknown>>(
    table: string,
    query: string,
  ): Promise<T | null> {
    const rows = await this.select<T[]>(table, query);
    return Array.isArray(rows) && rows.length ? rows[0] : null;
  }

  insert<T = Record<string, unknown>>(
    table: string,
    body: Record<string, unknown> | Record<string, unknown>[],
  ): Promise<T[]> {
    return this.request<T[]>(table, {
      method: "POST",
      body,
      prefer: "return=representation",
    });
  }

  update<T = Record<string, unknown>>(
    table: string,
    query: string,
    body: Record<string, unknown>,
  ): Promise<T[]> {
    return this.request<T[]>(table, {
      method: "PATCH",
      query,
      body,
      prefer: "return=representation",
    });
  }

  delete(table: string, query: string): Promise<unknown> {
    return this.request(table, { method: "DELETE", query, prefer: "return=minimal" });
  }

  rpc<T = unknown>(name: string, body: Record<string, unknown>): Promise<T> {
    return this.request<T>(`rpc/${name}`, { method: "POST", body });
  }
}

export const db = new Db();

export type AuthUser = { id: string; email?: string; phone?: string; is_anonymous?: boolean };

export async function requireUser(req: Request): Promise<AuthUser> {
  const authorization = req.headers.get("Authorization") ?? "";
  const token = authorization.replace(/^Bearer\s+/i, "").trim();
  if (!token || !supabaseUrl()) {
    throw new HttpError(401, "unauthorized", "سجّل الدخول أولًا.");
  }
  const response = await fetch(`${supabaseUrl()}/auth/v1/user`, {
    headers: {
      apikey: anonKey() || serviceKey(),
      Authorization: `Bearer ${token}`,
    },
  });
  if (!response.ok) {
    throw new HttpError(401, "unauthorized", "انتهت الجلسة أو بيانات الدخول غير صالحة.");
  }
  const user = await response.json() as AuthUser;
  if (!isUuid(user.id)) {
    throw new HttpError(401, "unauthorized", "تعذر التحقق من المستخدم.");
  }
  return user;
}

export async function profile(userId: string): Promise<Record<string, unknown> | null> {
  return await db.one(
    "profiles",
    `select=id,role,is_active,governorate,center&id=eq.${userId}&limit=1`,
  );
}

export async function isAdmin(userId: string): Promise<boolean> {
  const row = await profile(userId);
  return row?.role === "admin" && row?.is_active === true;
}

export async function requireAdmin(req: Request): Promise<AuthUser> {
  const user = await requireUser(req);
  if (!(await isAdmin(user.id))) {
    throw new HttpError(403, "forbidden", "هذه العملية للمشرف فقط.");
  }
  return user;
}

export function isCron(req: Request): boolean {
  const expected = env("HASAD_CRON_SECRET");
  const supplied = req.headers.get("x-hasad-cron-secret") ?? "";
  return Boolean(expected && supplied && supplied === expected);
}

export async function requireAdminOrCron(
  req: Request,
): Promise<{ user: AuthUser | null; cron: boolean }> {
  if (isCron(req)) return { user: null, cron: true };
  return { user: await requireAdmin(req), cron: false };
}

export async function rateLimit(
  userId: string,
  bucket: string,
  limit: number,
  windowMinutes = 60,
): Promise<void> {
  const now = Date.now();
  const windowMs = windowMinutes * 60_000;
  const start = new Date(Math.floor(now / windowMs) * windowMs).toISOString();
  const allowed = await db.rpc<boolean>("increment_rate_limit", {
    p_user_id: userId,
    p_bucket: bucket,
    p_window_start: start,
    p_limit: limit,
  });
  if (!allowed) {
    throw new HttpError(429, "rate_limited", "وصلت لحد الاستخدام المؤقت. حاول لاحقًا.");
  }
}

export async function storageRequest(
  path: string,
  init: RequestInit = {},
): Promise<Response> {
  return await fetch(`${supabaseUrl()}/storage/v1/${path}`, {
    ...init,
    headers: {
      apikey: serviceKey(),
      Authorization: `Bearer ${serviceKey()}`,
      "Content-Type": "application/json",
      ...(init.headers ?? {}),
    },
  });
}

export async function listStorage(
  bucket: string,
  prefix: string,
): Promise<Array<{ name: string; id?: string | null }>> {
  const response = await storageRequest(`object/list/${bucket}`, {
    method: "POST",
    body: JSON.stringify({ prefix, limit: 1000, offset: 0 }),
  });
  if (!response.ok) return [];
  const data = await response.json();
  return Array.isArray(data) ? data : [];
}

export async function deleteStoragePaths(
  bucket: string,
  paths: string[],
): Promise<void> {
  if (!paths.length) return;
  const response = await storageRequest(`object/${bucket}`, {
    method: "DELETE",
    body: JSON.stringify({ prefixes: paths }),
  });
  if (!response.ok) {
    throw new Error(`storage delete ${bucket} failed: ${response.status}`);
  }
}

export async function deleteUserStoragePrefix(userId: string): Promise<number> {
  const buckets = [
    "plant-scans",
    "farm-media",
    "media-staging",
    "service-documents",
    "community-media",
  ];
  let deleted = 0;
  for (const bucket of buckets) {
    const queue = [userId];
    const paths: string[] = [];
    while (queue.length) {
      const prefix = queue.shift()!;
      const items = await listStorage(bucket, prefix);
      for (const item of items) {
        const path = `${prefix}/${item.name}`;
        // عناصر المجلدات في Storage API تأتي غالبًا بلا id.
        if (!item.id) queue.push(path);
        else paths.push(path);
      }
    }
    await deleteStoragePaths(bucket, paths);
    deleted += paths.length;
  }
  return deleted;
}

export function serve(
  handler: (req: Request) => Promise<Response>,
): void {
  Deno.serve(async (req) => {
    if (req.method === "OPTIONS") return new Response(null, { headers: corsHeaders });
    if (req.method !== "POST") return fail(405, "method_not_allowed", "الطريقة غير مسموحة.");
    try {
      if (!configured()) {
        return fail(503, "not_configured", "الخادم غير مهيأ بعد.");
      }
      return await handler(req);
    } catch (error) {
      return handleError(error);
    }
  });
}

/**
 * مستخدم اختياري لوضع الضيف: جلسة حقيقية أو مجهولة إن وجدت،
 * وإلا ضيف بالمفتاح العام (anon/publishable) في Authorization أو apikey.
 * يرجع null للضيف، ويرمي 401 فقط لو لا جلسة ولا مفتاح عام صالح.
 */
export async function optionalUser(
  req: Request,
): Promise<AuthUser | null> {
  const authorization = req.headers.get("Authorization") ?? "";
  const token = authorization.replace(/^Bearer\s+/i, "").trim();
  const apiKey = (req.headers.get("apikey") ?? "").trim();
  const pub = anonKey();
  const isGuestKey = Boolean(pub && (token === pub || apiKey === pub));
  if (token && token !== pub) {
    try {
      return await requireUser(req);
    } catch (error) {
      // جلسة منتهية مع مفتاح عام صالح: تحوّل لضيف بدل رفض الطلب.
      if (isGuestKey) return null;
      throw error;
    }
  }
  if (isGuestKey) return null;
  throw new HttpError(401, "unauthorized", "تعذر التحقق من الطلب.");
}

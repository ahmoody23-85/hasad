-- ============================================================================
-- حصاد | Hasad — Supabase/Postgres schema (server stage)
-- ============================================================================
-- شغّل هذا الملف في Supabase SQL Editor لمشروع hasad بعد مراجعته.
-- الملف مصمم ليكون قابلًا لإعادة التشغيل قدر الإمكان:
--   * create table/index if not exists
--   * add column if not exists للترقية من النسخة الأولى
--   * drop policy/trigger if exists قبل إعادة إنشائهما
-- لا يحتوي على أسعار أو عروض أو بيانات ميدانية مخترعة؛ البذرة الوحيدة هي
-- أسماء محاصيل مرجعية. الأسعار والعروض وNDVI لا تظهر إلا من مصدر موثق/خادم.
-- لا تضع service_role أو sb_secret أو مفاتيح Gemini/Sentinel في التطبيق.
-- ============================================================================

create extension if not exists pgcrypto;

-- ----------------------------------------------------------------------------
-- دوال مساعدة عامة
-- ----------------------------------------------------------------------------

-- عملية خادمية موثوقة: service_role أو SQL Editor. تُستخدم في triggers فقط
-- لمنع المستخدم العادي من اعتماد سعر/صورة أو تزوير نتيجة NDVI/سيناريو.
-- ملاحظة: service_role يتجاوز RLS أصلًا، لكن triggers تعمل عليه أيضًا.
create or replace function public.is_privileged()
returns boolean
language sql
stable
as $$
  select coalesce(auth.jwt() ->> 'role', '') = 'service_role'
      or session_user in ('postgres', 'supabase_admin', 'service_role');
$$;

create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- ----------------------------------------------------------------------------
-- 1) الحسابات: إيميل + كلمة مرور عبر Supabase Auth (auth.users)
-- ----------------------------------------------------------------------------
-- كلمة المرور لا تُحفظ هنا إطلاقًا؛ Supabase Auth يديرها. الإيميل هو هوية
-- الدخول حاليًا، ورقم الموبايل حقل اختياري في الملف الشخصي بصيغة E.164
-- مثل +2010xxxxxxxx إن أُدخل. دخول الموبايل لاحقًا بمزود SMS محلي عبر
-- Send SMS Hook قبل الإطلاق العام (انظر docs/supabase-accounts.md).

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null check (char_length(btrim(full_name)) between 2 and 120),
  email text unique check (email is null or email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  phone text unique check (phone is null or phone ~ '^\+[1-9][0-9]{7,14}$'),
  role text not null default 'farmer'
    constraint profiles_role_allowed
    check (role in ('farmer', 'engineer', 'buyer', 'service_provider', 'admin')),
  governorate text,
  center text,
  village text,
  avatar_path text,
  bio text check (bio is null or char_length(bio) <= 1000),
  preferred_language text not null default 'ar',
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ترقية من النسخة الأولى إن كانت شُغّلت من قبل.
alter table public.profiles add column if not exists avatar_path text;
alter table public.profiles add column if not exists bio text;
alter table public.profiles add column if not exists preferred_language text not null default 'ar';
alter table public.profiles add column if not exists is_active boolean not null default true;
-- ترقية الإيميل أولًا: الإيميل هوية الدخول والموبايل اختياري.
alter table public.profiles add column if not exists email text;
alter table public.profiles alter column phone drop not null;
do $$
begin
  if exists (select 1 from pg_constraint where conname = 'profiles_phone_check') then
    alter table public.profiles drop constraint profiles_phone_check;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'profiles_phone_format') then
    alter table public.profiles add constraint profiles_phone_format
      check (phone is null or phone ~ '^\+[1-9][0-9]{7,14}$');
  end if;
  if not exists (select 1 from pg_constraint where conname = 'profiles_email_key') then
    alter table public.profiles add constraint profiles_email_key unique (email);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'profiles_email_format') then
    alter table public.profiles add constraint profiles_email_format
      check (email is null or email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$');
  end if;
end;
$$;

do $$
begin
  -- استبدال قيد الدور القديم (farmer/engineer/admin) بالقيد الموسّع.
  if exists (select 1 from pg_constraint where conname = 'profiles_role_check') then
    alter table public.profiles drop constraint profiles_role_check;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'profiles_role_allowed') then
    alter table public.profiles add constraint profiles_role_allowed
      check (role in ('farmer', 'engineer', 'buyer', 'service_provider', 'admin'));
  end if;
end;
$$;

-- هل المستخدم الحالي مشرف؟ SECURITY DEFINER لتجنب تكرار RLS على profiles.
-- لا تكشف إلا حالة المستخدم الحالي نفسه.
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid() and p.role = 'admin' and p.is_active
  );
$$;

-- ملف عام آمن للسوق/الخدمات: لا يحتوي رقم هاتف أو عنوانًا تفصيليًا.
-- profiles نفسه يبقى خاصًا بصاحبه والمشرف فقط.
create table if not exists public.public_profiles (
  id uuid primary key references public.profiles(id) on delete cascade,
  display_name text not null check (char_length(btrim(display_name)) between 2 and 120),
  role_label text,
  governorate text,
  center text,
  avatar_path text,
  bio text check (bio is null or char_length(bio) <= 1000),
  is_verified boolean not null default false,
  rating_avg numeric(3,2) check (rating_avg is null or rating_avg between 1 and 5),
  rating_count integer not null default 0 check (rating_count >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- رموز إشعارات الأجهزة (FCM/APNs). خاصة بصاحبها؛ الإرسال من الخادم فقط.
create table if not exists public.push_tokens (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  token text not null unique check (char_length(token) between 10 and 4096),
  platform text not null check (platform in ('android', 'ios', 'web')),
  device_label text,
  last_seen_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- طلب حذف الحساب والبيانات. هذا الجدول يسجل الطلب فقط؛ الحذف الفعلي يحتاج
-- Edge Function تعمل بـ service_role على الخادم (انظر supabase/functions/README.md).
create table if not exists public.account_deletion_requests (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending', 'processing', 'completed', 'rejected', 'cancelled')),
  reason text check (reason is null or char_length(reason) <= 1000),
  -- ملاحظة تظهر للمستخدم؛ لا تضع هنا ملاحظات إدارية داخلية.
  resolution_note text check (resolution_note is null or char_length(resolution_note) <= 1000),
  requested_at timestamptz not null default now(),
  processed_at timestamptz,
  processed_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (status not in ('completed', 'rejected') or processed_at is not null)
);

-- طلب مفتوح واحد فقط لكل مستخدم.
create unique index if not exists account_deletion_requests_one_open_idx
  on public.account_deletion_requests (owner_id)
  where status in ('pending', 'processing');

-- صندوق مزامنة عام: أحداث/عروض/مهام/فحوصات محلية JSON تُرفع عند عودة الشبكة.
-- التطبيق الحالي يرسل owner_id + kind + payload + client_created_at.
-- client_event_id اختياري حاليًا لكنه موصى به بشدة لمنع التكرار عند إعادة
-- الإرسال؛ عند إضافته في التطبيق يصبح (owner_id, client_event_id) فريدًا.
-- لا تضع كلمات مرور أو tokens أو مفاتيح داخل payload.
create table if not exists public.sync_outbox (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  client_event_id text check (client_event_id is null or char_length(client_event_id) between 1 and 128),
  kind text not null check (kind in (
    'history_event', 'event', 'crop_offer', 'farm_task', 'task',
    'plant_scan', 'farm', 'farm_crop', 'pest_report', 'other'
  )),
  entity_client_id text check (entity_client_id is null or char_length(entity_client_id) <= 128),
  operation text not null default 'upsert' check (operation in ('upsert', 'delete')),
  payload jsonb not null default '{}'::jsonb
    check (jsonb_typeof(payload) = 'object' and octet_length(payload::text) <= 262144),
  payload_version integer not null default 1 check (payload_version >= 1),
  status text not null default 'pending'
    check (status in ('pending', 'processing', 'applied', 'failed', 'conflict')),
  attempts integer not null default 0 check (attempts >= 0),
  last_error text check (last_error is null or char_length(last_error) <= 2000),
  client_created_at timestamptz,
  received_at timestamptz not null default now(),
  applied_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (status <> 'applied' or applied_at is not null)
);

create unique index if not exists sync_outbox_owner_client_event_idx
  on public.sync_outbox (owner_id, client_event_id)
  where client_event_id is not null;

-- ----------------------------------------------------------------------------
-- 2) المزارع وقطع الأرض والمحاصيل والفحوصات والمهام والسجل
-- ----------------------------------------------------------------------------

create table if not exists public.farms (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 160),
  governorate text,
  center text,
  village text,
  area_feddan numeric(12,3) check (area_feddan is null or area_feddan > 0),
  area_qirat numeric(12,3) check (area_qirat is null or area_qirat >= 0),
  soil_type text constraint farms_soil_type_allowed
    check (soil_type is null or soil_type in ('clay', 'sandy', 'yellow', 'mixed', 'loamy', 'silty', 'other')),
  irrigation_system text constraint farms_irrigation_allowed
    check (irrigation_system is null or irrigation_system in ('flood', 'drip', 'sprinkler', 'pivot', 'other', 'none')),
  water_source text,
  description text check (description is null or char_length(description) <= 2000),
  latitude double precision check (latitude is null or latitude between -90 and 90),
  longitude double precision check (longitude is null or longitude between -180 and 180),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((latitude is null) = (longitude is null))
);

alter table public.farms add column if not exists water_source text;
alter table public.farms add column if not exists description text;
alter table public.farms add column if not exists is_active boolean not null default true;

-- قطعة أرض داخل مزرعة، بحدود GeoJSON (Polygon/MultiPolygon) للاستشعار عن بعد.
-- الحدود يرسمها المستخدم/الخادم من مصدر حقيقي؛ لا تُخترع إحداثيات هنا.
create table if not exists public.land_plots (
  id uuid primary key default gen_random_uuid(),
  farm_id uuid not null references public.farms(id) on delete cascade,
  owner_id uuid not null references public.profiles(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 160),
  boundary_geojson jsonb
    check (boundary_geojson is null or (
      jsonb_typeof(boundary_geojson) = 'object'
      and boundary_geojson ->> 'type' in ('Polygon', 'MultiPolygon')
      and boundary_geojson ? 'coordinates'
      and octet_length(boundary_geojson::text) <= 1048576
    )),
  centroid_latitude double precision check (centroid_latitude is null or centroid_latitude between -90 and 90),
  centroid_longitude double precision check (centroid_longitude is null or centroid_longitude between -180 and 180),
  area_feddan numeric(12,3) check (area_feddan is null or area_feddan > 0),
  soil_type text check (soil_type is null or soil_type in ('clay', 'sandy', 'yellow', 'mixed', 'loamy', 'silty', 'other')),
  irrigation_system text check (irrigation_system is null or irrigation_system in ('flood', 'drip', 'sprinkler', 'pivot', 'other', 'none')),
  notes text check (notes is null or char_length(notes) <= 2000),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((centroid_latitude is null) = (centroid_longitude is null))
);

create table if not exists public.crops (
  id uuid primary key default gen_random_uuid(),
  name_ar text unique not null,
  name_en text,
  category text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.crops add column if not exists updated_at timestamptz not null default now();

create table if not exists public.farm_crops (
  id uuid primary key default gen_random_uuid(),
  farm_id uuid not null references public.farms(id) on delete cascade,
  plot_id uuid references public.land_plots(id) on delete set null,
  crop_id uuid references public.crops(id) on delete set null,
  crop_name text not null check (char_length(btrim(crop_name)) between 1 and 160),
  variety text,
  season text,
  planting_date date,
  expected_harvest_date date,
  actual_harvest_date date,
  area_feddan numeric(12,3) check (area_feddan is null or area_feddan > 0),
  expected_yield numeric(14,3) check (expected_yield is null or expected_yield >= 0),
  yield_unit text,
  status text not null default 'growing'
    constraint farm_crops_status_allowed
    check (status in ('planned', 'growing', 'harvested', 'finished', 'failed')),
  notes text check (notes is null or char_length(notes) <= 2000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (expected_harvest_date is null or planting_date is null or expected_harvest_date >= planting_date),
  check (actual_harvest_date is null or planting_date is null or actual_harvest_date >= planting_date)
);

alter table public.farm_crops add column if not exists plot_id uuid references public.land_plots(id) on delete set null;
alter table public.farm_crops add column if not exists variety text;
alter table public.farm_crops add column if not exists expected_yield numeric(14,3);
alter table public.farm_crops add column if not exists yield_unit text;

create table if not exists public.plant_scans (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  farm_crop_id uuid references public.farm_crops(id) on delete set null,
  image_bucket text not null default 'plant-scans',
  image_path text,
  crop_name text,
  disease_name text,
  severity text check (severity is null or severity in ('none', 'low', 'medium', 'high', 'critical', 'unknown')),
  confidence numeric(5,2) check (confidence is null or confidence between 0 and 100),
  treatment text,
  prevention text,
  model_name text,
  model_version text,
  status text not null default 'completed'
    check (status in ('pending', 'completed', 'failed', 'reviewed')),
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  notes text check (notes is null or char_length(notes) <= 4000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.plant_scans add column if not exists image_bucket text not null default 'plant-scans';
alter table public.plant_scans add column if not exists model_name text;
alter table public.plant_scans add column if not exists model_version text;
alter table public.plant_scans add column if not exists status text not null default 'completed';
alter table public.plant_scans add column if not exists reviewed_by uuid references public.profiles(id) on delete set null;
alter table public.plant_scans add column if not exists reviewed_at timestamptz;
alter table public.plant_scans add column if not exists updated_at timestamptz not null default now();

create table if not exists public.farm_tasks (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  farm_crop_id uuid references public.farm_crops(id) on delete cascade,
  plot_id uuid references public.land_plots(id) on delete set null,
  task_type text not null
    constraint farm_tasks_type_allowed
    check (task_type in ('irrigation', 'fertilization', 'scan', 'treatment', 'harvest', 'planting', 'pruning', 'other')),
  title text not null check (char_length(btrim(title)) between 1 and 200),
  description text check (description is null or char_length(description) <= 2000),
  due_date date,
  reminder_at timestamptz,
  priority text not null default 'normal' check (priority in ('low', 'normal', 'high', 'urgent')),
  recurrence_rule text check (recurrence_rule is null or char_length(recurrence_rule) <= 200),
  completed_at timestamptz,
  water_m3 numeric(14,3) check (water_m3 is null or water_m3 >= 0),
  nitrogen_kg numeric(12,3) check (nitrogen_kg is null or nitrogen_kg >= 0),
  phosphorus_kg numeric(12,3) check (phosphorus_kg is null or phosphorus_kg >= 0),
  potassium_kg numeric(12,3) check (potassium_kg is null or potassium_kg >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.farm_tasks add column if not exists plot_id uuid references public.land_plots(id) on delete set null;
alter table public.farm_tasks add column if not exists reminder_at timestamptz;
alter table public.farm_tasks add column if not exists priority text not null default 'normal';
alter table public.farm_tasks add column if not exists recurrence_rule text;
alter table public.farm_tasks add column if not exists updated_at timestamptz not null default now();

create table if not exists public.history_events (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  farm_id uuid references public.farms(id) on delete set null,
  farm_crop_id uuid references public.farm_crops(id) on delete set null,
  plot_id uuid references public.land_plots(id) on delete set null,
  event_type text not null check (char_length(event_type) between 1 and 80),
  title text not null check (char_length(btrim(title)) between 1 and 200),
  description text check (description is null or char_length(description) <= 4000),
  source text not null default 'app' check (source in ('app', 'sync', 'server', 'import')),
  event_date timestamptz not null default now(),
  metadata jsonb not null default '{}'::jsonb
    check (jsonb_typeof(metadata) = 'object' and octet_length(metadata::text) <= 65536),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.history_events add column if not exists plot_id uuid references public.land_plots(id) on delete set null;
alter table public.history_events add column if not exists source text not null default 'app';
alter table public.history_events add column if not exists updated_at timestamptz not null default now();

-- استبدال قيود النسخة الأولى الضيقة عند الترقية.
do $$
declare
  r record;
begin
  for r in
    select * from (values
      ('farms', 'farms_soil_type_check', 'farms_soil_type_allowed',
       'soil_type is null or soil_type in (''clay'',''sandy'',''yellow'',''mixed'',''loamy'',''silty'',''other'')'),
      ('farms', 'farms_irrigation_system_check', 'farms_irrigation_allowed',
       'irrigation_system is null or irrigation_system in (''flood'',''drip'',''sprinkler'',''pivot'',''other'',''none'')'),
      ('farm_crops', 'farm_crops_status_check', 'farm_crops_status_allowed',
       'status in (''planned'',''growing'',''harvested'',''finished'',''failed'')'),
      ('farm_tasks', 'farm_tasks_task_type_check', 'farm_tasks_type_allowed',
       'task_type in (''irrigation'',''fertilization'',''scan'',''treatment'',''harvest'',''planting'',''pruning'',''other'')')
    ) as t(tbl, old_name, new_name, definition)
  loop
    if exists (select 1 from pg_constraint where conname = r.old_name) then
      execute format('alter table public.%I drop constraint %I', r.tbl, r.old_name);
    end if;
    if not exists (select 1 from pg_constraint where conname = r.new_name) then
      execute format('alter table public.%I add constraint %I check (%s)', r.tbl, r.new_name, r.definition);
    end if;
  end loop;
end;
$$;

-- أسماء محاصيل مرجعية فقط (ليست بيانات سوق/أسعار).
insert into public.crops (name_ar, name_en, category) values
  ('قصب السكر', 'Sugar cane', 'sugar'),
  ('بنجر السكر', 'Sugar beet', 'sugar'),
  ('القمح', 'Wheat', 'grains'),
  ('الذرة', 'Maize', 'grains'),
  ('البرسيم', 'Clover', 'forage'),
  ('البصل', 'Onion', 'vegetables'),
  ('الثوم', 'Garlic', 'vegetables'),
  ('الطماطم', 'Tomato', 'vegetables'),
  ('البطاطس', 'Potato', 'vegetables'),
  ('الموالح', 'Citrus', 'fruit')
on conflict (name_ar) do nothing;

-- ----------------------------------------------------------------------------
-- 3) الأسعار الموثقة: مصدر + تاريخ + وحدة + سوق إلزامية، واعتماد قبل النشر
-- ----------------------------------------------------------------------------
-- لا تُدخل أي سعر هنا. كل صف يجب أن يأتي من مصدر حقيقي (رسمي/سوق/شركة)
-- مع observed_at وsource_name وunit وmarket، ولا يراه الجمهور إلا بعد
-- verification_status = 'verified' من مشرف/عملية خادمية موثوقة.

create table if not exists public.markets (
  id uuid primary key default gen_random_uuid(),
  name_ar text not null check (char_length(btrim(name_ar)) between 2 and 160),
  governorate text not null,
  center text,
  market_type text not null default 'wholesale'
    check (market_type in ('wholesale', 'retail', 'factory', 'cooperative', 'online', 'other')),
  source_name text,
  source_url text check (source_url is null or source_url ~ '^https?://'),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (name_ar, governorate, center)
);

create table if not exists public.price_observations (
  id uuid primary key default gen_random_uuid(),
  crop_id uuid references public.crops(id) on delete set null,
  product_name text not null check (char_length(btrim(product_name)) between 1 and 160),
  product_type text not null default 'crop'
    check (product_type in ('crop', 'seed', 'fertilizer', 'pesticide', 'feed', 'other_input')),
  market_id uuid references public.markets(id) on delete set null,
  market_name text not null check (char_length(btrim(market_name)) between 1 and 160),
  governorate text not null,
  center text,
  price_min numeric(14,3) check (price_min is null or price_min > 0),
  price_max numeric(14,3) check (price_max is null or price_max > 0),
  price_avg numeric(14,3) check (price_avg is null or price_avg > 0),
  currency text not null default 'EGP' check (currency ~ '^[A-Z]{3}$'),
  unit text not null check (unit in (
    'kg', 'ton', 'ardab', 'sack', 'bag', 'crate', 'piece', 'feddan', 'liter', 'other'
  )),
  unit_label text,
  unit_quantity numeric(12,3) not null default 1 check (unit_quantity > 0),
  source_name text not null check (char_length(btrim(source_name)) between 2 and 200),
  source_url text check (source_url is null or source_url ~ '^https?://'),
  source_type text not null default 'market'
    check (source_type in ('official', 'market', 'factory', 'company', 'cooperative', 'field_report')),
  observed_at timestamptz not null,
  published_at timestamptz,
  verification_status text not null default 'pending'
    check (verification_status in ('pending', 'verified', 'rejected')),
  submitted_by uuid references public.profiles(id) on delete set null,
  verified_by uuid references public.profiles(id) on delete set null,
  verified_at timestamptz,
  notes text check (notes is null or char_length(notes) <= 2000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (price_min is not null or price_max is not null or price_avg is not null),
  check (price_min is null or price_max is null or price_min <= price_max),
  check (price_avg is null or price_min is null or price_avg >= price_min),
  check (price_avg is null or price_max is null or price_avg <= price_max),
  check (unit <> 'other' or unit_label is not null),
  check (verification_status <> 'verified' or verified_at is not null),
  check (published_at is null or published_at >= observed_at - interval '30 days')
);

-- ----------------------------------------------------------------------------
-- 4) عروض المحصول وطلبات الشراء والعقود الآجلة والتتبع
-- ----------------------------------------------------------------------------
-- بيانات التواصل التفصيلية ليست في العرض العام؛ تُتبادل بعد قبول الطلب
-- عبر قناة يقررها المنتج، ولا تُنشر أرقام الهواتف في الجداول العامة.

create table if not exists public.crop_offers (
  id uuid primary key default gen_random_uuid(),
  seller_id uuid not null references public.profiles(id) on delete cascade,
  farm_crop_id uuid references public.farm_crops(id) on delete set null,
  crop_id uuid references public.crops(id) on delete set null,
  crop_name text not null check (char_length(btrim(crop_name)) between 1 and 160),
  variety text,
  quantity numeric(14,3) not null check (quantity > 0),
  unit text not null check (unit in ('kg', 'ton', 'ardab', 'sack', 'crate', 'piece', 'feddan', 'other')),
  unit_label text,
  price_per_unit numeric(14,3) check (price_per_unit is null or price_per_unit > 0),
  currency text not null default 'EGP' check (currency ~ '^[A-Z]{3}$'),
  quality_grade text,
  governorate text not null,
  center text,
  village text,
  harvest_date date,
  available_from date,
  available_until date,
  image_paths text[] not null default '{}' check (cardinality(image_paths) <= 12),
  description text check (description is null or char_length(description) <= 4000),
  status text not null default 'draft'
    check (status in ('draft', 'active', 'reserved', 'sold', 'expired', 'cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (unit <> 'other' or unit_label is not null),
  check (available_until is null or available_from is null or available_until >= available_from)
);

create table if not exists public.purchase_requests (
  id uuid primary key default gen_random_uuid(),
  offer_id uuid not null references public.crop_offers(id) on delete cascade,
  buyer_id uuid not null references public.profiles(id) on delete cascade,
  quantity numeric(14,3) not null check (quantity > 0),
  unit text not null check (unit in ('kg', 'ton', 'ardab', 'sack', 'crate', 'piece', 'feddan', 'other')),
  unit_label text,
  offered_price_per_unit numeric(14,3) check (offered_price_per_unit is null or offered_price_per_unit > 0),
  currency text not null default 'EGP' check (currency ~ '^[A-Z]{3}$'),
  message text check (message is null or char_length(message) <= 2000),
  status text not null default 'pending'
    check (status in ('pending', 'accepted', 'rejected', 'cancelled', 'completed', 'expired')),
  expires_at timestamptz,
  responded_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (unit <> 'other' or unit_label is not null)
);

-- عقد آجل/توريد مستقبلي. هذا سجل اتفاق داخل التطبيق وليس بديلًا عن مراجعة
-- قانونية أو عقد ورقي/إلكتروني معتمد عند الحاجة.
create table if not exists public.forward_contracts (
  id uuid primary key default gen_random_uuid(),
  offer_id uuid references public.crop_offers(id) on delete set null,
  purchase_request_id uuid references public.purchase_requests(id) on delete set null,
  -- set null عند حذف حساب حتى لا يختفي سجل تعاقد قائم؛ تُحذف الهوية لا السجل.
  seller_id uuid references public.profiles(id) on delete set null,
  buyer_id uuid references public.profiles(id) on delete set null,
  crop_id uuid references public.crops(id) on delete set null,
  crop_name text not null check (char_length(btrim(crop_name)) between 1 and 160),
  quantity numeric(14,3) not null check (quantity > 0),
  unit text not null check (unit in ('kg', 'ton', 'ardab', 'sack', 'crate', 'piece', 'feddan', 'other')),
  unit_label text,
  agreed_price_per_unit numeric(14,3) not null check (agreed_price_per_unit > 0),
  currency text not null default 'EGP' check (currency ~ '^[A-Z]{3}$'),
  advance_amount numeric(14,3) not null default 0 check (advance_amount >= 0),
  delivery_date date not null,
  delivery_governorate text,
  delivery_center text,
  delivery_location text check (delivery_location is null or char_length(delivery_location) <= 500),
  terms text check (terms is null or char_length(terms) <= 8000),
  status text not null default 'draft'
    check (status in ('draft', 'proposed', 'signed', 'active', 'delivered', 'completed', 'cancelled', 'disputed')),
  seller_signed_at timestamptz,
  buyer_signed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (seller_id is null or buyer_id is null or seller_id <> buyer_id),
  check (unit <> 'other' or unit_label is not null),
  check (status not in ('signed', 'active', 'delivered', 'completed')
         or (seller_signed_at is not null and buyer_signed_at is not null))
);

create table if not exists public.shipment_tracking_events (
  id uuid primary key default gen_random_uuid(),
  contract_id uuid references public.forward_contracts(id) on delete cascade,
  purchase_request_id uuid references public.purchase_requests(id) on delete cascade,
  actor_id uuid references public.profiles(id) on delete set null,
  status text not null check (status in (
    'prepared', 'loaded', 'in_transit', 'arrived', 'delivered', 'delayed', 'cancelled', 'note'
  )),
  location_text text check (location_text is null or char_length(location_text) <= 500),
  latitude double precision check (latitude is null or latitude between -90 and 90),
  longitude double precision check (longitude is null or longitude between -180 and 180),
  note text check (note is null or char_length(note) <= 2000),
  event_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  check (contract_id is not null or purchase_request_id is not null),
  check ((latitude is null) = (longitude is null))
);

-- ----------------------------------------------------------------------------
-- 5) المعدات والعمالة واللاندسكيب والحجوزات وطلبات الخدمة والتقييمات
-- ----------------------------------------------------------------------------

create table if not exists public.equipment_listings (
  id uuid primary key default gen_random_uuid(),
  provider_id uuid not null references public.profiles(id) on delete cascade,
  category text not null check (category in (
    'tractor', 'harvester', 'plough', 'seeder', 'sprayer', 'irrigation_pump',
    'transport', 'thresher', 'other'
  )),
  title text not null check (char_length(btrim(title)) between 2 and 200),
  description text check (description is null or char_length(description) <= 4000),
  price_amount numeric(14,3) check (price_amount is null or price_amount > 0),
  price_unit text check (price_unit is null or price_unit in ('hour', 'day', 'feddan', 'trip', 'other')),
  currency text not null default 'EGP' check (currency ~ '^[A-Z]{3}$'),
  governorate text not null,
  center text,
  village text,
  service_radius_km numeric(8,2) check (service_radius_km is null or service_radius_km >= 0),
  image_paths text[] not null default '{}' check (cardinality(image_paths) <= 12),
  is_available boolean not null default true,
  status text not null default 'draft'
    check (status in ('draft', 'active', 'paused', 'archived')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((price_amount is null) = (price_unit is null))
);

create table if not exists public.labor_listings (
  id uuid primary key default gen_random_uuid(),
  provider_id uuid not null references public.profiles(id) on delete cascade,
  title text not null check (char_length(btrim(title)) between 2 and 200),
  skills text[] not null default '{}' check (cardinality(skills) <= 30),
  description text check (description is null or char_length(description) <= 4000),
  daily_wage numeric(12,3) check (daily_wage is null or daily_wage > 0),
  currency text not null default 'EGP' check (currency ~ '^[A-Z]{3}$'),
  team_size integer check (team_size is null or team_size > 0),
  experience_years numeric(5,1) check (experience_years is null or experience_years >= 0),
  governorate text not null,
  center text,
  village text,
  service_radius_km numeric(8,2) check (service_radius_km is null or service_radius_km >= 0),
  image_paths text[] not null default '{}' check (cardinality(image_paths) <= 12),
  is_available boolean not null default true,
  status text not null default 'draft'
    check (status in ('draft', 'active', 'paused', 'archived')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.landscaping_services (
  id uuid primary key default gen_random_uuid(),
  provider_id uuid not null references public.profiles(id) on delete cascade,
  service_type text not null check (service_type in (
    'garden_design', 'garden_installation', 'irrigation', 'lawn', 'tree_care',
    'maintenance', 'greenhouse', 'other'
  )),
  title text not null check (char_length(btrim(title)) between 2 and 200),
  description text check (description is null or char_length(description) <= 4000),
  price_from numeric(14,3) check (price_from is null or price_from > 0),
  price_unit text check (price_unit is null or price_unit in ('m2', 'feddan', 'day', 'visit', 'project', 'other')),
  currency text not null default 'EGP' check (currency ~ '^[A-Z]{3}$'),
  governorate text not null,
  center text,
  service_radius_km numeric(8,2) check (service_radius_km is null or service_radius_km >= 0),
  portfolio_image_paths text[] not null default '{}' check (cardinality(portfolio_image_paths) <= 20),
  is_available boolean not null default true,
  status text not null default 'draft'
    check (status in ('draft', 'active', 'paused', 'archived')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((price_from is null) = (price_unit is null))
);

-- حجز موحد لمعدة/عمالة/لاندسكيب. provider_id صريح لتسهيل RLS والتقييم،
-- وtrigger يتحقق أنه صاحب الإعلان المرتبط فعلًا.
create table if not exists public.service_bookings (
  id uuid primary key default gen_random_uuid(),
  booking_type text not null check (booking_type in ('equipment', 'labor', 'landscaping', 'other')),
  equipment_listing_id uuid references public.equipment_listings(id) on delete set null,
  labor_listing_id uuid references public.labor_listings(id) on delete set null,
  landscaping_service_id uuid references public.landscaping_services(id) on delete set null,
  requester_id uuid not null references public.profiles(id) on delete cascade,
  provider_id uuid not null references public.profiles(id) on delete cascade,
  farm_id uuid references public.farms(id) on delete set null,
  scheduled_start timestamptz not null,
  scheduled_end timestamptz,
  quantity numeric(12,3) check (quantity is null or quantity > 0),
  quantity_unit text,
  agreed_price numeric(14,3) check (agreed_price is null or agreed_price >= 0),
  currency text not null default 'EGP' check (currency ~ '^[A-Z]{3}$'),
  governorate text,
  center text,
  village text,
  notes text check (notes is null or char_length(notes) <= 2000),
  status text not null default 'pending'
    check (status in ('pending', 'accepted', 'rejected', 'cancelled', 'in_progress', 'completed', 'disputed')),
  responded_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (requester_id <> provider_id),
  check (scheduled_end is null or scheduled_end > scheduled_start),
  check (num_nonnulls(equipment_listing_id, labor_listing_id, landscaping_service_id) <= 1),
  check (status <> 'completed' or completed_at is not null)
);

-- طلب خدمة (خصوصًا لاندسكيب) قد يكون مفتوحًا لعروض مقدمي الخدمة.
-- هنا موقع تقريبي فقط؛ العنوان التفصيلي في الجدول الخاص التالي.
create table if not exists public.service_requests (
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references public.profiles(id) on delete cascade,
  landscaping_service_id uuid references public.landscaping_services(id) on delete set null,
  assigned_provider_id uuid references public.profiles(id) on delete set null,
  service_type text not null check (service_type in (
    'garden_design', 'garden_installation', 'irrigation', 'lawn', 'tree_care',
    'maintenance', 'greenhouse', 'equipment', 'labor', 'other'
  )),
  title text not null check (char_length(btrim(title)) between 2 and 200),
  description text check (description is null or char_length(description) <= 4000),
  area_m2 numeric(14,3) check (area_m2 is null or area_m2 > 0),
  governorate text not null,
  center text,
  village text,
  budget_min numeric(14,3) check (budget_min is null or budget_min >= 0),
  budget_max numeric(14,3) check (budget_max is null or budget_max >= 0),
  currency text not null default 'EGP' check (currency ~ '^[A-Z]{3}$'),
  preferred_date date,
  image_paths text[] not null default '{}' check (cardinality(image_paths) <= 12),
  status text not null default 'open'
    check (status in ('open', 'quoted', 'accepted', 'in_progress', 'completed', 'cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (assigned_provider_id is null or assigned_provider_id <> requester_id),
  check (budget_min is null or budget_max is null or budget_min <= budget_max)
);

create table if not exists public.service_request_private_details (
  request_id uuid primary key references public.service_requests(id) on delete cascade,
  address_text text check (address_text is null or char_length(address_text) <= 1000),
  contact_phone text check (contact_phone is null or contact_phone ~ '^\+[1-9][0-9]{7,14}$'),
  latitude double precision check (latitude is null or latitude between -90 and 90),
  longitude double precision check (longitude is null or longitude between -180 and 180),
  access_notes text check (access_notes is null or char_length(access_notes) <= 2000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((latitude is null) = (longitude is null))
);

-- تقييم بعد حجز مكتمل فقط، مرة واحدة لكل طرف في الحجز.
create table if not exists public.ratings (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.service_bookings(id) on delete cascade,
  reviewer_id uuid references public.profiles(id) on delete set null,
  reviewee_id uuid references public.profiles(id) on delete set null,
  rating smallint not null check (rating between 1 and 5),
  comment text check (comment is null or char_length(comment) <= 2000),
  status text not null default 'published' check (status in ('published', 'hidden')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (booking_id, reviewer_id),
  check (reviewer_id is null or reviewee_id is null or reviewer_id <> reviewee_id)
);

-- ----------------------------------------------------------------------------
-- 6) الاستشعار عن بعد وNDVI والطقس والتنبيهات
-- ----------------------------------------------------------------------------
-- هذه الصفوف تُنشأ من Edge Function/عامل خادمي بمفاتيح Sentinel/weather،
-- لا من التطبيق مباشرة، حتى لا تُزوّر قيم NDVI أو الطقس. المستخدم يقرأ
-- بيانات قطعه فقط، ويعلّم التنبيه كمقروء/محلول.

create table if not exists public.satellite_observations (
  id uuid primary key default gen_random_uuid(),
  plot_id uuid not null references public.land_plots(id) on delete cascade,
  owner_id uuid not null references public.profiles(id) on delete cascade,
  provider text not null default 'sentinel-2'
    check (provider in ('sentinel-2', 'landsat', 'planet', 'other')),
  scene_id text,
  acquired_at timestamptz not null,
  cloud_cover_pct numeric(5,2) check (cloud_cover_pct is null or cloud_cover_pct between 0 and 100),
  ndvi_mean numeric(6,4) check (ndvi_mean is null or ndvi_mean between -1 and 1),
  ndvi_min numeric(6,4) check (ndvi_min is null or ndvi_min between -1 and 1),
  ndvi_max numeric(6,4) check (ndvi_max is null or ndvi_max between -1 and 1),
  ndwi_mean numeric(6,4) check (ndwi_mean is null or ndwi_mean between -1 and 1),
  evi_mean numeric(6,4) check (evi_mean is null or evi_mean between -1 and 1),
  image_bucket text,
  image_path text,
  source_url text check (source_url is null or source_url ~ '^https?://'),
  processing_status text not null default 'completed'
    check (processing_status in ('queued', 'processing', 'completed', 'failed', 'no_clear_scene')),
  processing_notes text check (processing_notes is null or char_length(processing_notes) <= 2000),
  metadata jsonb not null default '{}'::jsonb
    check (jsonb_typeof(metadata) = 'object' and octet_length(metadata::text) <= 65536),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (ndvi_min is null or ndvi_max is null or ndvi_min <= ndvi_max),
  check (ndvi_mean is null or ndvi_min is null or ndvi_mean >= ndvi_min),
  check (ndvi_mean is null or ndvi_max is null or ndvi_mean <= ndvi_max),
  unique (plot_id, provider, scene_id)
);

create table if not exists public.plot_alerts (
  id uuid primary key default gen_random_uuid(),
  plot_id uuid not null references public.land_plots(id) on delete cascade,
  owner_id uuid not null references public.profiles(id) on delete cascade,
  observation_id uuid references public.satellite_observations(id) on delete set null,
  alert_type text not null check (alert_type in (
    'ndvi_drop', 'water_stress', 'growth_anomaly', 'cloud_gap', 'irrigation_due', 'other'
  )),
  severity text not null default 'medium' check (severity in ('low', 'medium', 'high', 'critical')),
  threshold_value numeric(10,4),
  observed_value numeric(10,4),
  title text not null check (char_length(btrim(title)) between 2 and 200),
  message text check (message is null or char_length(message) <= 2000),
  status text not null default 'unread' check (status in ('unread', 'read', 'resolved', 'dismissed')),
  read_at timestamptz,
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.weather_observations (
  id uuid primary key default gen_random_uuid(),
  farm_id uuid references public.farms(id) on delete cascade,
  plot_id uuid references public.land_plots(id) on delete cascade,
  owner_id uuid not null references public.profiles(id) on delete cascade,
  source_name text not null check (char_length(btrim(source_name)) between 2 and 120),
  source_url text check (source_url is null or source_url ~ '^https?://'),
  kind text not null check (kind in ('observed', 'forecast')),
  observed_at timestamptz not null,
  forecast_for timestamptz,
  temperature_c numeric(6,2) check (temperature_c is null or temperature_c between -30 and 70),
  humidity_pct numeric(5,2) check (humidity_pct is null or humidity_pct between 0 and 100),
  rainfall_mm numeric(10,3) check (rainfall_mm is null or rainfall_mm >= 0),
  wind_speed_kmh numeric(8,2) check (wind_speed_kmh is null or wind_speed_kmh >= 0),
  et0_mm numeric(8,3) check (et0_mm is null or et0_mm >= 0),
  condition_text text,
  metadata jsonb not null default '{}'::jsonb
    check (jsonb_typeof(metadata) = 'object' and octet_length(metadata::text) <= 65536),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (farm_id is not null or plot_id is not null),
  check (kind <> 'forecast' or forecast_for is not null)
);

-- ----------------------------------------------------------------------------
-- 7) التوأم الرقمي والسيناريوهات
-- ----------------------------------------------------------------------------
-- state/inputs JSON مرنة لأن نموذج المحاكاة لم يُحسم بعد. النتائج لا يكتبها
-- المستخدم؛ عامل خادمي يملأ results ويحوّل الحالة إلى completed/failed.

create table if not exists public.digital_twins (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  farm_id uuid references public.farms(id) on delete cascade,
  plot_id uuid references public.land_plots(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 2 and 200),
  model_name text,
  model_version text,
  state jsonb not null default '{}'::jsonb
    check (jsonb_typeof(state) = 'object' and octet_length(state::text) <= 262144),
  status text not null default 'draft' check (status in ('draft', 'active', 'paused', 'archived')),
  last_synced_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (farm_id is not null or plot_id is not null)
);

create unique index if not exists digital_twins_one_per_plot_idx
  on public.digital_twins (plot_id) where plot_id is not null;
create unique index if not exists digital_twins_one_per_farm_idx
  on public.digital_twins (farm_id) where farm_id is not null and plot_id is null;

create table if not exists public.twin_scenarios (
  id uuid primary key default gen_random_uuid(),
  twin_id uuid not null references public.digital_twins(id) on delete cascade,
  owner_id uuid not null references public.profiles(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 2 and 200),
  scenario_type text not null check (scenario_type in (
    'irrigation', 'fertilization', 'planting_date', 'crop_choice', 'climate', 'other'
  )),
  inputs jsonb not null default '{}'::jsonb
    check (jsonb_typeof(inputs) = 'object' and octet_length(inputs::text) <= 262144),
  assumptions text check (assumptions is null or char_length(assumptions) <= 4000),
  status text not null default 'draft'
    check (status in ('draft', 'queued', 'running', 'completed', 'failed', 'cancelled')),
  results jsonb check (results is null or (jsonb_typeof(results) = 'object' and octet_length(results::text) <= 524288)),
  error_message text check (error_message is null or char_length(error_message) <= 2000),
  queued_at timestamptz,
  started_at timestamptz,
  finished_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (status <> 'completed' or (results is not null and finished_at is not null)),
  check (status <> 'failed' or finished_at is not null)
);

-- ----------------------------------------------------------------------------
-- 8) مكتبة الصور السحابية والتراخيص
-- ----------------------------------------------------------------------------
-- كل صورة عامة يجب أن تحمل مصدرًا وترخيصًا ونسبة للمؤلف عند اشتراط الترخيص.
-- صور manifest الحالية تستهدف bucket باسم plant-library ومسارات مثل
-- alfalfa/alfalfa-healthy.jpg، مع author/license/source_url/sha256.
-- الرفع العام لا يصبح منشورًا إلا بعد moderation_status = 'approved'.

create table if not exists public.media_assets (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid references public.profiles(id) on delete set null,
  bucket text not null check (bucket in (
    'plant-library', 'public-media', 'media-staging', 'farm-media', 'plant-scans'
  )),
  storage_path text not null check (char_length(storage_path) between 1 and 1024),
  media_type text not null default 'image' check (media_type in ('image', 'video')),
  title text,
  description_ar text check (description_ar is null or char_length(description_ar) <= 4000),
  crop_id uuid references public.crops(id) on delete set null,
  crop_key text,
  crop_name_ar text,
  category text,
  condition text,
  tags text[] not null default '{}' check (cardinality(tags) <= 50),
  author text,
  license text not null check (char_length(btrim(license)) between 2 and 120),
  license_url text check (license_url is null or license_url ~ '^https?://'),
  attribution_text text check (attribution_text is null or char_length(attribution_text) <= 2000),
  source_url text check (source_url is null or source_url ~ '^https?://'),
  original_url text check (original_url is null or original_url ~ '^https?://'),
  accessed_at date,
  sha256 text check (sha256 is null or sha256 ~ '^[0-9a-fA-F]{64}$'),
  width_px integer check (width_px is null or width_px > 0),
  height_px integer check (height_px is null or height_px > 0),
  contains_people boolean not null default false,
  consent_confirmed boolean not null default false,
  is_public boolean not null default false,
  moderation_status text not null default 'pending'
    check (moderation_status in ('pending', 'approved', 'rejected')),
  moderated_by uuid references public.profiles(id) on delete set null,
  moderated_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (bucket, storage_path),
  check (not is_public or moderation_status = 'approved'),
  check (not contains_people or not is_public or consent_confirmed),
  check (license not ilike 'CC BY%' or author is not null or attribution_text is not null)
);

-- ----------------------------------------------------------------------------
-- 9) بلاغات آفات مجهولة مجمعة
-- ----------------------------------------------------------------------------
-- الصف الخام خاص بصاحبه/المشرف، ولا يحتوي موقع أرض دقيقًا: محافظة/مركز فقط،
-- وإحداثيات اختيارية مقربة لخانتين عشريتين كحد أقصى. النشر العام عبر view
-- تجميعي بحد أدنى 5 بلاغات في الخلية (انظر pest_report_aggregates).

create table if not exists public.pest_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid references public.profiles(id) on delete set null,
  plant_scan_id uuid references public.plant_scans(id) on delete set null,
  crop_id uuid references public.crops(id) on delete set null,
  crop_name text not null check (char_length(btrim(crop_name)) between 1 and 160),
  pest_or_disease text not null check (char_length(btrim(pest_or_disease)) between 1 and 200),
  severity text not null default 'medium'
    check (severity in ('low', 'medium', 'high', 'critical', 'unknown')),
  governorate text not null,
  center text,
  coarse_latitude double precision
    check (coarse_latitude is null or (coarse_latitude between -90 and 90
           and round(coarse_latitude::numeric, 2) = coarse_latitude::numeric)),
  coarse_longitude double precision
    check (coarse_longitude is null or (coarse_longitude between -180 and 180
           and round(coarse_longitude::numeric, 2) = coarse_longitude::numeric)),
  observed_at timestamptz not null default now(),
  share_anonymously boolean not null default true,
  notes text check (notes is null or char_length(notes) <= 2000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((coarse_latitude is null) = (coarse_longitude is null))
);

-- ----------------------------------------------------------------------------
-- 10) الإشعارات داخل التطبيق
-- ----------------------------------------------------------------------------
-- المستخدم يقرأ إشعاراته ويعلّمها كمقروءة فقط؛ الإنشاء من الخادم/المشرف.

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  notification_type text not null check (char_length(notification_type) between 1 and 80),
  title text not null check (char_length(btrim(title)) between 1 and 200),
  body text check (body is null or char_length(body) <= 2000),
  entity_type text,
  entity_id uuid,
  data jsonb not null default '{}'::jsonb
    check (jsonb_typeof(data) = 'object' and octet_length(data::text) <= 65536),
  read_at timestamptz,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- ----------------------------------------------------------------------------
-- 11) الفهارس
-- ----------------------------------------------------------------------------

create index if not exists profiles_governorate_center_idx on public.profiles (governorate, center);
create index if not exists public_profiles_location_idx on public.public_profiles (governorate, center);
create index if not exists push_tokens_owner_idx on public.push_tokens (owner_id);
create index if not exists account_deletion_requests_status_idx
  on public.account_deletion_requests (status, requested_at);
create index if not exists sync_outbox_owner_status_idx
  on public.sync_outbox (owner_id, status, received_at);
create index if not exists sync_outbox_pending_idx
  on public.sync_outbox (received_at) where status in ('pending', 'failed');
create index if not exists sync_outbox_kind_idx on public.sync_outbox (kind, status);

create index if not exists farms_owner_idx on public.farms (owner_id, is_active);
create index if not exists farms_location_idx on public.farms (governorate, center, village);
create index if not exists land_plots_farm_idx on public.land_plots (farm_id, is_active);
create index if not exists land_plots_owner_idx on public.land_plots (owner_id);
create index if not exists land_plots_boundary_gin_idx on public.land_plots using gin (boundary_geojson);
create index if not exists farm_crops_farm_status_idx on public.farm_crops (farm_id, status);
create index if not exists farm_crops_plot_idx on public.farm_crops (plot_id);
create index if not exists farm_crops_crop_idx on public.farm_crops (crop_id, season);
create index if not exists plant_scans_owner_created_idx on public.plant_scans (owner_id, created_at desc);
create index if not exists plant_scans_farm_crop_idx on public.plant_scans (farm_crop_id);
create index if not exists farm_tasks_owner_due_idx on public.farm_tasks (owner_id, due_date)
  where completed_at is null;
create index if not exists farm_tasks_farm_crop_idx on public.farm_tasks (farm_crop_id);
create index if not exists history_events_owner_date_idx on public.history_events (owner_id, event_date desc);
create index if not exists history_events_farm_idx on public.history_events (farm_id, event_date desc);

create index if not exists markets_location_idx on public.markets (governorate, center) where is_active;
create index if not exists price_observations_lookup_idx
  on public.price_observations (product_name, governorate, market_name, unit, observed_at desc)
  where verification_status = 'verified';
create index if not exists price_observations_crop_idx
  on public.price_observations (crop_id, observed_at desc) where verification_status = 'verified';
create index if not exists price_observations_pending_idx
  on public.price_observations (created_at) where verification_status = 'pending';
create index if not exists price_observations_submitter_idx on public.price_observations (submitted_by);

create index if not exists crop_offers_active_idx
  on public.crop_offers (crop_name, governorate, center, created_at desc) where status = 'active';
create index if not exists crop_offers_seller_idx on public.crop_offers (seller_id, status);
create index if not exists purchase_requests_offer_idx on public.purchase_requests (offer_id, status);
create index if not exists purchase_requests_buyer_idx on public.purchase_requests (buyer_id, status);
create index if not exists forward_contracts_seller_idx on public.forward_contracts (seller_id, status, delivery_date);
create index if not exists forward_contracts_buyer_idx on public.forward_contracts (buyer_id, status, delivery_date);
create index if not exists shipment_tracking_contract_idx
  on public.shipment_tracking_events (contract_id, event_at desc);
create index if not exists shipment_tracking_purchase_idx
  on public.shipment_tracking_events (purchase_request_id, event_at desc);

create index if not exists equipment_listings_active_idx
  on public.equipment_listings (category, governorate, center) where status = 'active';
create index if not exists equipment_listings_provider_idx on public.equipment_listings (provider_id, status);
create index if not exists labor_listings_active_idx
  on public.labor_listings (governorate, center) where status = 'active';
create index if not exists labor_listings_skills_gin_idx on public.labor_listings using gin (skills);
create index if not exists labor_listings_provider_idx on public.labor_listings (provider_id, status);
create index if not exists landscaping_services_active_idx
  on public.landscaping_services (service_type, governorate, center) where status = 'active';
create index if not exists landscaping_services_provider_idx on public.landscaping_services (provider_id, status);
create index if not exists service_bookings_requester_idx
  on public.service_bookings (requester_id, status, scheduled_start);
create index if not exists service_bookings_provider_idx
  on public.service_bookings (provider_id, status, scheduled_start);
create index if not exists service_requests_open_idx
  on public.service_requests (service_type, governorate, center, created_at desc) where status = 'open';
create index if not exists service_requests_requester_idx on public.service_requests (requester_id, status);
create index if not exists service_requests_provider_idx on public.service_requests (assigned_provider_id, status);
create index if not exists ratings_reviewee_idx on public.ratings (reviewee_id, status, created_at desc);
create index if not exists ratings_booking_idx on public.ratings (booking_id);

create index if not exists satellite_observations_plot_date_idx
  on public.satellite_observations (plot_id, acquired_at desc);
create index if not exists satellite_observations_owner_idx on public.satellite_observations (owner_id);
create index if not exists plot_alerts_owner_unread_idx
  on public.plot_alerts (owner_id, created_at desc) where status = 'unread';
create index if not exists plot_alerts_plot_idx on public.plot_alerts (plot_id, created_at desc);
create index if not exists weather_observations_owner_date_idx
  on public.weather_observations (owner_id, observed_at desc);
create index if not exists weather_observations_farm_idx on public.weather_observations (farm_id, observed_at desc);
create index if not exists weather_observations_plot_idx on public.weather_observations (plot_id, observed_at desc);

create index if not exists digital_twins_owner_idx on public.digital_twins (owner_id, status);
create index if not exists twin_scenarios_twin_idx on public.twin_scenarios (twin_id, status, created_at desc);
create index if not exists twin_scenarios_queue_idx
  on public.twin_scenarios (queued_at) where status = 'queued';

create index if not exists media_assets_public_idx
  on public.media_assets (crop_name_ar, category, condition)
  where is_public and moderation_status = 'approved';
create index if not exists media_assets_owner_idx on public.media_assets (owner_id, moderation_status);
create index if not exists media_assets_tags_gin_idx on public.media_assets using gin (tags);
create index if not exists media_assets_sha256_idx on public.media_assets (sha256) where sha256 is not null;

create index if not exists pest_reports_aggregate_idx
  on public.pest_reports (governorate, center, crop_name, pest_or_disease, observed_at desc)
  where share_anonymously;
create index if not exists pest_reports_reporter_idx on public.pest_reports (reporter_id, created_at desc);

create index if not exists notifications_user_unread_idx
  on public.notifications (user_id, created_at desc) where read_at is null and archived_at is null;
create index if not exists notifications_user_created_idx on public.notifications (user_id, created_at desc);

-- ----------------------------------------------------------------------------
-- 12) Triggers الحماية والاتساق
-- ----------------------------------------------------------------------------
-- RLS وحدها لا تمنع تغيير أعمدة حساسة داخل صف يملكه المستخدم (مثل role أو
-- verification_status). هذه triggers تسد ذلك، وتسمح للمشرف/الخادم فقط.

create or replace function public.guard_profile()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.role = 'admin' then raise exception 'admin role cannot be self-assigned'; end if;
  elsif tg_op = 'UPDATE' then
    if new.id <> old.id or new.role <> old.role
       or new.email is distinct from old.email
       or new.is_active <> old.is_active then
      raise exception 'role, email and active status are managed by the server';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.guard_public_profile()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.is_verified or new.rating_count <> 0 or new.rating_avg is not null then
      raise exception 'verification and ratings are managed by the server';
    end if;
  elsif new.is_verified <> old.is_verified
     or new.rating_count <> old.rating_count
     or new.rating_avg is distinct from old.rating_avg then
    raise exception 'verification and ratings are managed by the server';
  end if;
  return new;
end;
$$;

create or replace function public.guard_price_observation()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.verification_status <> 'pending' or new.verified_by is not null or new.verified_at is not null then
      raise exception 'prices must be verified by an admin or trusted server process';
    end if;
  else
    if old.verification_status <> 'pending' or new.verification_status <> 'pending'
       or new.verified_by is not null or new.verified_at is not null
       or new.submitted_by is distinct from old.submitted_by then
      raise exception 'only a pending price can be edited by its submitter';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.guard_media_asset()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.moderation_status <> 'pending' or new.is_public
       or new.moderated_by is not null or new.moderated_at is not null then
      raise exception 'media must be moderated before publication';
    end if;
  else
    if new.moderation_status <> old.moderation_status
       or new.is_public <> old.is_public
       or new.moderated_by is distinct from old.moderated_by
       or new.moderated_at is distinct from old.moderated_at
       or new.owner_id is distinct from old.owner_id then
      raise exception 'media moderation is managed by an admin or server process';
    end if;
    if old.moderation_status = 'approved'
       and (new.bucket <> old.bucket or new.storage_path <> old.storage_path
            or new.license <> old.license or new.source_url is distinct from old.source_url) then
      raise exception 'approved media source and license are immutable for the owner';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.guard_sync_outbox()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.status <> 'pending' or new.attempts <> 0
       or new.applied_at is not null or new.last_error is not null then
      raise exception 'sync items must start as pending';
    end if;
  else
    if new.owner_id <> old.owner_id
       or new.client_event_id is distinct from old.client_event_id
       or new.received_at <> old.received_at
       or new.attempts <> old.attempts
       or new.applied_at is distinct from old.applied_at
       or new.last_error is distinct from old.last_error then
      raise exception 'sync processing fields are managed by the server';
    end if;
    if old.status not in ('pending', 'failed') or new.status not in ('pending', 'failed') then
      raise exception 'only pending or failed sync items can be edited or retried by the owner';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.guard_account_deletion()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.status <> 'pending' or new.processed_at is not null
       or new.processed_by is not null or new.resolution_note is not null then
      raise exception 'deletion requests must start as pending';
    end if;
  else
    if new.owner_id <> old.owner_id or new.requested_at <> old.requested_at
       or new.processed_at is distinct from old.processed_at
       or new.processed_by is distinct from old.processed_by
       or new.resolution_note is distinct from old.resolution_note then
      raise exception 'deletion processing fields are managed by the server';
    end if;
    if not (old.status = 'pending' and new.status in ('pending', 'cancelled')) then
      raise exception 'the owner can only cancel a pending deletion request';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.guard_notification()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    raise exception 'notifications are created by the server';
  end if;
  -- المستخدم يغيّر read_at/archived_at فقط.
  if (to_jsonb(new) - 'read_at' - 'archived_at' - 'updated_at')
     <> (to_jsonb(old) - 'read_at' - 'archived_at' - 'updated_at') then
    raise exception 'only read/archive state can be changed by the recipient';
  end if;
  return new;
end;
$$;

create or replace function public.guard_plot_alert()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    raise exception 'plot alerts are created by the server';
  end if;
  if (to_jsonb(new) - 'status' - 'read_at' - 'resolved_at' - 'updated_at')
     <> (to_jsonb(old) - 'status' - 'read_at' - 'resolved_at' - 'updated_at')
     or new.status not in ('read', 'resolved', 'dismissed') then
    raise exception 'only alert read/resolved state can be changed by the owner';
  end if;
  return new;
end;
$$;

create or replace function public.guard_twin_scenario()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.status not in ('draft', 'queued') or new.results is not null
       or new.error_message is not null or new.finished_at is not null then
      raise exception 'scenario results are produced by the server';
    end if;
  else
    if new.results is distinct from old.results
       or new.error_message is distinct from old.error_message
       or new.started_at is distinct from old.started_at
       or new.finished_at is distinct from old.finished_at
       or new.owner_id <> old.owner_id or new.twin_id <> old.twin_id then
      raise exception 'scenario results are produced by the server';
    end if;
    if new.status in ('running', 'completed', 'failed') and new.status <> old.status then
      raise exception 'scenario execution state is managed by the server';
    end if;
    if old.status not in ('draft', 'queued') and new.status = 'cancelled' then
      raise exception 'only a draft or queued scenario can be cancelled by the owner';
    end if;
    if old.status <> 'draft'
       and (new.inputs <> old.inputs or new.scenario_type <> old.scenario_type) then
      raise exception 'scenario inputs are immutable after queueing';
    end if;
  end if;
  if new.status = 'queued' and new.queued_at is null then
    new.queued_at := now();
  end if;
  return new;
end;
$$;

create or replace function public.guard_plant_scan()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.status = 'reviewed' or new.reviewed_by is not null or new.reviewed_at is not null then
      raise exception 'scan review is managed by an engineer/admin process';
    end if;
  elsif new.reviewed_by is distinct from old.reviewed_by
     or new.reviewed_at is distinct from old.reviewed_at
     or (new.status = 'reviewed' and old.status <> 'reviewed') then
    raise exception 'scan review is managed by an engineer/admin process';
  end if;
  return new;
end;
$$;

create or replace function public.guard_purchase_request()
returns trigger language plpgsql as $$
declare
  v_seller uuid;
  v_offer public.crop_offers%rowtype;
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    select * into v_offer from public.crop_offers where id = new.offer_id;
    if not found or v_offer.status <> 'active' then
      raise exception 'purchase requests require an active offer';
    end if;
    if new.unit <> v_offer.unit then
      raise exception 'purchase unit must match the offer unit';
    end if;
    if new.quantity > v_offer.quantity then
      raise exception 'purchase quantity exceeds the offer quantity';
    end if;
    return new;
  end if;
  select seller_id into v_seller from public.crop_offers where id = old.offer_id;
  if new.offer_id <> old.offer_id or new.buyer_id <> old.buyer_id then
    raise exception 'purchase request parties are immutable';
  end if;
  if old.status = 'pending' and new.status in ('accepted', 'rejected') then
    if auth.uid() <> v_seller then raise exception 'only the seller can accept or reject'; end if;
    if new.responded_at is null then new.responded_at := now(); end if;
  elsif old.status = 'pending' and new.status = 'cancelled' then
    if auth.uid() <> old.buyer_id then raise exception 'only the buyer can cancel a pending request'; end if;
  elsif old.status = 'accepted' and new.status in ('completed', 'cancelled') then
    if auth.uid() not in (old.buyer_id, v_seller) then raise exception 'only a party can close this request'; end if;
  elsif new.status <> old.status then
    raise exception 'invalid purchase request transition % -> %', old.status, new.status;
  end if;
  if old.status <> 'pending'
     and (new.quantity <> old.quantity or new.unit <> old.unit
          or new.offered_price_per_unit is distinct from old.offered_price_per_unit) then
    raise exception 'purchase terms are immutable after a response';
  end if;
  if auth.uid() = v_seller and old.status = 'pending'
     and (new.quantity <> old.quantity or new.unit <> old.unit
          or new.offered_price_per_unit is distinct from old.offered_price_per_unit
          or new.message is distinct from old.message) then
    raise exception 'the seller can respond but cannot edit the buyer request';
  end if;
  return new;
end;
$$;

create or replace function public.guard_service_booking()
returns trigger language plpgsql as $$
declare
  v_status text;
  v_available boolean;
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.equipment_listing_id is not null then
      select status, is_available into v_status, v_available
      from public.equipment_listings where id = new.equipment_listing_id;
    elsif new.labor_listing_id is not null then
      select status, is_available into v_status, v_available
      from public.labor_listings where id = new.labor_listing_id;
    elsif new.landscaping_service_id is not null then
      select status, is_available into v_status, v_available
      from public.landscaping_services where id = new.landscaping_service_id;
    end if;
    if (new.equipment_listing_id is not null or new.labor_listing_id is not null
        or new.landscaping_service_id is not null)
       and (v_status is distinct from 'active' or not coalesce(v_available, false)) then
      raise exception 'bookings require an active and available listing';
    end if;
    return new;
  end if;
  if new.requester_id <> old.requester_id or new.provider_id <> old.provider_id
     or new.booking_type <> old.booking_type then
    raise exception 'booking parties are immutable';
  end if;
  if old.status = 'pending' and new.status in ('accepted', 'rejected') then
    if auth.uid() <> old.provider_id then raise exception 'only the provider can accept or reject'; end if;
    if new.responded_at is null then new.responded_at := now(); end if;
  elsif new.status = 'cancelled' and old.status in ('pending', 'accepted') then
    if auth.uid() not in (old.requester_id, old.provider_id) then
      raise exception 'only a party can cancel this booking';
    end if;
  elsif old.status = 'accepted' and new.status = 'in_progress' then
    if auth.uid() <> old.provider_id then raise exception 'only the provider can start the booking'; end if;
  elsif old.status = 'in_progress' and new.status = 'completed' then
    if auth.uid() not in (old.requester_id, old.provider_id) then
      raise exception 'only a party can complete this booking';
    end if;
    if new.completed_at is null then new.completed_at := now(); end if;
  elsif new.status = 'disputed' and old.status in ('accepted', 'in_progress', 'completed') then
    if auth.uid() not in (old.requester_id, old.provider_id) then
      raise exception 'only a party can dispute this booking';
    end if;
  elsif new.status <> old.status then
    raise exception 'invalid booking transition % -> %', old.status, new.status;
  end if;
  if old.status <> 'pending'
     and (new.scheduled_start <> old.scheduled_start
          or new.scheduled_end is distinct from old.scheduled_end
          or new.agreed_price is distinct from old.agreed_price
          or new.quantity is distinct from old.quantity) then
    raise exception 'booking terms are immutable after acceptance';
  end if;
  return new;
end;
$$;

create or replace function public.guard_service_request()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.assigned_provider_id is not null then
      raise exception 'a provider is assigned only when the requester accepts a quote';
    end if;
    return new;
  end if;
  if new.requester_id <> old.requester_id then
    raise exception 'service request owner is immutable';
  end if;
  -- مقدم الخدمة المعيّن يحرّك التنفيذ فقط، ولا يعيّن نفسه ولا يعدّل الطلب.
  if auth.uid() = old.assigned_provider_id and auth.uid() <> old.requester_id then
    if (to_jsonb(new) - 'status' - 'updated_at') <> (to_jsonb(old) - 'status' - 'updated_at') then
      raise exception 'the assigned provider can only update execution status';
    end if;
    if not ((old.status = 'accepted' and new.status = 'in_progress')
         or (old.status = 'in_progress' and new.status = 'completed')) then
      raise exception 'invalid service request transition % -> %', old.status, new.status;
    end if;
    return new;
  end if;
  if auth.uid() <> old.requester_id then
    raise exception 'only the requester or assigned provider can update this request';
  end if;
  if new.status = 'accepted' and old.status in ('open', 'quoted')
     and new.assigned_provider_id is null then
    raise exception 'an accepted request needs an assigned provider';
  end if;
  if new.status <> old.status
     and not ((old.status = 'open' and new.status in ('quoted', 'accepted', 'cancelled'))
           or (old.status = 'quoted' and new.status in ('accepted', 'cancelled'))
           or (old.status = 'accepted' and new.status = 'cancelled')) then
    raise exception 'invalid service request transition % -> %', old.status, new.status;
  end if;
  return new;
end;
$$;

create or replace function public.guard_forward_contract()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.seller_id is null or new.buyer_id is null then
      raise exception 'a new contract needs both parties';
    end if;
    -- لا يوقّع منشئ العقد نيابة عن الطرف الآخر.
    if auth.uid() = new.seller_id and new.buyer_signed_at is not null then
      raise exception 'the buyer must sign for themselves';
    end if;
    if auth.uid() = new.buyer_id and new.seller_signed_at is not null then
      raise exception 'the seller must sign for themselves';
    end if;
    return new;
  end if;
  if new.seller_id is distinct from old.seller_id or new.buyer_id is distinct from old.buyer_id
     or new.offer_id is distinct from old.offer_id
     or new.purchase_request_id is distinct from old.purchase_request_id then
    raise exception 'contract parties and references are immutable';
  end if;
  if new.seller_signed_at is distinct from old.seller_signed_at and auth.uid() <> old.seller_id then
    raise exception 'only the seller can set the seller signature';
  end if;
  if new.buyer_signed_at is distinct from old.buyer_signed_at and auth.uid() <> old.buyer_id then
    raise exception 'only the buyer can set the buyer signature';
  end if;
  if old.seller_signed_at is not null and old.buyer_signed_at is not null
     and (new.crop_name <> old.crop_name or new.quantity <> old.quantity
          or new.unit <> old.unit
          or new.agreed_price_per_unit <> old.agreed_price_per_unit
          or new.delivery_date <> old.delivery_date
          or new.terms is distinct from old.terms) then
    raise exception 'signed contract terms are immutable';
  end if;
  if new.seller_signed_at is not null and new.buyer_signed_at is not null
     and new.status in ('draft', 'proposed') then
    new.status := 'signed';
  end if;
  return new;
end;
$$;

create or replace function public.guard_rating()
returns trigger language plpgsql as $$
declare
  v_booking public.service_bookings%rowtype;
begin
  if tg_op = 'INSERT' then
    select * into v_booking from public.service_bookings where id = new.booking_id;
    if not found or v_booking.status <> 'completed' then
      raise exception 'ratings require a completed booking';
    end if;
    if not ((new.reviewer_id = v_booking.requester_id and new.reviewee_id = v_booking.provider_id)
         or (new.reviewer_id = v_booking.provider_id and new.reviewee_id = v_booking.requester_id)) then
      raise exception 'reviewer and reviewee must be the two booking parties';
    end if;
    if not (public.is_privileged() or public.is_admin()) and new.status <> 'published' then
      raise exception 'rating moderation is managed by an admin';
    end if;
  else
    if new.booking_id <> old.booking_id
       or new.reviewer_id is distinct from old.reviewer_id
       or new.reviewee_id is distinct from old.reviewee_id then
      raise exception 'rating parties are immutable';
    end if;
    if not (public.is_privileged() or public.is_admin()) and new.status <> old.status then
      raise exception 'rating moderation is managed by an admin';
    end if;
  end if;
  return new;
end;
$$;

-- اتساق الملكية بين الجداول المرتبطة (RLS وحدها لا تمنع ربط قطعة شخص آخر
-- بمزرعتك إذا عرفت UUID الخاص بها).
create or replace function public.validate_ownership_links()
returns trigger language plpgsql as $$
declare
  v_owner uuid;
  v_farm uuid;
begin
  if tg_table_name = 'land_plots' then
    select owner_id into v_owner from public.farms where id = new.farm_id;
    if v_owner is distinct from new.owner_id then raise exception 'plot owner must match farm owner'; end if;

  elsif tg_table_name = 'farm_crops' then
    select owner_id into v_owner from public.farms where id = new.farm_id;
    if new.plot_id is not null then
      select farm_id into v_farm from public.land_plots where id = new.plot_id;
      if v_farm is distinct from new.farm_id then raise exception 'plot must belong to the same farm'; end if;
    end if;

  elsif tg_table_name in ('farm_tasks', 'history_events', 'plant_scans') then
    if tg_table_name <> 'plant_scans' then
      if new.plot_id is not null then
        select owner_id into v_owner from public.land_plots where id = new.plot_id;
        if v_owner is distinct from new.owner_id then raise exception 'plot belongs to another user'; end if;
      end if;
    end if;
    if new.farm_crop_id is not null then
      select f.owner_id into v_owner
      from public.farm_crops fc join public.farms f on f.id = fc.farm_id
      where fc.id = new.farm_crop_id;
      if v_owner is distinct from new.owner_id then raise exception 'farm crop belongs to another user'; end if;
    end if;
    if tg_table_name = 'history_events' then
      if new.farm_id is not null then
        select owner_id into v_owner from public.farms where id = new.farm_id;
        if v_owner is distinct from new.owner_id then raise exception 'farm belongs to another user'; end if;
      end if;
    end if;

  elsif tg_table_name = 'crop_offers' then
    if new.farm_crop_id is not null then
      select f.owner_id into v_owner
      from public.farm_crops fc join public.farms f on f.id = fc.farm_id
      where fc.id = new.farm_crop_id;
      if v_owner is distinct from new.seller_id then raise exception 'offer crop belongs to another user'; end if;
    end if;

  elsif tg_table_name in ('satellite_observations', 'plot_alerts') then
    select owner_id into v_owner from public.land_plots where id = new.plot_id;
    if v_owner is distinct from new.owner_id then raise exception 'observation owner must match plot owner'; end if;

  elsif tg_table_name = 'weather_observations' then
    if new.farm_id is not null then
      select owner_id into v_owner from public.farms where id = new.farm_id;
      if v_owner is distinct from new.owner_id then raise exception 'weather farm belongs to another user'; end if;
    end if;
    if new.plot_id is not null then
      select owner_id into v_owner from public.land_plots where id = new.plot_id;
      if v_owner is distinct from new.owner_id then raise exception 'weather plot belongs to another user'; end if;
    end if;

  elsif tg_table_name = 'digital_twins' then
    if new.farm_id is not null then
      select owner_id into v_owner from public.farms where id = new.farm_id;
      if v_owner is distinct from new.owner_id then raise exception 'twin farm belongs to another user'; end if;
    end if;
    if new.plot_id is not null then
      select owner_id, farm_id into v_owner, v_farm from public.land_plots where id = new.plot_id;
      if v_owner is distinct from new.owner_id then raise exception 'twin plot belongs to another user'; end if;
      if new.farm_id is not null and v_farm is distinct from new.farm_id then
        raise exception 'twin plot must belong to the twin farm';
      end if;
    end if;

  elsif tg_table_name = 'twin_scenarios' then
    select owner_id into v_owner from public.digital_twins where id = new.twin_id;
    if v_owner is distinct from new.owner_id then raise exception 'scenario owner must match twin owner'; end if;

  elsif tg_table_name = 'service_bookings' then
    if new.equipment_listing_id is not null then
      select provider_id into v_owner from public.equipment_listings where id = new.equipment_listing_id;
      if v_owner is distinct from new.provider_id then raise exception 'provider must own the equipment listing'; end if;
    end if;
    if new.labor_listing_id is not null then
      select provider_id into v_owner from public.labor_listings where id = new.labor_listing_id;
      if v_owner is distinct from new.provider_id then raise exception 'provider must own the labor listing'; end if;
    end if;
    if new.landscaping_service_id is not null then
      select provider_id into v_owner from public.landscaping_services where id = new.landscaping_service_id;
      if v_owner is distinct from new.provider_id then raise exception 'provider must own the landscaping service'; end if;
    end if;
    if new.farm_id is not null then
      select owner_id into v_owner from public.farms where id = new.farm_id;
      if v_owner is distinct from new.requester_id then raise exception 'booking farm belongs to another user'; end if;
    end if;

  elsif tg_table_name = 'service_requests' then
    if new.landscaping_service_id is not null and new.assigned_provider_id is not null then
      select provider_id into v_owner from public.landscaping_services where id = new.landscaping_service_id;
      if v_owner is distinct from new.assigned_provider_id then
        raise exception 'assigned provider must own the landscaping service';
      end if;
    end if;
  end if;
  return new;
end;
$$;

-- إنشاء/إعادة إنشاء triggers: updated_at + الحماية + اتساق الملكية.
do $$
declare
  r record;
  t text;
begin
  foreach t in array array[
    'profiles','public_profiles','push_tokens','account_deletion_requests','sync_outbox',
    'farms','land_plots','crops','farm_crops','plant_scans','farm_tasks','history_events',
    'markets','price_observations','crop_offers','purchase_requests','forward_contracts',
    'equipment_listings','labor_listings','landscaping_services','service_bookings',
    'service_requests','service_request_private_details','ratings',
    'satellite_observations','plot_alerts','weather_observations',
    'digital_twins','twin_scenarios','media_assets','pest_reports','notifications'
  ] loop
    execute format('drop trigger if exists %I on public.%I', t || '_set_updated_at', t);
    execute format(
      'create trigger %I before update on public.%I for each row execute function public.set_updated_at()',
      t || '_set_updated_at', t);
  end loop;

  for r in
    select * from (values
      ('profiles', 'guard_profile'),
      ('public_profiles', 'guard_public_profile'),
      ('price_observations', 'guard_price_observation'),
      ('media_assets', 'guard_media_asset'),
      ('sync_outbox', 'guard_sync_outbox'),
      ('account_deletion_requests', 'guard_account_deletion'),
      ('notifications', 'guard_notification'),
      ('plot_alerts', 'guard_plot_alert'),
      ('twin_scenarios', 'guard_twin_scenario'),
      ('plant_scans', 'guard_plant_scan'),
      ('purchase_requests', 'guard_purchase_request'),
      ('service_bookings', 'guard_service_booking'),
      ('service_requests', 'guard_service_request'),
      ('forward_contracts', 'guard_forward_contract'),
      ('ratings', 'guard_rating')
    ) as x(tbl, fn)
  loop
    execute format('drop trigger if exists %I on public.%I', r.tbl || '_guard', r.tbl);
    execute format(
      'create trigger %I before insert or update on public.%I for each row execute function public.%I()',
      r.tbl || '_guard', r.tbl, r.fn);
  end loop;

  foreach t in array array[
    'land_plots','farm_crops','farm_tasks','history_events','plant_scans','crop_offers',
    'satellite_observations','plot_alerts','weather_observations',
    'digital_twins','twin_scenarios','service_bookings','service_requests'
  ] loop
    execute format('drop trigger if exists %I on public.%I', t || '_ownership_links', t);
    execute format(
      'create trigger %I before insert or update on public.%I for each row execute function public.validate_ownership_links()',
      t || '_ownership_links', t);
  end loop;
end;
$$;

-- ----------------------------------------------------------------------------
-- 13) Row Level Security
-- ----------------------------------------------------------------------------
-- القاعدة: الخاص لصاحبه، العام المنشور فقط للزائر، والمشرف له سياسة شاملة.
-- service_role يتجاوز RLS ولا يوضع في التطبيق إطلاقًا.

do $$
declare
  t text;
begin
  foreach t in array array[
    'profiles','public_profiles','push_tokens','account_deletion_requests','sync_outbox',
    'farms','land_plots','crops','farm_crops','plant_scans','farm_tasks','history_events',
    'markets','price_observations','crop_offers','purchase_requests','forward_contracts',
    'shipment_tracking_events','equipment_listings','labor_listings','landscaping_services',
    'service_bookings','service_requests','service_request_private_details','ratings',
    'satellite_observations','plot_alerts','weather_observations',
    'digital_twins','twin_scenarios','media_assets','pest_reports','notifications'
  ] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists %I on public.%I', t || '_admin_all', t);
    execute format(
      'create policy %I on public.%I for all to authenticated '
      'using (public.is_admin()) with check (public.is_admin())',
      t || '_admin_all', t);
  end loop;
end;
$$;

-- الحسابات والملف العام
drop policy if exists profiles_select_own on public.profiles;
create policy profiles_select_own on public.profiles
  for select to authenticated using (auth.uid() = id);
drop policy if exists profiles_insert_own on public.profiles;
create policy profiles_insert_own on public.profiles
  for insert to authenticated with check (auth.uid() = id);
drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own on public.profiles
  for update to authenticated using (auth.uid() = id) with check (auth.uid() = id);
-- لا سياسة delete للمستخدم: حذف الحساب عملية خادمية موثقة.

drop policy if exists public_profiles_select_public on public.public_profiles;
create policy public_profiles_select_public on public.public_profiles
  for select to anon, authenticated using (true);
drop policy if exists public_profiles_insert_own on public.public_profiles;
create policy public_profiles_insert_own on public.public_profiles
  for insert to authenticated with check (auth.uid() = id);
drop policy if exists public_profiles_update_own on public.public_profiles;
create policy public_profiles_update_own on public.public_profiles
  for update to authenticated using (auth.uid() = id) with check (auth.uid() = id);
drop policy if exists public_profiles_delete_own on public.public_profiles;
create policy public_profiles_delete_own on public.public_profiles
  for delete to authenticated using (auth.uid() = id);

drop policy if exists push_tokens_all_own on public.push_tokens;
create policy push_tokens_all_own on public.push_tokens
  for all to authenticated
  using (auth.uid() = owner_id) with check (auth.uid() = owner_id);

drop policy if exists account_deletion_requests_select_own on public.account_deletion_requests;
create policy account_deletion_requests_select_own on public.account_deletion_requests
  for select to authenticated using (auth.uid() = owner_id);
drop policy if exists account_deletion_requests_insert_own on public.account_deletion_requests;
create policy account_deletion_requests_insert_own on public.account_deletion_requests
  for insert to authenticated
  with check (auth.uid() = owner_id and status = 'pending');
drop policy if exists account_deletion_requests_update_own on public.account_deletion_requests;
create policy account_deletion_requests_update_own on public.account_deletion_requests
  for update to authenticated
  using (auth.uid() = owner_id and status = 'pending')
  with check (auth.uid() = owner_id and status in ('pending', 'cancelled'));

drop policy if exists sync_outbox_all_own on public.sync_outbox;
drop policy if exists sync_outbox_select_own on public.sync_outbox;
create policy sync_outbox_select_own on public.sync_outbox
  for select to authenticated using (auth.uid() = owner_id);
drop policy if exists sync_outbox_insert_own on public.sync_outbox;
create policy sync_outbox_insert_own on public.sync_outbox
  for insert to authenticated
  with check (auth.uid() = owner_id and status = 'pending');
drop policy if exists sync_outbox_update_own on public.sync_outbox;
create policy sync_outbox_update_own on public.sync_outbox
  for update to authenticated
  using (auth.uid() = owner_id and status in ('pending', 'failed'))
  with check (auth.uid() = owner_id and status in ('pending', 'failed'));
drop policy if exists sync_outbox_delete_own on public.sync_outbox;
create policy sync_outbox_delete_own on public.sync_outbox
  for delete to authenticated
  using (auth.uid() = owner_id and status in ('pending', 'failed'));

-- المزارع والقطع والمحاصيل والفحوصات والمهام والسجل
drop policy if exists farms_all_own on public.farms;
create policy farms_all_own on public.farms
  for all to authenticated
  using (auth.uid() = owner_id) with check (auth.uid() = owner_id);

drop policy if exists land_plots_all_own on public.land_plots;
create policy land_plots_all_own on public.land_plots
  for all to authenticated
  using (auth.uid() = owner_id) with check (auth.uid() = owner_id);

drop policy if exists crops_select_public on public.crops;
create policy crops_select_public on public.crops
  for select to anon, authenticated using (true);
-- كتابة المحاصيل المرجعية للمشرف/الخادم فقط عبر سياسة admin.

drop policy if exists farm_crops_all_own on public.farm_crops;
create policy farm_crops_all_own on public.farm_crops
  for all to authenticated
  using (exists (select 1 from public.farms f
                 where f.id = farm_id and f.owner_id = auth.uid()))
  with check (exists (select 1 from public.farms f
                      where f.id = farm_id and f.owner_id = auth.uid()));

drop policy if exists plant_scans_all_own on public.plant_scans;
create policy plant_scans_all_own on public.plant_scans
  for all to authenticated
  using (auth.uid() = owner_id) with check (auth.uid() = owner_id);

drop policy if exists farm_tasks_all_own on public.farm_tasks;
create policy farm_tasks_all_own on public.farm_tasks
  for all to authenticated
  using (auth.uid() = owner_id) with check (auth.uid() = owner_id);

drop policy if exists history_events_all_own on public.history_events;
create policy history_events_all_own on public.history_events
  for all to authenticated
  using (auth.uid() = owner_id) with check (auth.uid() = owner_id);

-- الأسواق والأسعار: العام هو المعتمد فقط.
drop policy if exists markets_select_active on public.markets;
create policy markets_select_active on public.markets
  for select to anon, authenticated using (is_active);

drop policy if exists price_observations_select_verified on public.price_observations;
create policy price_observations_select_verified on public.price_observations
  for select to anon, authenticated using (verification_status = 'verified');
drop policy if exists price_observations_select_own on public.price_observations;
create policy price_observations_select_own on public.price_observations
  for select to authenticated using (auth.uid() = submitted_by);
drop policy if exists price_observations_insert_own on public.price_observations;
create policy price_observations_insert_own on public.price_observations
  for insert to authenticated
  with check (auth.uid() = submitted_by and verification_status = 'pending');
drop policy if exists price_observations_update_own_pending on public.price_observations;
create policy price_observations_update_own_pending on public.price_observations
  for update to authenticated
  using (auth.uid() = submitted_by and verification_status = 'pending')
  with check (auth.uid() = submitted_by and verification_status = 'pending');
drop policy if exists price_observations_delete_own_pending on public.price_observations;
create policy price_observations_delete_own_pending on public.price_observations
  for delete to authenticated
  using (auth.uid() = submitted_by and verification_status = 'pending');

-- عروض المحصول وطلبات الشراء والعقود والتتبع
drop policy if exists crop_offers_select_active on public.crop_offers;
create policy crop_offers_select_active on public.crop_offers
  for select to anon, authenticated
  using (status = 'active' and (available_until is null or available_until >= current_date));
drop policy if exists crop_offers_all_own on public.crop_offers;
drop policy if exists crop_offers_select_own on public.crop_offers;
create policy crop_offers_select_own on public.crop_offers
  for select to authenticated using (auth.uid() = seller_id);
drop policy if exists crop_offers_insert_own on public.crop_offers;
create policy crop_offers_insert_own on public.crop_offers
  for insert to authenticated with check (auth.uid() = seller_id);
drop policy if exists crop_offers_update_own on public.crop_offers;
create policy crop_offers_update_own on public.crop_offers
  for update to authenticated
  using (auth.uid() = seller_id) with check (auth.uid() = seller_id);
drop policy if exists crop_offers_delete_own on public.crop_offers;
create policy crop_offers_delete_own on public.crop_offers
  for delete to authenticated
  using (auth.uid() = seller_id and status in ('draft', 'cancelled', 'expired'));

drop policy if exists purchase_requests_select_party on public.purchase_requests;
create policy purchase_requests_select_party on public.purchase_requests
  for select to authenticated
  using (auth.uid() = buyer_id
         or exists (select 1 from public.crop_offers o
                    where o.id = offer_id and o.seller_id = auth.uid()));
drop policy if exists purchase_requests_insert_buyer on public.purchase_requests;
create policy purchase_requests_insert_buyer on public.purchase_requests
  for insert to authenticated
  with check (auth.uid() = buyer_id and status = 'pending'
              and exists (select 1 from public.crop_offers o
                          where o.id = offer_id and o.status = 'active'
                            and o.seller_id <> auth.uid()));
drop policy if exists purchase_requests_update_party on public.purchase_requests;
create policy purchase_requests_update_party on public.purchase_requests
  for update to authenticated
  using (auth.uid() = buyer_id
         or exists (select 1 from public.crop_offers o
                    where o.id = offer_id and o.seller_id = auth.uid()))
  with check (auth.uid() = buyer_id
              or exists (select 1 from public.crop_offers o
                         where o.id = offer_id and o.seller_id = auth.uid()));
drop policy if exists purchase_requests_delete_buyer_pending on public.purchase_requests;
create policy purchase_requests_delete_buyer_pending on public.purchase_requests
  for delete to authenticated
  using (auth.uid() = buyer_id and status = 'pending');

drop policy if exists forward_contracts_select_party on public.forward_contracts;
create policy forward_contracts_select_party on public.forward_contracts
  for select to authenticated
  using (auth.uid() in (seller_id, buyer_id));
drop policy if exists forward_contracts_insert_party on public.forward_contracts;
create policy forward_contracts_insert_party on public.forward_contracts
  for insert to authenticated
  with check (seller_id is not null and buyer_id is not null
              and auth.uid() in (seller_id, buyer_id));
drop policy if exists forward_contracts_update_party on public.forward_contracts;
create policy forward_contracts_update_party on public.forward_contracts
  for update to authenticated
  using (auth.uid() in (seller_id, buyer_id))
  with check (auth.uid() in (seller_id, buyer_id));
-- لا حذف لعقد من التطبيق؛ الإلغاء حالة موثقة.

drop policy if exists shipment_tracking_select_party on public.shipment_tracking_events;
create policy shipment_tracking_select_party on public.shipment_tracking_events
  for select to authenticated
  using (
    exists (select 1 from public.forward_contracts c
            where c.id = contract_id and auth.uid() in (c.seller_id, c.buyer_id))
    or exists (select 1 from public.purchase_requests p
               join public.crop_offers o on o.id = p.offer_id
               where p.id = purchase_request_id
                 and auth.uid() in (p.buyer_id, o.seller_id))
  );
drop policy if exists shipment_tracking_insert_party on public.shipment_tracking_events;
create policy shipment_tracking_insert_party on public.shipment_tracking_events
  for insert to authenticated
  with check (
    auth.uid() = actor_id
    and (
      exists (select 1 from public.forward_contracts c
              where c.id = contract_id and auth.uid() in (c.seller_id, c.buyer_id))
      or exists (select 1 from public.purchase_requests p
                 join public.crop_offers o on o.id = p.offer_id
                 where p.id = purchase_request_id
                   and auth.uid() in (p.buyer_id, o.seller_id))
    )
  );
-- أحداث التتبع لا تُعدّل ولا تُحذف من التطبيق.

-- المعدات والعمالة واللاندسكيب: النشط عام، والمسودة خاصة.
drop policy if exists equipment_listings_select_active on public.equipment_listings;
create policy equipment_listings_select_active on public.equipment_listings
  for select to anon, authenticated using (status = 'active');
drop policy if exists equipment_listings_all_own on public.equipment_listings;
create policy equipment_listings_all_own on public.equipment_listings
  for all to authenticated
  using (auth.uid() = provider_id) with check (auth.uid() = provider_id);

drop policy if exists labor_listings_select_active on public.labor_listings;
create policy labor_listings_select_active on public.labor_listings
  for select to anon, authenticated using (status = 'active');
drop policy if exists labor_listings_all_own on public.labor_listings;
create policy labor_listings_all_own on public.labor_listings
  for all to authenticated
  using (auth.uid() = provider_id) with check (auth.uid() = provider_id);

drop policy if exists landscaping_services_select_active on public.landscaping_services;
create policy landscaping_services_select_active on public.landscaping_services
  for select to anon, authenticated using (status = 'active');
drop policy if exists landscaping_services_all_own on public.landscaping_services;
create policy landscaping_services_all_own on public.landscaping_services
  for all to authenticated
  using (auth.uid() = provider_id) with check (auth.uid() = provider_id);

drop policy if exists service_bookings_select_party on public.service_bookings;
create policy service_bookings_select_party on public.service_bookings
  for select to authenticated
  using (auth.uid() in (requester_id, provider_id));
drop policy if exists service_bookings_insert_requester on public.service_bookings;
create policy service_bookings_insert_requester on public.service_bookings
  for insert to authenticated
  with check (auth.uid() = requester_id and status = 'pending');
drop policy if exists service_bookings_update_party on public.service_bookings;
create policy service_bookings_update_party on public.service_bookings
  for update to authenticated
  using (auth.uid() in (requester_id, provider_id))
  with check (auth.uid() in (requester_id, provider_id));
drop policy if exists service_bookings_delete_requester_pending on public.service_bookings;
create policy service_bookings_delete_requester_pending on public.service_bookings
  for delete to authenticated
  using (auth.uid() = requester_id and status = 'pending');

-- طلب مفتوح يراه مقدم خدمة لديه إعلان نشط (موقع تقريبي فقط في هذا الجدول).
drop policy if exists service_requests_select_party_or_provider on public.service_requests;
create policy service_requests_select_party_or_provider on public.service_requests
  for select to authenticated
  using (
    auth.uid() in (requester_id, assigned_provider_id)
    or (status = 'open' and (
      exists (select 1 from public.landscaping_services s
              where s.provider_id = auth.uid() and s.status = 'active')
      or exists (select 1 from public.equipment_listings e
                 where e.provider_id = auth.uid() and e.status = 'active')
      or exists (select 1 from public.labor_listings l
                 where l.provider_id = auth.uid() and l.status = 'active')
    ))
  );
drop policy if exists service_requests_insert_requester on public.service_requests;
create policy service_requests_insert_requester on public.service_requests
  for insert to authenticated
  with check (auth.uid() = requester_id and status = 'open');
drop policy if exists service_requests_update_party on public.service_requests;
create policy service_requests_update_party on public.service_requests
  for update to authenticated
  using (auth.uid() in (requester_id, assigned_provider_id))
  with check (auth.uid() in (requester_id, assigned_provider_id));
drop policy if exists service_requests_delete_requester_open on public.service_requests;
create policy service_requests_delete_requester_open on public.service_requests
  for delete to authenticated
  using (auth.uid() = requester_id and status = 'open');

drop policy if exists service_request_private_select_party on public.service_request_private_details;
create policy service_request_private_select_party on public.service_request_private_details
  for select to authenticated
  using (exists (select 1 from public.service_requests r
                 where r.id = request_id
                   and auth.uid() in (r.requester_id, r.assigned_provider_id)));
drop policy if exists service_request_private_write_requester on public.service_request_private_details;
create policy service_request_private_write_requester on public.service_request_private_details
  for all to authenticated
  using (exists (select 1 from public.service_requests r
                 where r.id = request_id and r.requester_id = auth.uid()))
  with check (exists (select 1 from public.service_requests r
                      where r.id = request_id and r.requester_id = auth.uid()));

drop policy if exists ratings_select_published on public.ratings;
create policy ratings_select_published on public.ratings
  for select to anon, authenticated using (status = 'published');
drop policy if exists ratings_select_own on public.ratings;
create policy ratings_select_own on public.ratings
  for select to authenticated using (auth.uid() = reviewer_id);
drop policy if exists ratings_insert_reviewer on public.ratings;
create policy ratings_insert_reviewer on public.ratings
  for insert to authenticated with check (auth.uid() = reviewer_id);
drop policy if exists ratings_update_reviewer on public.ratings;
create policy ratings_update_reviewer on public.ratings
  for update to authenticated
  using (auth.uid() = reviewer_id) with check (auth.uid() = reviewer_id);
drop policy if exists ratings_delete_reviewer on public.ratings;
create policy ratings_delete_reviewer on public.ratings
  for delete to authenticated using (auth.uid() = reviewer_id);

-- الاستشعار والطقس: قراءة المالك فقط، والكتابة خادمية/مشرف.
drop policy if exists satellite_observations_select_own on public.satellite_observations;
create policy satellite_observations_select_own on public.satellite_observations
  for select to authenticated using (auth.uid() = owner_id);

drop policy if exists weather_observations_select_own on public.weather_observations;
create policy weather_observations_select_own on public.weather_observations
  for select to authenticated using (auth.uid() = owner_id);

drop policy if exists plot_alerts_select_own on public.plot_alerts;
create policy plot_alerts_select_own on public.plot_alerts
  for select to authenticated using (auth.uid() = owner_id);
drop policy if exists plot_alerts_update_own on public.plot_alerts;
create policy plot_alerts_update_own on public.plot_alerts
  for update to authenticated
  using (auth.uid() = owner_id) with check (auth.uid() = owner_id);

-- التوأم الرقمي والسيناريوهات
drop policy if exists digital_twins_all_own on public.digital_twins;
create policy digital_twins_all_own on public.digital_twins
  for all to authenticated
  using (auth.uid() = owner_id) with check (auth.uid() = owner_id);

drop policy if exists twin_scenarios_all_own on public.twin_scenarios;
create policy twin_scenarios_all_own on public.twin_scenarios
  for all to authenticated
  using (auth.uid() = owner_id) with check (auth.uid() = owner_id);

-- مكتبة الصور: العام المعتمد فقط، وصاحب الرفع يرى رفعه.
drop policy if exists media_assets_select_public_approved on public.media_assets;
create policy media_assets_select_public_approved on public.media_assets
  for select to anon, authenticated
  using (is_public and moderation_status = 'approved');
drop policy if exists media_assets_all_own on public.media_assets;
drop policy if exists media_assets_select_own on public.media_assets;
create policy media_assets_select_own on public.media_assets
  for select to authenticated using (auth.uid() = owner_id);
drop policy if exists media_assets_insert_own on public.media_assets;
create policy media_assets_insert_own on public.media_assets
  for insert to authenticated with check (auth.uid() = owner_id);
drop policy if exists media_assets_update_own on public.media_assets;
create policy media_assets_update_own on public.media_assets
  for update to authenticated
  using (auth.uid() = owner_id) with check (auth.uid() = owner_id);
drop policy if exists media_assets_delete_own on public.media_assets;
create policy media_assets_delete_own on public.media_assets
  for delete to authenticated
  using (auth.uid() = owner_id and moderation_status <> 'approved');

-- بلاغات الآفات الخام خاصة؛ العام هو التجميع فقط.
drop policy if exists pest_reports_all_own on public.pest_reports;
create policy pest_reports_all_own on public.pest_reports
  for all to authenticated
  using (auth.uid() = reporter_id) with check (auth.uid() = reporter_id);

-- الإشعارات: قراءة وتعليم كمقروءة لصاحبها فقط.
drop policy if exists notifications_select_own on public.notifications;
create policy notifications_select_own on public.notifications
  for select to authenticated using (auth.uid() = user_id);
drop policy if exists notifications_update_own on public.notifications;
create policy notifications_update_own on public.notifications
  for update to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- ----------------------------------------------------------------------------
-- 14) Views عامة آمنة
-- ----------------------------------------------------------------------------

-- تجميع بلاغات الآفات بلا أسماء/هواتف/مواقع أراضٍ، وبحد أدنى 5 بلاغات
-- في خلية (محافظة + مركز + محصول + آفة + أسبوع) حتى لا يُستدل على مزارع.
-- هذا view مقصود أن يتجاوز RLS الصفوف الخام لأنه لا يعرض إلا التجميع.
create or replace view public.pest_report_aggregates as
select
  governorate,
  center,
  crop_name,
  pest_or_disease,
  date_trunc('week', observed_at)::date as week_start,
  count(*)::integer as reports_count,
  count(*) filter (where severity in ('high', 'critical'))::integer as high_severity_count,
  max(observed_at)::date as latest_observed_date
from public.pest_reports
where share_anonymously
group by governorate, center, crop_name, pest_or_disease, date_trunc('week', observed_at)
having count(*) >= 5;

-- أحدث سعر معتمد لكل منتج/سوق/وحدة. security_invoker يجعل RLS الأسعار
-- (المعتمد فقط للجمهور) ينطبق على قارئ الـ view.
create or replace view public.latest_verified_prices
with (security_invoker = true) as
select distinct on (product_name, market_name, governorate, unit, unit_quantity)
  id, crop_id, product_name, product_type, market_id, market_name,
  governorate, center, price_min, price_max, price_avg, currency,
  unit, unit_label, unit_quantity, source_name, source_url, source_type,
  observed_at, published_at, verified_at
from public.price_observations
where verification_status = 'verified'
order by product_name, market_name, governorate, unit, unit_quantity, observed_at desc;

-- ----------------------------------------------------------------------------
-- 15) صلاحيات الجداول والدوال (RLS تظل هي الحارس الفعلي للصفوف)
-- ----------------------------------------------------------------------------

do $$
declare
  t text;
begin
  -- صلاحية الجدول للمستخدم المسجل، وRLS تحدد الصفوف والعمليات المسموحة
  -- فعليًا (بما فيها كتابة المشرف في جداول الخادم مثل الأسواق والإشعارات).
  foreach t in array array[
    'profiles','public_profiles','push_tokens','account_deletion_requests','sync_outbox',
    'farms','land_plots','crops','farm_crops','plant_scans','farm_tasks','history_events',
    'markets','price_observations','crop_offers','purchase_requests','forward_contracts',
    'shipment_tracking_events','equipment_listings','labor_listings','landscaping_services',
    'service_bookings','service_requests','service_request_private_details','ratings',
    'satellite_observations','plot_alerts','weather_observations',
    'digital_twins','twin_scenarios','media_assets','pest_reports','notifications'
  ] loop
    execute format('revoke all on table public.%I from anon', t);
    execute format('grant select, insert, update, delete on table public.%I to authenticated', t);
    execute format('grant all on table public.%I to service_role', t);
  end loop;

  -- قراءة عامة للمنشور فقط؛ RLS تحدد الصفوف الظاهرة.
  foreach t in array array[
    'public_profiles','crops','markets','price_observations','crop_offers',
    'equipment_listings','labor_listings','landscaping_services','ratings','media_assets'
  ] loop
    execute format('grant select on table public.%I to anon', t);
  end loop;
end;
$$;

revoke all on table public.pest_report_aggregates from public;
revoke all on table public.latest_verified_prices from public;
grant select on table public.pest_report_aggregates to anon, authenticated, service_role;
grant select on table public.latest_verified_prices to anon, authenticated, service_role;

-- is_admin تُستدعى داخل سياسات قد يقيّمها anon؛ ترجع false له ولا تكشف بيانات.
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to anon, authenticated, service_role;
revoke all on function public.is_privileged() from public;
grant execute on function public.is_privileged() to authenticated, service_role;
revoke all on function public.set_updated_at() from public;
revoke all on function public.validate_ownership_links() from public;

-- دوال triggers ليست API عامة.
do $$
declare
  f text;
begin
  foreach f in array array[
    'guard_profile','guard_public_profile','guard_price_observation','guard_media_asset',
    'guard_sync_outbox','guard_account_deletion','guard_notification','guard_plot_alert',
    'guard_twin_scenario','guard_plant_scan','guard_purchase_request','guard_service_booking',
    'guard_service_request','guard_forward_contract','guard_rating'
  ] loop
    execute format('revoke all on function public.%I() from public, anon, authenticated', f);
  end loop;
end;
$$;

-- ----------------------------------------------------------------------------
-- 16) Storage buckets وسياسات الصور/المستندات
-- ----------------------------------------------------------------------------
-- اتفاق المسارات:
--   الخاص:  <auth.uid()>/...        مثال plant-scans/<uid>/2026/scan.jpg
--   العام:  approved/... أو مسارات manifest في plant-library
-- الرفع الجديد للمكتبة/السوق يذهب أولًا إلى media-staging الخاص، وبعد
-- الاعتماد تنسخه عملية خادمية/مشرف إلى public-media أو plant-library.
-- تنبيه: bucket العام يُقرأ برابطه المباشر دون RLS؛ لا تضع فيه إلا منشورًا.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('plant-scans', 'plant-scans', false, 10485760,
   array['image/jpeg', 'image/png', 'image/webp']),
  ('farm-media', 'farm-media', false, 20971520,
   array['image/jpeg', 'image/png', 'image/webp']),
  ('media-staging', 'media-staging', false, 10485760,
   array['image/jpeg', 'image/png', 'image/webp']),
  ('service-documents', 'service-documents', false, 20971520,
   array['image/jpeg', 'image/png', 'image/webp', 'application/pdf']),
  ('public-media', 'public-media', true, 10485760,
   array['image/jpeg', 'image/png', 'image/webp']),
  ('plant-library', 'plant-library', true, 10485760,
   array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

-- ملفات خاصة: صاحب المجلد فقط.
drop policy if exists hasad_private_storage_select_own on storage.objects;
create policy hasad_private_storage_select_own on storage.objects
  for select to authenticated
  using (bucket_id in ('plant-scans', 'farm-media', 'media-staging', 'service-documents')
         and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists hasad_private_storage_insert_own on storage.objects;
create policy hasad_private_storage_insert_own on storage.objects
  for insert to authenticated
  with check (bucket_id in ('plant-scans', 'farm-media', 'media-staging', 'service-documents')
              and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists hasad_private_storage_update_own on storage.objects;
create policy hasad_private_storage_update_own on storage.objects
  for update to authenticated
  using (bucket_id in ('plant-scans', 'farm-media', 'media-staging', 'service-documents')
         and (storage.foldername(name))[1] = auth.uid()::text)
  with check (bucket_id in ('plant-scans', 'farm-media', 'media-staging', 'service-documents')
              and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists hasad_private_storage_delete_own on storage.objects;
create policy hasad_private_storage_delete_own on storage.objects
  for delete to authenticated
  using (bucket_id in ('plant-scans', 'farm-media', 'media-staging', 'service-documents')
         and (storage.foldername(name))[1] = auth.uid()::text);

-- ملفات عامة معتمدة: قراءة للجميع، كتابة للمشرف/الخادم فقط.
drop policy if exists hasad_public_storage_select on storage.objects;
create policy hasad_public_storage_select on storage.objects
  for select to anon, authenticated
  using (bucket_id in ('public-media', 'plant-library'));

drop policy if exists hasad_public_storage_insert_admin on storage.objects;
create policy hasad_public_storage_insert_admin on storage.objects
  for insert to authenticated
  with check (bucket_id in ('public-media', 'plant-library') and public.is_admin());

drop policy if exists hasad_public_storage_update_admin on storage.objects;
create policy hasad_public_storage_update_admin on storage.objects
  for update to authenticated
  using (bucket_id in ('public-media', 'plant-library') and public.is_admin())
  with check (bucket_id in ('public-media', 'plant-library') and public.is_admin());

drop policy if exists hasad_public_storage_delete_admin on storage.objects;
create policy hasad_public_storage_delete_admin on storage.objects
  for delete to authenticated
  using (bucket_id in ('public-media', 'plant-library') and public.is_admin());

-- ----------------------------------------------------------------------------
-- 17) تعليقات توثيقية داخل قاعدة البيانات
-- ----------------------------------------------------------------------------

comment on table public.profiles is 'Private account profile; email+password auth lives in auth.users, phone optional, no password stored here.';
comment on table public.public_profiles is 'Safe public display profile for marketplace/services; no phone or detailed address.';
comment on table public.sync_outbox is 'Per-user offline JSON outbox (events/offers/tasks/scans). Server worker applies and marks status; payload must never contain secrets.';
comment on table public.account_deletion_requests is 'Deletion request record only. Actual account/data deletion needs a server Edge Function with service_role.';
comment on table public.price_observations is 'Verified prices only are public; source, observed_at, unit and market are mandatory. No invented prices.';
comment on table public.crop_offers is 'Crop sale offers; active offers are public without phone numbers.';
comment on table public.forward_contracts is 'Forward/supply contract record; not a substitute for legal review where required.';
comment on table public.satellite_observations is 'Server-produced remote-sensing observations incl. NDVI; users read own plots only.';
comment on table public.twin_scenarios is 'Digital-twin scenarios; results are written by a server worker, not the app.';
comment on table public.media_assets is 'Cloud image library with source/license/attribution and moderation before publication.';
comment on table public.pest_reports is 'Private raw pest reports; public output is pest_report_aggregates with a minimum cell size of 5.';
comment on view public.pest_report_aggregates is 'Anonymous aggregated pest reports by governorate/center/crop/pest/week, minimum 5 reports per cell.';
comment on table public.notifications is 'In-app notifications created by server/admin; recipient can only mark read/archived.';

-- ----------------------------------------------------------------------------
-- 18) إكمال محلي 2026-12-26: بدائل التشخيص، المجتمع، الإشراف، حدود المعدل
-- ----------------------------------------------------------------------------
-- هذا القسم قابل لإعادة التشغيل ولا ينشر أي محتوى تلقائيًا. أسئلة المجتمع
-- وإجاباتها وأرصاد الأسعار تبدأ pending، ولا تظهر للعامة قبل اعتماد مشرف.

alter table public.sync_outbox drop constraint if exists sync_outbox_kind_check;
alter table public.sync_outbox drop constraint if exists sync_outbox_kind_allowed;
alter table public.sync_outbox add constraint sync_outbox_kind_allowed
  check (kind in (
    'history_event', 'event', 'crop_offer', 'farm_task', 'task',
    'plant_scan', 'farm', 'farm_crop', 'pest_report',
    'community_question', 'community_answer', 'price_observation', 'other'
  ));

alter table public.plant_scans
  add column if not exists alternatives jsonb not null default '[]'::jsonb;
alter table public.plant_scans
  add column if not exists needs_clearer_photo boolean not null default false;
alter table public.plant_scans
  add column if not exists client_scan_id text;
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'plant_scans_alternatives_array'
  ) then
    alter table public.plant_scans
      add constraint plant_scans_alternatives_array
      check (jsonb_typeof(alternatives) = 'array'
             and jsonb_array_length(alternatives) <= 2);
  end if;
end;
$$;
create unique index if not exists plant_scans_owner_client_scan_idx
  on public.plant_scans (owner_id, client_scan_id)
  where client_scan_id is not null;

create table if not exists public.expert_verifications (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  status text not null default 'pending'
    check (status in ('pending', 'verified', 'rejected', 'suspended')),
  specialty text not null check (char_length(btrim(specialty)) between 2 and 160),
  organization text check (organization is null or char_length(organization) <= 200),
  -- ملاحظة اعتماد خاصة بالمشرف/صاحب الطلب؛ لا تظهر في شارة الخبير العامة.
  credential_note text check (credential_note is null or char_length(credential_note) <= 2000),
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  expires_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (status <> 'verified' or reviewed_at is not null)
);

create or replace function public.is_verified_expert(p_user_id uuid default auth.uid())
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1
    from public.expert_verifications e
    join public.profiles p on p.id = e.user_id
    where e.user_id = p_user_id
      and e.status = 'verified'
      and p.is_active
      and (e.expires_at is null or e.expires_at > now())
  );
$$;
revoke all on function public.is_verified_expert(uuid) from public;
grant execute on function public.is_verified_expert(uuid)
  to anon, authenticated, service_role;

create table if not exists public.community_questions (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references public.profiles(id) on delete cascade,
  client_question_id text check (
    client_question_id is null
    or char_length(client_question_id) between 1 and 128
  ),
  title text not null check (char_length(btrim(title)) between 8 and 180),
  body text not null check (char_length(btrim(body)) between 20 and 4000),
  category text not null default 'عام'
    check (category in ('أمراض وآفات', 'ري وتسميد', 'تربة', 'حصاد وتسويق', 'عام')),
  crop_name text check (crop_name is null or char_length(crop_name) <= 120),
  governorate text check (governorate is null or char_length(governorate) <= 80),
  center text check (center is null or char_length(center) <= 120),
  image_bucket text not null default 'community-media',
  image_path text check (image_path is null or char_length(image_path) <= 500),
  status text not null default 'pending_review'
    check (status in (
      'draft', 'pending_review', 'needs_edit', 'approved',
      'rejected', 'resolved', 'closed'
    )),
  moderation_reasons jsonb not null default '[]'::jsonb
    check (jsonb_typeof(moderation_reasons) = 'array'),
  approved_by uuid references public.profiles(id) on delete set null,
  approved_at timestamptz,
  resolved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (status not in ('approved', 'resolved') or approved_at is not null)
);
create unique index if not exists community_questions_author_client_idx
  on public.community_questions (author_id, client_question_id)
  where client_question_id is not null;
create index if not exists community_questions_public_idx
  on public.community_questions (status, created_at desc)
  where status in ('approved', 'resolved');
create index if not exists community_questions_moderation_idx
  on public.community_questions (status, created_at)
  where status in ('pending_review', 'needs_edit');

create table if not exists public.community_answers (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.community_questions(id) on delete cascade,
  author_id uuid not null references public.profiles(id) on delete cascade,
  client_answer_id text check (
    client_answer_id is null
    or char_length(client_answer_id) between 1 and 128
  ),
  body text not null check (char_length(btrim(body)) between 10 and 4000),
  status text not null default 'pending_review'
    check (status in ('pending_review', 'needs_edit', 'approved', 'rejected')),
  is_expert_answer boolean not null default false,
  moderation_reasons jsonb not null default '[]'::jsonb
    check (jsonb_typeof(moderation_reasons) = 'array'),
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (status <> 'approved' or reviewed_at is not null)
);
create unique index if not exists community_answers_author_client_idx
  on public.community_answers (author_id, client_answer_id)
  where client_answer_id is not null;
create index if not exists community_answers_question_idx
  on public.community_answers (question_id, status, created_at);

create table if not exists public.community_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  question_id uuid references public.community_questions(id) on delete cascade,
  answer_id uuid references public.community_answers(id) on delete cascade,
  reason text not null check (reason in (
    'spam', 'personal_data', 'unsafe_advice', 'off_topic', 'abuse', 'other'
  )),
  details text check (details is null or char_length(details) <= 1000),
  status text not null default 'open'
    check (status in ('open', 'reviewing', 'resolved', 'dismissed', 'withdrawn')),
  reviewed_by uuid references public.profiles(id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check ((question_id is null) <> (answer_id is null))
);
create index if not exists community_reports_open_idx
  on public.community_reports (status, created_at)
  where status in ('open', 'reviewing');

create table if not exists public.moderation_actions (
  id uuid primary key default gen_random_uuid(),
  moderator_id uuid references public.profiles(id) on delete set null,
  target_type text not null check (target_type in (
    'community_question', 'community_answer', 'price_observation',
    'media_asset', 'expert_verification', 'community_report'
  )),
  target_id uuid not null,
  action text not null check (action in (
    'approve', 'reject', 'needs_edit', 'resolve', 'close',
    'verify', 'suspend', 'dismiss'
  )),
  note text check (note is null or char_length(note) <= 2000),
  created_at timestamptz not null default now()
);
create index if not exists moderation_actions_target_idx
  on public.moderation_actions (target_type, target_id, created_at desc);

-- حدود معدل خادمية فقط؛ لا يقرأها أو يعدلها التطبيق.
create table if not exists public.api_rate_limits (
  user_id uuid not null references public.profiles(id) on delete cascade,
  bucket text not null check (char_length(bucket) between 1 and 80),
  window_start timestamptz not null,
  request_count integer not null default 0 check (request_count >= 0),
  updated_at timestamptz not null default now(),
  primary key (user_id, bucket, window_start)
);

create or replace function public.guard_expert_verification()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.status <> 'pending' or new.reviewed_by is not null
       or new.reviewed_at is not null or new.expires_at is not null then
      raise exception 'expert verification must start as pending';
    end if;
  else
    if new.user_id <> old.user_id
       or new.reviewed_by is distinct from old.reviewed_by
       or new.reviewed_at is distinct from old.reviewed_at
       or new.expires_at is distinct from old.expires_at then
      raise exception 'expert review fields are managed by a moderator';
    end if;
    if old.status not in ('pending', 'rejected') or new.status <> 'pending' then
      raise exception 'only a pending or rejected expert request can be resubmitted';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.guard_community_question()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.status not in ('draft', 'pending_review', 'needs_edit')
       or new.approved_by is not null or new.approved_at is not null
       or new.resolved_at is not null then
      raise exception 'community questions require moderation before publication';
    end if;
  else
    if new.author_id <> old.author_id
       or new.client_question_id is distinct from old.client_question_id
       or new.approved_by is distinct from old.approved_by
       or new.approved_at is distinct from old.approved_at
       or new.moderation_reasons is distinct from old.moderation_reasons then
      raise exception 'community moderation fields are managed by a moderator';
    end if;
    if old.status = 'approved' and new.status = 'resolved' then
      if (to_jsonb(new) - 'status' - 'resolved_at' - 'updated_at')
         <> (to_jsonb(old) - 'status' - 'resolved_at' - 'updated_at') then
        raise exception 'only the resolved status can change after approval';
      end if;
    elsif old.status not in ('draft', 'pending_review', 'needs_edit')
          or new.status not in ('draft', 'pending_review') then
      raise exception 'published community questions cannot be edited by the author';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.guard_community_answer()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then
    if tg_op = 'INSERT' or new.author_id <> old.author_id then
      new.is_expert_answer := public.is_verified_expert(new.author_id);
    end if;
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.status <> 'pending_review' or new.reviewed_by is not null
       or new.reviewed_at is not null then
      raise exception 'community answers require moderation before publication';
    end if;
    new.is_expert_answer := false;
  else
    if new.author_id <> old.author_id
       or new.question_id <> old.question_id
       or new.client_answer_id is distinct from old.client_answer_id
       or new.is_expert_answer <> old.is_expert_answer
       or new.reviewed_by is distinct from old.reviewed_by
       or new.reviewed_at is distinct from old.reviewed_at
       or new.moderation_reasons is distinct from old.moderation_reasons then
      raise exception 'community answer moderation fields are managed by a moderator';
    end if;
    if old.status not in ('pending_review', 'needs_edit')
       or new.status <> 'pending_review' then
      raise exception 'published community answers cannot be edited by the author';
    end if;
  end if;
  return new;
end;
$$;

create or replace function public.guard_community_report()
returns trigger language plpgsql as $$
begin
  if public.is_privileged() or public.is_admin() then return new; end if;
  if tg_op = 'INSERT' then
    if new.status <> 'open' or new.reviewed_by is not null
       or new.reviewed_at is not null then
      raise exception 'community reports must start as open';
    end if;
  else
    if new.reporter_id <> old.reporter_id
       or new.question_id is distinct from old.question_id
       or new.answer_id is distinct from old.answer_id
       or new.reviewed_by is distinct from old.reviewed_by
       or new.reviewed_at is distinct from old.reviewed_at then
      raise exception 'community report review fields are managed by a moderator';
    end if;
    if old.status <> 'open' or new.status not in ('open', 'withdrawn') then
      raise exception 'the reporter can only withdraw an open report';
    end if;
  end if;
  return new;
end;
$$;

do $$
declare
  t text;
  r record;
begin
  foreach t in array array[
    'expert_verifications', 'community_questions', 'community_answers',
    'community_reports', 'api_rate_limits'
  ] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop trigger if exists %I on public.%I', t || '_set_updated_at', t);
    execute format(
      'create trigger %I before update on public.%I for each row execute function public.set_updated_at()',
      t || '_set_updated_at', t);
    execute format('revoke all on table public.%I from anon, authenticated', t);
    execute format('grant all on table public.%I to service_role', t);
  end loop;

  foreach t in array array[
    'expert_verifications', 'community_questions',
    'community_answers', 'community_reports'
  ] loop
    execute format(
      'grant select, insert, update, delete on table public.%I to authenticated', t);
    execute format('drop policy if exists %I on public.%I', t || '_admin_all', t);
    execute format(
      'create policy %I on public.%I for all to authenticated '
      'using (public.is_admin()) with check (public.is_admin())',
      t || '_admin_all', t);
  end loop;

  for r in
    select * from (values
      ('expert_verifications', 'guard_expert_verification'),
      ('community_questions', 'guard_community_question'),
      ('community_answers', 'guard_community_answer'),
      ('community_reports', 'guard_community_report')
    ) as x(tbl, fn)
  loop
    execute format('drop trigger if exists %I on public.%I', r.tbl || '_guard', r.tbl);
    execute format(
      'create trigger %I before insert or update on public.%I for each row execute function public.%I()',
      r.tbl || '_guard', r.tbl, r.fn);
    execute format(
      'revoke all on function public.%I() from public, anon, authenticated', r.fn);
  end loop;
end;
$$;

alter table public.moderation_actions enable row level security;
revoke all on table public.moderation_actions from anon, authenticated;
grant select, insert on table public.moderation_actions to authenticated;
grant all on table public.moderation_actions to service_role;
drop policy if exists moderation_actions_admin_all on public.moderation_actions;
create policy moderation_actions_admin_all on public.moderation_actions
  for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists expert_verifications_select_own on public.expert_verifications;
create policy expert_verifications_select_own on public.expert_verifications
  for select to authenticated using (auth.uid() = user_id);
drop policy if exists expert_verifications_insert_own on public.expert_verifications;
create policy expert_verifications_insert_own on public.expert_verifications
  for insert to authenticated with check (auth.uid() = user_id);
drop policy if exists expert_verifications_update_own on public.expert_verifications;
create policy expert_verifications_update_own on public.expert_verifications
  for update to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- شارة عامة محدودة؛ لا تكشف ملاحظة الاعتماد أو بيانات الاتصال.
create or replace view public.expert_badges
with (security_barrier = true) as
select e.user_id, e.specialty, e.reviewed_at as verified_at
from public.expert_verifications e
join public.profiles p on p.id = e.user_id
where e.status = 'verified' and p.is_active
  and (e.expires_at is null or e.expires_at > now());
revoke all on table public.expert_badges from public;
grant select on table public.expert_badges to anon, authenticated, service_role;

drop policy if exists community_questions_select_public on public.community_questions;
create policy community_questions_select_public on public.community_questions
  for select to anon, authenticated
  using (status in ('approved', 'resolved'));
grant select on table public.community_questions to anon;
drop policy if exists community_questions_select_own on public.community_questions;
create policy community_questions_select_own on public.community_questions
  for select to authenticated using (auth.uid() = author_id);
drop policy if exists community_questions_insert_own on public.community_questions;
create policy community_questions_insert_own on public.community_questions
  for insert to authenticated with check (auth.uid() = author_id);
drop policy if exists community_questions_update_own on public.community_questions;
create policy community_questions_update_own on public.community_questions
  for update to authenticated
  using (auth.uid() = author_id) with check (auth.uid() = author_id);
drop policy if exists community_questions_delete_own_unpublished on public.community_questions;
create policy community_questions_delete_own_unpublished on public.community_questions
  for delete to authenticated
  using (auth.uid() = author_id
         and status in ('draft', 'pending_review', 'needs_edit', 'rejected'));

drop policy if exists community_answers_select_public on public.community_answers;
create policy community_answers_select_public on public.community_answers
  for select to anon, authenticated
  using (
    status = 'approved'
    and exists (
      select 1 from public.community_questions q
      where q.id = question_id and q.status in ('approved', 'resolved')
    )
  );
grant select on table public.community_answers to anon;
drop policy if exists community_answers_select_own on public.community_answers;
create policy community_answers_select_own on public.community_answers
  for select to authenticated using (auth.uid() = author_id);
drop policy if exists community_answers_insert_own on public.community_answers;
create policy community_answers_insert_own on public.community_answers
  for insert to authenticated
  with check (
    auth.uid() = author_id
    and exists (
      select 1 from public.community_questions q
      where q.id = question_id and q.status in ('approved', 'resolved')
    )
  );
drop policy if exists community_answers_update_own on public.community_answers;
create policy community_answers_update_own on public.community_answers
  for update to authenticated
  using (auth.uid() = author_id) with check (auth.uid() = author_id);
drop policy if exists community_answers_delete_own_unpublished on public.community_answers;
create policy community_answers_delete_own_unpublished on public.community_answers
  for delete to authenticated
  using (auth.uid() = author_id
         and status in ('pending_review', 'needs_edit', 'rejected'));

drop policy if exists community_reports_select_own on public.community_reports;
create policy community_reports_select_own on public.community_reports
  for select to authenticated using (auth.uid() = reporter_id);
drop policy if exists community_reports_insert_own on public.community_reports;
create policy community_reports_insert_own on public.community_reports
  for insert to authenticated with check (auth.uid() = reporter_id);
drop policy if exists community_reports_update_own on public.community_reports;
create policy community_reports_update_own on public.community_reports
  for update to authenticated
  using (auth.uid() = reporter_id) with check (auth.uid() = reporter_id);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('community-media', 'community-media', false, 10485760,
   array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists hasad_community_storage_select_own on storage.objects;
create policy hasad_community_storage_select_own on storage.objects
  for select to authenticated
  using (bucket_id = 'community-media'
         and ((storage.foldername(name))[1] = auth.uid()::text
              or public.is_admin()));
drop policy if exists hasad_community_storage_insert_own on storage.objects;
create policy hasad_community_storage_insert_own on storage.objects
  for insert to authenticated
  with check (bucket_id = 'community-media'
              and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists hasad_community_storage_update_own on storage.objects;
create policy hasad_community_storage_update_own on storage.objects
  for update to authenticated
  using (bucket_id = 'community-media'
         and (storage.foldername(name))[1] = auth.uid()::text)
  with check (bucket_id = 'community-media'
              and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists hasad_community_storage_delete_own on storage.objects;
create policy hasad_community_storage_delete_own on storage.objects
  for delete to authenticated
  using (bucket_id = 'community-media'
         and ((storage.foldername(name))[1] = auth.uid()::text
              or public.is_admin()));

comment on table public.community_questions is
  'Farmer questions; only approved/resolved rows are public. Pending rows are author/admin only.';
comment on table public.community_answers is
  'Moderated answers; expert badge is set from verified expert status, never self-declared.';
comment on table public.expert_verifications is
  'Private expert credential review. Public output is expert_badges only.';
comment on table public.api_rate_limits is
  'Server-only rate-limit counters for Edge Functions.';

-- مفاتيح منع تكرار إضافية لتطبيق المزامنة وحد المعدل الذري.
alter table public.price_observations
  add column if not exists client_observation_id text;
create unique index if not exists price_observations_submitter_client_idx
  on public.price_observations (submitted_by, client_observation_id)
  where submitted_by is not null and client_observation_id is not null;
alter table public.farm_tasks add column if not exists client_task_id text;
create unique index if not exists farm_tasks_owner_client_idx
  on public.farm_tasks (owner_id, client_task_id)
  where client_task_id is not null;
alter table public.history_events add column if not exists client_event_id text;
create unique index if not exists history_events_owner_client_idx
  on public.history_events (owner_id, client_event_id)
  where client_event_id is not null;
alter table public.crop_offers add column if not exists client_offer_id text;
create unique index if not exists crop_offers_seller_client_idx
  on public.crop_offers (seller_id, client_offer_id)
  where client_offer_id is not null;

create or replace function public.increment_rate_limit(
  p_user_id uuid,
  p_bucket text,
  p_window_start timestamptz,
  p_limit integer
)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_count integer;
begin
  insert into public.api_rate_limits (user_id, bucket, window_start, request_count)
  values (p_user_id, p_bucket, p_window_start, 1)
  on conflict (user_id, bucket, window_start)
  do update set request_count = public.api_rate_limits.request_count + 1,
                updated_at = now()
  returning request_count into v_count;
  return v_count <= p_limit;
end;
$$;
revoke all on function public.increment_rate_limit(uuid, text, timestamptz, integer)
  from public, anon, authenticated;
grant execute on function public.increment_rate_limit(uuid, text, timestamptz, integer)
  to service_role;

-- Hasad app schema
create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null,
  phone text unique not null,
  role text not null default 'farmer' check (role in ('farmer','engineer','admin')),
  governorate text,
  center text,
  village text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.farms (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  name text not null,
  governorate text,
  center text,
  village text,
  area_feddan numeric(10,2),
  area_qirat numeric(10,2),
  soil_type text check (soil_type in ('clay','sandy','yellow','mixed')),
  irrigation_system text check (irrigation_system in ('flood','drip','sprinkler')),
  latitude double precision,
  longitude double precision,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.crops (
  id uuid primary key default gen_random_uuid(),
  name_ar text unique not null,
  name_en text,
  category text,
  created_at timestamptz not null default now()
);

create table if not exists public.farm_crops (
  id uuid primary key default gen_random_uuid(),
  farm_id uuid not null references public.farms(id) on delete cascade,
  crop_id uuid references public.crops(id),
  crop_name text not null,
  season text,
  planting_date date,
  expected_harvest_date date,
  actual_harvest_date date,
  area_feddan numeric(10,2),
  status text not null default 'growing' check (status in ('planned','growing','harvested','finished')),
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.plant_scans (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  farm_crop_id uuid references public.farm_crops(id) on delete set null,
  image_path text,
  crop_name text,
  disease_name text,
  severity text,
  confidence numeric(5,2),
  treatment text,
  prevention text,
  notes text,
  created_at timestamptz not null default now()
);

create table if not exists public.farm_tasks (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  farm_crop_id uuid references public.farm_crops(id) on delete cascade,
  task_type text not null check (task_type in ('irrigation','fertilization','scan','treatment','harvest','other')),
  title text not null,
  description text,
  due_date date,
  completed_at timestamptz,
  water_m3 numeric(12,2),
  nitrogen_kg numeric(10,2),
  phosphorus_kg numeric(10,2),
  potassium_kg numeric(10,2),
  created_at timestamptz not null default now()
);

create table if not exists public.history_events (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references public.profiles(id) on delete cascade,
  farm_id uuid references public.farms(id) on delete set null,
  farm_crop_id uuid references public.farm_crops(id) on delete set null,
  event_type text not null,
  title text not null,
  description text,
  event_date timestamptz not null default now(),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

insert into public.crops (name_ar, name_en, category) values
('قصب السكر','Sugar cane','sugar'),
('بنجر السكر','Sugar beet','sugar'),
('القمح','Wheat','grains'),
('الذرة','Maize','grains'),
('البرسيم','Clover','forage'),
('البصل','Onion','vegetables'),
('الثوم','Garlic','vegetables'),
('الطماطم','Tomato','vegetables'),
('البطاطس','Potato','vegetables'),
('الموالح','Citrus','fruit')
on conflict (name_ar) do nothing;

alter table public.profiles enable row level security;
alter table public.farms enable row level security;
alter table public.crops enable row level security;
alter table public.farm_crops enable row level security;
alter table public.plant_scans enable row level security;
alter table public.farm_tasks enable row level security;
alter table public.history_events enable row level security;

create policy "profiles_select_own" on public.profiles for select using (auth.uid() = id);
create policy "profiles_insert_own" on public.profiles for insert with check (auth.uid() = id);
create policy "profiles_update_own" on public.profiles for update using (auth.uid() = id) with check (auth.uid() = id);

create policy "farms_all_own" on public.farms for all using (auth.uid() = owner_id) with check (auth.uid() = owner_id);
create policy "crops_select_all" on public.crops for select using (true);

create policy "farm_crops_all_own" on public.farm_crops for all
using (exists (select 1 from public.farms f where f.id = farm_id and f.owner_id = auth.uid()))
with check (exists (select 1 from public.farms f where f.id = farm_id and f.owner_id = auth.uid()));

create policy "plant_scans_all_own" on public.plant_scans for all using (auth.uid() = owner_id) with check (auth.uid() = owner_id);
create policy "farm_tasks_all_own" on public.farm_tasks for all using (auth.uid() = owner_id) with check (auth.uid() = owner_id);
create policy "history_events_all_own" on public.history_events for all using (auth.uid() = owner_id) with check (auth.uid() = owner_id);

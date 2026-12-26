-- حصاد: الإيميل أولًا (26 ديسمبر 2026)
-- يُشغَّل مرة واحدة في SQL Editor على مشروع hasad القائم قبل أول إنشاء
-- حساب بالإيميل من التطبيق. قابل لإعادة التشغيل.
-- الإيميل هوية الدخول عبر Supabase Auth، ورقم الموبايل يصبح اختياريًا
-- في الملف الشخصي. دخول الموبايل لاحقًا بمزود SMS محلي عبر Send SMS Hook.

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

-- الإيميل هوية حساب يديرها الخادم؛ الموبايل الاختياري يقدر صاحبه يعدّله.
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

comment on table public.profiles is
  'Private account profile; email+password auth lives in auth.users, phone optional, no password stored here.';

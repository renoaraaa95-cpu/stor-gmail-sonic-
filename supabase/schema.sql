-- STOR GMAIL SONIC — Supabase PostgreSQL schema
-- Jalankan di Supabase Dashboard > SQL Editor.
-- Auth memakai Supabase Auth (auth.users). Jangan menyimpan password sendiri.

create extension if not exists pgcrypto;

-- Role admin disimpan di profiles; user tidak diberi hak UPDATE kolom role.
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique check (char_length(username) between 3 and 20),
  display_name text not null default '',
  avatar_url text,
  referral_code text not null unique default upper(encode(gen_random_bytes(4),'hex')),
  referred_by uuid references public.profiles(id),
  role text not null default 'user' check (role in ('user','admin')),
  status text not null default 'active' check (status in ('active','suspended')),
  created_at timestamptz not null default now()
);

create table if not exists public.balances (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  available bigint not null default 0 check (available >= 0),
  reserved bigint not null default 0 check (reserved >= 0),
  lifetime_earned bigint not null default 0 check (lifetime_earned >= 0),
  updated_at timestamptz not null default now()
);

create table if not exists public.rooms (
  id bigint generated always as identity primary key,
  name text not null unique,
  price_per_email bigint not null default 4000 check (price_per_email >= 0),
  description text not null default 'Gmail',
  active boolean not null default false,
  daily_limit integer not null default 50 check (daily_limit between 1 and 500),
  generator_quota integer not null default 100 check (generator_quota >= 0),
  pw text not null default '',
  created_at timestamptz not null default now()
);

create table if not exists public.deposits (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id),
  room_id bigint not null references public.rooms(id),
  status text not null default 'pending' check (status in ('pending','checking','approved','rejected','returned')),
  email_count integer not null check (email_count > 0),
  total_amount bigint not null check (total_amount >= 0),
  note text,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references public.profiles(id)
);

create table if not exists public.deposit_emails (
  id bigint generated always as identity primary key,
  deposit_id uuid not null references public.deposits(id) on delete cascade,
  email text not null check (email ~* '^[a-z0-9._%+-]+@gmail\.com$'),
  normalized_email text generated always as (lower(trim(email))) stored,
  created_at timestamptz not null default now(),
  unique(normalized_email)
);

create table if not exists public.withdrawals (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id),
  method text not null,
  owner_name text not null,
  account_number text not null,
  amount bigint not null check (amount >= 1000),
  status text not null default 'pending' check (status in ('pending','processing','approved','rejected')),
  note text,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references public.profiles(id)
);

create table if not exists public.balance_transactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id),
  kind text not null,
  amount bigint not null,
  reference_type text,
  reference_id uuid,
  note text,
  created_at timestamptz not null default now(),
  unique(kind, reference_type, reference_id)
);

create table if not exists public.announcements (
  id bigint generated always as identity primary key,
  title text not null,
  body text not null,
  published boolean not null default true,
  published_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create table if not exists public.generator_usage (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id),
  room_id bigint not null references public.rooms(id),
  quantity integer not null check (quantity between 1 and 50),
  result_codes jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now()
);

create table if not exists public.referrals (
  id uuid primary key default gen_random_uuid(),
  inviter_id uuid not null references public.profiles(id),
  invited_id uuid not null unique references public.profiles(id),
  status text not null default 'joined' check (status in ('joined','qualified','rewarded')),
  created_at timestamptz not null default now(),
  qualified_at timestamptz,
  rewarded_at timestamptz,
  check (inviter_id <> invited_id)
);

create table if not exists public.referral_rewards (
  id uuid primary key default gen_random_uuid(),
  referral_id uuid not null unique references public.referrals(id),
  user_id uuid not null references public.profiles(id),
  amount bigint not null check (amount > 0),
  created_at timestamptz not null default now()
);

create table if not exists public.website_settings (
  key text primary key,
  value jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

create table if not exists public.audit_logs (
  id bigint generated always as identity primary key,
  admin_id uuid references public.profiles(id),
  action text not null,
  target_type text,
  target_id text,
  detail jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists deposits_user_created_idx on public.deposits(user_id, created_at desc);
create index if not exists deposits_status_created_idx on public.deposits(status, created_at desc);
create index if not exists withdrawals_user_created_idx on public.withdrawals(user_id, created_at desc);
create index if not exists balance_transactions_user_created_idx on public.balance_transactions(user_id, created_at desc);
create index if not exists deposit_emails_deposit_idx on public.deposit_emails(deposit_id);

-- Buat profil + saldo otomatis ketika user mendaftar melalui Supabase Auth.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_username text;
begin
  v_username := coalesce(nullif(new.raw_user_meta_data->>'username',''), split_part(new.email,'@',1));
  insert into public.profiles(id, username, display_name)
  values (new.id, v_username, coalesce(new.raw_user_meta_data->>'display_name', v_username));
  insert into public.balances(user_id) values (new.id);
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute procedure public.handle_new_user();

-- Helper admin: role hanya dibaca server-side; client tidak boleh mengubah role sendiri.
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.profiles p where p.id = auth.uid() and p.role = 'admin' and p.status = 'active');
$$;

alter table public.profiles enable row level security;
alter table public.balances enable row level security;
alter table public.rooms enable row level security;
alter table public.deposits enable row level security;
alter table public.deposit_emails enable row level security;
alter table public.withdrawals enable row level security;
alter table public.balance_transactions enable row level security;
alter table public.announcements enable row level security;
alter table public.generator_usage enable row level security;
alter table public.referrals enable row level security;
alter table public.referral_rewards enable row level security;
alter table public.website_settings enable row level security;
alter table public.audit_logs enable row level security;

-- Profiles: user hanya melihat profil sendiri; admin dapat mengelola semua.
drop policy if exists profiles_read_self_or_admin on public.profiles;
create policy profiles_read_self_or_admin on public.profiles for select to authenticated using (id = auth.uid() or public.is_admin());
drop policy if exists profiles_update_self on public.profiles;
create policy profiles_update_self on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid() and role = 'user' and status = 'active');
drop policy if exists profiles_admin_all on public.profiles;
create policy profiles_admin_all on public.profiles for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Saldo/ledger hanya bisa dibaca pemilik atau admin. Mutasi dilakukan lewat backend/RPC tepercaya.
drop policy if exists balances_read_self_admin on public.balances;
create policy balances_read_self_admin on public.balances for select to authenticated using (user_id = auth.uid() or public.is_admin());
drop policy if exists balances_admin_update on public.balances;
create policy balances_admin_update on public.balances for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists ledger_read_self_admin on public.balance_transactions;
create policy ledger_read_self_admin on public.balance_transactions for select to authenticated using (user_id = auth.uid() or public.is_admin());
drop policy if exists ledger_admin_all on public.balance_transactions;
create policy ledger_admin_all on public.balance_transactions for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Data operasional user terisolasi per user_id.
drop policy if exists deposits_select_owner_admin on public.deposits;
create policy deposits_select_owner_admin on public.deposits for select to authenticated using (user_id = auth.uid() or public.is_admin());
drop policy if exists deposits_insert_owner on public.deposits;
create policy deposits_insert_owner on public.deposits for insert to authenticated with check (user_id = auth.uid() and status = 'pending');
drop policy if exists deposits_admin_update on public.deposits;
create policy deposits_admin_update on public.deposits for update to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists deposit_emails_owner_admin on public.deposit_emails;
create policy deposit_emails_owner_admin on public.deposit_emails for select to authenticated using (exists(select 1 from public.deposits d where d.id = deposit_id and (d.user_id = auth.uid() or public.is_admin())));
drop policy if exists deposit_emails_insert_owner on public.deposit_emails;
create policy deposit_emails_insert_owner on public.deposit_emails for insert to authenticated with check (exists(select 1 from public.deposits d where d.id = deposit_id and d.user_id = auth.uid() and d.status = 'pending'));
drop policy if exists deposit_emails_admin_delete on public.deposit_emails;
create policy deposit_emails_admin_delete on public.deposit_emails for delete to authenticated using (public.is_admin());

-- Penarikan: user membuat dan melihat miliknya; hanya admin yang memproses.
drop policy if exists withdrawals_owner_admin_select on public.withdrawals;
create policy withdrawals_owner_admin_select on public.withdrawals for select to authenticated using (user_id = auth.uid() or public.is_admin());
drop policy if exists withdrawals_owner_insert on public.withdrawals;
create policy withdrawals_owner_insert on public.withdrawals for insert to authenticated with check (user_id = auth.uid() and status = 'pending');
drop policy if exists withdrawals_admin_update on public.withdrawals;
create policy withdrawals_admin_update on public.withdrawals for update to authenticated using (public.is_admin()) with check (public.is_admin());

-- Tabel publik-terbatas dan admin.
drop policy if exists rooms_read_authenticated on public.rooms;
create policy rooms_read_authenticated on public.rooms for select to authenticated using (active or public.is_admin());
drop policy if exists rooms_admin_all on public.rooms;
create policy rooms_admin_all on public.rooms for all to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists announcements_read_published on public.announcements;
create policy announcements_read_published on public.announcements for select to authenticated using (published or public.is_admin());
drop policy if exists announcements_admin_all on public.announcements;
create policy announcements_admin_all on public.announcements for all to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists generator_usage_owner_admin on public.generator_usage;
create policy generator_usage_owner_admin on public.generator_usage for select to authenticated using (user_id = auth.uid() or public.is_admin());
drop policy if exists generator_usage_insert_owner on public.generator_usage;
create policy generator_usage_insert_owner on public.generator_usage for insert to authenticated with check (user_id = auth.uid());
drop policy if exists referrals_read_participant_admin on public.referrals;
create policy referrals_read_participant_admin on public.referrals for select to authenticated using (inviter_id = auth.uid() or invited_id = auth.uid() or public.is_admin());
drop policy if exists referral_rewards_read_owner_admin on public.referral_rewards;
create policy referral_rewards_read_owner_admin on public.referral_rewards for select to authenticated using (user_id = auth.uid() or public.is_admin());
drop policy if exists settings_read_authenticated on public.website_settings;
create policy settings_read_authenticated on public.website_settings for select to authenticated using (true);
drop policy if exists settings_admin_all on public.website_settings;
create policy settings_admin_all on public.website_settings for all to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists audit_admin_only on public.audit_logs;
create policy audit_admin_only on public.audit_logs for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Seed room awal dan pengumuman.
insert into public.rooms(name, price_per_email, description, active, daily_limit, generator_quota)
values ('Room 1',4000,'Gmail',false,50,100), ('Room 2',4000,'Gmail',false,50,100)
on conflict (name) do nothing;
insert into public.announcements(title,body,published)
select 'Pengumuman','Selamat datang di portal STOR GMAIL SONIC. Periksa ketentuan sebelum mengirim setoran.',true
where not exists (select 1 from public.announcements);

-- PENTING: setelah membuat akun melalui Auth, ubah role admin SATU KALI dari SQL Editor:
-- update public.profiles set role = 'admin' where id = 'UUID_AUTH_USER';
-- Jangan pernah menaruh service_role key di frontend/browser.

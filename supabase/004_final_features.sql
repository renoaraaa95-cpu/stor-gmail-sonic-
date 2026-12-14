-- STOR GMAIL SONIC: fitur tambahan final
-- Jalankan setelah schema.sql, 002_transaction_functions.sql, dan 003_room_pw.sql.

-- Identitas level admin: 1 = pengelola utama, 2 = operator pengajuan perubahan data.
alter table public.profiles add column if not exists admin_level smallint;
update public.profiles set admin_level = 1 where role = 'admin' and admin_level is null;

-- Pemetaan username ke email untuk login. Fungsi hanya mengembalikan email akun yang cocok.
create or replace function public.resolve_login_email(p_username text)
returns text language sql stable security definer set search_path = public, auth as $$
  select u.email from public.profiles p join auth.users u on u.id=p.id
  where lower(p.username)=lower(trim(p_username)) and p.status='active' limit 1;
$$;
revoke all on function public.resolve_login_email(text) from public;
grant execute on function public.resolve_login_email(text) to anon, authenticated;

-- Request tidak menyimpan password baru dalam bentuk teks biasa.
create table if not exists public.account_change_requests (
 id uuid primary key default gen_random_uuid(),
 requested_by uuid not null references public.profiles(id),
 new_email text not null,
 encrypted_secret text not null,
 status text not null default 'pending' check(status in ('pending','approved','rejected')) ,
 reviewed_by uuid references public.profiles(id),
 reviewed_at timestamptz,
 created_at timestamptz not null default now()
);
alter table public.account_change_requests enable row level security;
create policy account_change_admin_select on public.account_change_requests for select to authenticated using (public.is_admin());
create policy account_change_admin_insert on public.account_change_requests for insert to authenticated with check (public.is_admin() and requested_by=auth.uid());
create policy account_change_admin_update on public.account_change_requests for update to authenticated using (public.is_admin()) with check (public.is_admin());

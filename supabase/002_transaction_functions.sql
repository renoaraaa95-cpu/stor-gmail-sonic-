-- Jalankan SETELAH schema.sql yang sudah ada.
-- Fungsi transaksi dijalankan atomik di PostgreSQL; saldo tidak dimutasi dari browser.

create or replace function public.submit_deposit(p_room_id bigint, p_emails text[])
returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid(); v_room public.rooms%rowtype; v_count integer; v_total bigint; v_id uuid;
begin
  if v_uid is null then raise exception 'Silakan login.'; end if;
  if p_emails is null or cardinality(p_emails) < 1 or cardinality(p_emails) > 50 then raise exception 'Jumlah Gmail harus 1-50.'; end if;
  if exists(select 1 from unnest(p_emails) x where x is null or lower(trim(x)) !~ '^[a-z0-9._%+-]+@gmail\.com$') then raise exception 'Format Gmail tidak valid.'; end if;
  if (select count(distinct lower(trim(x))) from unnest(p_emails) x) <> cardinality(p_emails) then raise exception 'Email duplikat.'; end if;
  select * into v_room from public.rooms where id=p_room_id and active=true for update;
  if not found then raise exception 'Room sedang ditutup.'; end if;
  v_count := cardinality(p_emails);
  if (select count(*) from public.deposit_emails e join public.deposits d on d.id=e.deposit_id where d.user_id=v_uid and d.created_at >= date_trunc('day', now())) + v_count > v_room.daily_limit then raise exception 'Batas setoran harian terlampaui.'; end if;
  v_total := v_count * v_room.price_per_email;
  insert into public.deposits(user_id,room_id,email_count,total_amount,status) values(v_uid,p_room_id,v_count,v_total,'pending') returning id into v_id;
  insert into public.deposit_emails(deposit_id,email) select v_id,trim(x) from unnest(p_emails) x;
  return v_id;
end; $$;

create or replace function public.request_withdrawal(p_method text,p_owner_name text,p_account_number text,p_amount bigint)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_id uuid;
begin
  if v_uid is null then raise exception 'Silakan login.'; end if;
  if p_method not in ('DANA','OVO','GoPay','ShopeePay') or length(trim(p_owner_name)) < 2 or p_account_number !~ '^[0-9]{8,16}$' or p_amount < 1000 then raise exception 'Data penarikan tidak valid.'; end if;
  update public.balances set available=available-p_amount,reserved=reserved+p_amount,updated_at=now() where user_id=v_uid and available>=p_amount;
  if not found then raise exception 'Saldo tidak mencukupi.'; end if;
  insert into public.withdrawals(user_id,method,owner_name,account_number,amount,status) values(v_uid,p_method,trim(p_owner_name),p_account_number,p_amount,'pending') returning id into v_id;
  insert into public.balance_transactions(user_id,kind,amount,reference_type,reference_id,note) values(v_uid,'withdrawal_reserved',-p_amount,'withdrawal',v_id,'Saldo dicadangkan untuk penarikan');
  return v_id;
end; $$;

create or replace function public.review_deposit(p_deposit_id uuid,p_status text,p_note text default '')
returns void language plpgsql security definer set search_path = '' as $$
declare v_d public.deposits%rowtype; v_admin uuid := auth.uid();
begin
  if not public.is_admin() then raise exception 'Akses admin diperlukan.'; end if;
  if p_status not in ('approved','rejected','checking') then raise exception 'Status tidak valid.'; end if;
  select * into v_d from public.deposits where id=p_deposit_id for update;
  if not found or v_d.status not in ('pending','checking') then raise exception 'Setoran sudah diproses.'; end if;
  update public.deposits set status=p_status,note=left(coalesce(p_note,''),500),reviewed_at=now(),reviewed_by=v_admin where id=p_deposit_id;
  if p_status='approved' then
    update public.balances set available=available+v_d.total_amount,lifetime_earned=lifetime_earned+v_d.total_amount,updated_at=now() where user_id=v_d.user_id;
    insert into public.balance_transactions(user_id,kind,amount,reference_type,reference_id,note) values(v_d.user_id,'deposit_approved',v_d.total_amount,'deposit',v_d.id,'Setoran disetujui');
  end if;
  insert into public.audit_logs(admin_id,action,target_type,target_id,detail) values(v_admin,'review_deposit','deposit',v_d.id::text,jsonb_build_object('status',p_status,'note',left(coalesce(p_note,''),500)));
end; $$;

create or replace function public.review_withdrawal(p_withdrawal_id uuid,p_status text,p_note text default '')
returns void language plpgsql security definer set search_path = '' as $$
declare v_w public.withdrawals%rowtype; v_admin uuid := auth.uid();
begin
  if not public.is_admin() then raise exception 'Akses admin diperlukan.'; end if;
  if p_status not in ('processing','approved','rejected') then raise exception 'Status tidak valid.'; end if;
  select * into v_w from public.withdrawals where id=p_withdrawal_id for update;
  if not found or v_w.status not in ('pending','processing') then raise exception 'Penarikan sudah selesai.'; end if;
  if p_status='approved' then
    update public.balances set reserved=reserved-v_w.amount,updated_at=now() where user_id=v_w.user_id and reserved>=v_w.amount;
    if not found then raise exception 'Cadangan saldo tidak valid.'; end if;
  elsif p_status='rejected' then
    update public.balances set reserved=reserved-v_w.amount,available=available+v_w.amount,updated_at=now() where user_id=v_w.user_id and reserved>=v_w.amount;
    if not found then raise exception 'Cadangan saldo tidak valid.'; end if;
    insert into public.balance_transactions(user_id,kind,amount,reference_type,reference_id,note) values(v_w.user_id,'withdrawal_refund',v_w.amount,'withdrawal',v_w.id,'Penarikan ditolak; saldo dikembalikan');
  end if;
  update public.withdrawals set status=p_status,note=left(coalesce(p_note,''),500),reviewed_at=now(),reviewed_by=v_admin where id=v_w.id;
  insert into public.audit_logs(admin_id,action,target_type,target_id,detail) values(v_admin,'review_withdrawal','withdrawal',v_w.id::text,jsonb_build_object('status',p_status,'note',left(coalesce(p_note,''),500)));
end; $$;

create or replace function public.generate_reservation_codes(p_room_id bigint,p_quantity integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_room public.rooms%rowtype; v_codes jsonb;
begin
  if v_uid is null then raise exception 'Silakan login.'; end if;
  if p_quantity < 1 or p_quantity > 50 then raise exception 'Jumlah harus 1-50.'; end if;
  select * into v_room from public.rooms where id=p_room_id and active=true for update;
  if not found or v_room.generator_quota < p_quantity then raise exception 'Kuota generator tidak mencukupi atau room tidak aktif.'; end if;
  select jsonb_agg('SONIC-' || upper(encode(gen_random_bytes(5),'hex'))) into v_codes from generate_series(1,p_quantity);
  update public.rooms set generator_quota=generator_quota-p_quantity where id=p_room_id;
  insert into public.generator_usage(user_id,room_id,quantity,result_codes) values(v_uid,p_room_id,p_quantity,v_codes);
  return v_codes;
end; $$;

revoke all on function public.submit_deposit(bigint,text[]) from public;
revoke all on function public.request_withdrawal(text,text,text,bigint) from public;
revoke all on function public.review_deposit(uuid,text,text) from public;
revoke all on function public.review_withdrawal(uuid,text,text) from public;
revoke all on function public.generate_reservation_codes(bigint,integer) from public;
grant execute on function public.submit_deposit(bigint,text[]) to authenticated;
grant execute on function public.request_withdrawal(text,text,text,bigint) to authenticated;
grant execute on function public.review_deposit(uuid,text,text) to authenticated;
grant execute on function public.review_withdrawal(uuid,text,text) to authenticated;
grant execute on function public.generate_reservation_codes(bigint,integer) to authenticated;

-- Tambahkan email profil agar admin dapat melihat daftar pengguna tanpa akses ke auth.users.
alter table public.profiles add column if not exists email text;
update public.profiles p set email=u.email from auth.users u where u.id=p.id and p.email is null;
create unique index if not exists profiles_email_lower_idx on public.profiles(lower(email)) where email is not null;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_username text;
begin
  v_username := coalesce(nullif(new.raw_user_meta_data->>'username',''), split_part(new.email,'@',1));
  insert into public.profiles(id,username,display_name,email) values(new.id,v_username,coalesce(new.raw_user_meta_data->>'display_name',v_username),new.email);
  insert into public.balances(user_id) values(new.id);
  return new;
end; $$;

-- Kebijakan profiles_update_self dari schema awal tetap membatasi role='user' dan status='active'.

-- Tutup jalur mutasi langsung dari browser. Semua operasi ini wajib lewat RPC atomik.
drop policy if exists deposits_insert_owner on public.deposits;
drop policy if exists deposit_emails_insert_owner on public.deposit_emails;
drop policy if exists withdrawals_owner_insert on public.withdrawals;
drop policy if exists generator_usage_insert_owner on public.generator_usage;
drop policy if exists balances_admin_update on public.balances;
drop policy if exists ledger_admin_all on public.balance_transactions;
drop policy if exists deposits_admin_update on public.deposits;
drop policy if exists withdrawals_admin_update on public.withdrawals;
drop policy if exists audit_admin_only on public.audit_logs;
drop policy if exists audit_admin_read on public.audit_logs;
create policy audit_admin_read on public.audit_logs for select to authenticated using (public.is_admin());

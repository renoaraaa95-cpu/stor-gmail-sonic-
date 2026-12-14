-- =====================================================
-- STOR GMAIL SONIC
-- MIGRASI 005: SISTEM REFERRAL & REWARD
-- =====================================================

-- 1. Pengaturan nominal reward awal: Rp0 (nonaktif).
insert into public.website_settings(key, value, updated_at)
values ('referral_reward_amount', '0'::jsonb, now())
on conflict (key) do nothing;


-- 2. Registrasi pengguna dengan kode referral.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_username text;
  v_referral_code text;
  v_inviter uuid;
begin
  v_username := coalesce(
    nullif(new.raw_user_meta_data->>'username', ''),
    split_part(new.email, '@', 1)
  );

  v_referral_code := upper(trim(
    coalesce(new.raw_user_meta_data->>'referral_code', '')
  ));

  if v_referral_code <> '' then
    select id
    into v_inviter
    from public.profiles
    where upper(referral_code) = v_referral_code
    limit 1;
  end if;

  insert into public.profiles(
    id,
    username,
    display_name,
    email,
    referred_by
  )
  values(
    new.id,
    v_username,
    coalesce(new.raw_user_meta_data->>'display_name', v_username),
    new.email,
    v_inviter
  );

  insert into public.balances(user_id)
  values(new.id);

  if v_inviter is not null then
    insert into public.referrals(inviter_id, invited_id)
    values(v_inviter, new.id)
    on conflict (invited_id) do nothing;
  end if;

  return new;
end;
$$;


-- 3. Persetujuan setoran sekaligus pemeriksaan reward referral.
create or replace function public.review_deposit(
  p_deposit_id uuid,
  p_status text,
  p_note text default ''
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_d public.deposits%rowtype;
  v_ref public.referrals%rowtype;
  v_admin uuid := auth.uid();
  v_reward_amount bigint := 0;
  v_reward_id uuid;
  v_approved_count integer;
begin
  if not public.is_admin() then
    raise exception 'Akses admin diperlukan.';
  end if;

  if p_status not in ('approved','rejected','checking') then
    raise exception 'Status tidak valid.';
  end if;

  select *
  into v_d
  from public.deposits
  where id = p_deposit_id
  for update;

  if not found or v_d.status not in ('pending','checking') then
    raise exception 'Setoran sudah diproses.';
  end if;

  -- Kunci profil agar persetujuan setoran pengguna berjalan bergantian.
  perform 1
  from public.profiles
  where id = v_d.user_id
  for update;

  update public.deposits
  set
    status = p_status,
    note = left(coalesce(p_note,''),500),
    reviewed_at = now(),
    reviewed_by = v_admin
  where id = p_deposit_id;

  if p_status = 'approved' then

    -- Saldo pengguna dari setoran yang disetujui.
    update public.balances
    set
      available = available + v_d.total_amount,
      lifetime_earned = lifetime_earned + v_d.total_amount,
      updated_at = now()
    where user_id = v_d.user_id;

    insert into public.balance_transactions(
      user_id, kind, amount, reference_type, reference_id, note
    )
    values(
      v_d.user_id,
      'deposit_approved',
      v_d.total_amount,
      'deposit',
      v_d.id,
      'Setoran disetujui'
    );

    -- Hitung setoran yang sudah disetujui.
    select count(*)::integer
    into v_approved_count
    from public.deposits
    where user_id = v_d.user_id
      and status = 'approved';

    -- Referral hanya memenuhi syarat pada setoran pertama.
    if v_approved_count = 1 then

      select *
      into v_ref
      from public.referrals
      where invited_id = v_d.user_id
        and status = 'joined'
      for update;

      if found then

        -- Ambil nominal reward dari pengaturan admin.
        select
          case
            when value #>> '{}' ~ '^[0-9]+$'
            then (value #>> '{}')::bigint
            else 0
          end
        into v_reward_amount
        from public.website_settings
        where key = 'referral_reward_amount';

        v_reward_amount := coalesce(v_reward_amount, 0);

        if v_reward_amount > 0 then

          -- Satu referral hanya boleh menghasilkan satu reward.
          insert into public.referral_rewards(
            referral_id,
            user_id,
            amount
          )
          values(
            v_ref.id,
            v_ref.inviter_id,
            v_reward_amount
          )
          on conflict (referral_id) do nothing
          returning id into v_reward_id;

          -- Saldo hanya bertambah jika reward benar-benar dibuat.
          if v_reward_id is not null then

            update public.balances
            set
              available = available + v_reward_amount,
              lifetime_earned = lifetime_earned + v_reward_amount,
              updated_at = now()
            where user_id = v_ref.inviter_id;

            insert into public.balance_transactions(
              user_id,
              kind,
              amount,
              reference_type,
              reference_id,
              note
            )
            values(
              v_ref.inviter_id,
              'referral_reward',
              v_reward_amount,
              'referral',
              v_ref.id,
              'Reward referral dari setoran pertama teman'
            );

            update public.referrals
            set status = 'rewarded', qualified_at = now(), rewarded_at = now()
            where id = v_ref.id;

          else
            update public.referrals
            set status = 'rewarded'
            where id = v_ref.id;
          end if;

        else
          -- Memenuhi syarat, tetapi reward belum diaktifkan.
          update public.referrals
          set status = 'qualified', qualified_at = now()
          where id = v_ref.id;
        end if;
      end if;
    end if;
  end if;

  insert into public.audit_logs(
    admin_id, action, target_type, target_id, detail
  )
  values(
    v_admin,
    'review_deposit',
    'deposit',
    v_d.id::text,
    jsonb_build_object(
      'status', p_status,
      'note', left(coalesce(p_note,''),500)
    )
  );
end;
$$;

-- 4. Hak eksekusi fungsi persetujuan setoran.
revoke all on function public.review_deposit(uuid,text,text) from public;
grant execute on function public.review_deposit(uuid,text,text) to authenticated;

-- SELESAI

-- =====================================================
-- 5. ADMIN MENGATUR NOMINAL DAN MEMBAYAR REWARD TERTUNDA
-- =====================================================

create or replace function public.admin_set_referral_reward(
    p_amount bigint
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_ref public.referrals%rowtype;
    v_reward_id uuid;
begin
    if not public.is_admin() then
        raise exception 'Akses admin diperlukan.';
    end if;

    if p_amount is null or p_amount < 0 or p_amount > 1000000000 then
        raise exception 'Nominal reward tidak valid.';
    end if;

    -- Simpan nominal reward yang ditentukan admin.
    insert into public.website_settings(key, value, updated_at)
    values (
        'referral_reward_amount',
        to_jsonb(p_amount),
        now()
    )
    on conflict (key)
    do update set
        value = excluded.value,
        updated_at = now();

    -- Rp0 berarti reward dinonaktifkan.
    if p_amount = 0 then
        return;
    end if;

    -- Proses referral yang sudah memenuhi syarat.
    for v_ref in
        select *
        from public.referrals
        where status = 'qualified'
        order by created_at
        for update
    loop
        v_reward_id := null;

        -- Pastikan satu referral hanya mendapat satu reward.
        insert into public.referral_rewards(
            referral_id,
            user_id,
            amount
        )
        values (
            v_ref.id,
            v_ref.inviter_id,
            p_amount
        )
        on conflict (referral_id) do nothing
        returning id into v_reward_id;

        -- Saldo hanya bertambah jika reward baru berhasil dibuat.
        if v_reward_id is not null then
            update public.balances
            set
                available = available + p_amount,
                lifetime_earned = lifetime_earned + p_amount,
                updated_at = now()
            where user_id = v_ref.inviter_id;

            insert into public.balance_transactions(
                user_id,
                kind,
                amount,
                reference_type,
                reference_id,
                note
            )
            values (
                v_ref.inviter_id,
                'referral_reward',
                p_amount,
                'referral',
                v_ref.id,
                'Reward referral dari setoran pertama teman'
            );
        end if;

        update public.referrals
        set
            status = 'rewarded',
            rewarded_at = coalesce(rewarded_at, now())
        where id = v_ref.id;
    end loop;
end;
$$;

revoke all on function public.admin_set_referral_reward(bigint)
from public;

grant execute on function public.admin_set_referral_reward(bigint)
to authenticated;

-- SELESAI MIGRASI REFERRAL

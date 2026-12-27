-- HeartTalk: Host recharge guard and 20-coin referral rewards.
-- Additive migration. It does not delete or rewrite payment, wallet, withdrawal, or Host history.
-- Apply only after owner approval. Frontend recharge hiding depends on this migration being applied first.

-- ---------------------------------------------------------------------------
-- Host account detection
-- Any Host record (active, paused, suspended, or removed) or an approved Host
-- application is treated as a Host account for the recharge restriction.
-- ---------------------------------------------------------------------------
create or replace function public.hearttalk_is_host_account(p_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_user_id is not null and (
    exists (select 1 from public.hosts h where h.user_id = p_user_id)
    or exists (
      select 1 from public.host_applications a
      where a.user_id = p_user_id and a.status = 'approved'
    )
  );
$$;
revoke all on function public.hearttalk_is_host_account(uuid) from public, anon;
grant execute on function public.hearttalk_is_host_account(uuid) to authenticated, service_role;

create or replace function public.hearttalk_get_my_account_flags()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'user_id', auth.uid(),
    'is_host', public.hearttalk_is_host_account(auth.uid())
  );
$$;
revoke all on function public.hearttalk_get_my_account_flags() from public, anon;
grant execute on function public.hearttalk_get_my_account_flags() to authenticated;

-- ---------------------------------------------------------------------------
-- Manual UPI recharge: preserve existing signature and behavior for Users.
-- Hosts are rejected server-side before any request row is created.
-- ---------------------------------------------------------------------------
create or replace function public.hearttalk_submit_manual_upi_recharge_request(p_package_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_package public.coin_packages%rowtype;
  v_id uuid;
begin
  if v_user is null then
    raise exception 'Please log in first';
  end if;
  if public.hearttalk_is_host_account(v_user) then
    raise exception 'Host accounts cannot recharge coins';
  end if;
  if p_package_code is null or char_length(trim(p_package_code)) not between 2 and 40 then
    raise exception 'Select a valid coin package';
  end if;

  select * into v_package
  from public.coin_packages
  where package_code = trim(p_package_code) and active = true;

  if not found then
    raise exception 'This coin package is unavailable';
  end if;

  insert into public.hearttalk_manual_upi_recharges
    (user_id, package_code, package_title, amount_paise, coins, paid_coins, bonus_coins, utr)
  values
    (v_user, v_package.package_code, v_package.title, v_package.amount_paise,
     v_package.coins, coalesce(v_package.base_coins, v_package.paid_coins, v_package.coins), v_package.bonus_coins, null)
  returning id into v_id;

  return jsonb_build_object(
    'request_id', v_id,
    'status', 'pending',
    'amount_paise', v_package.amount_paise,
    'coins', v_package.coins,
    'paid_coins', coalesce(v_package.base_coins, v_package.paid_coins, v_package.coins),
    'bonus_coins', v_package.bonus_coins
  );
end;
$$;
revoke all on function public.hearttalk_submit_manual_upi_recharge_request(text) from public, anon;
grant execute on function public.hearttalk_submit_manual_upi_recharge_request(text) to authenticated;

-- ---------------------------------------------------------------------------
-- Referral storage
-- ---------------------------------------------------------------------------
create table if not exists public.hearttalk_referral_codes (
  user_id uuid primary key references auth.users(id) on delete cascade,
  code text not null unique check (code ~ '^[A-Z0-9]{8,12}$'),
  created_at timestamptz not null default now()
);
alter table public.hearttalk_referral_codes enable row level security;
revoke all on public.hearttalk_referral_codes from public, anon, authenticated;

create table if not exists public.hearttalk_referral_visits (
  id uuid primary key default gen_random_uuid(),
  referral_code text not null,
  referrer_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '30 days'),
  consumed_at timestamptz,
  consumed_by uuid references auth.users(id) on delete set null
);
create index if not exists hearttalk_referral_visits_referrer_idx
  on public.hearttalk_referral_visits(referrer_id, created_at desc);
create index if not exists hearttalk_referral_visits_code_idx
  on public.hearttalk_referral_visits(referral_code);
alter table public.hearttalk_referral_visits enable row level security;
revoke all on public.hearttalk_referral_visits from public, anon, authenticated;

create table if not exists public.hearttalk_referrals (
  id uuid primary key default gen_random_uuid(),
  referral_code text not null,
  referrer_id uuid not null references auth.users(id) on delete cascade,
  invitee_id uuid not null unique references auth.users(id) on delete cascade,
  visit_id uuid not null unique references public.hearttalk_referral_visits(id) on delete restrict,
  status text not null default 'credited' check (status in ('credited','rejected')),
  reward_type text not null check (reward_type in ('user_coins','host_reward_coins')),
  reward_amount integer not null default 20 check (reward_amount = 20),
  rejection_reason text,
  attributed_at timestamptz not null default now(),
  credited_at timestamptz,
  check (invitee_id <> referrer_id)
);
create index if not exists hearttalk_referrals_referrer_idx
  on public.hearttalk_referrals(referrer_id, attributed_at desc);
alter table public.hearttalk_referrals enable row level security;
revoke all on public.hearttalk_referrals from public, anon, authenticated;

create table if not exists public.hearttalk_referral_rewards (
  id uuid primary key default gen_random_uuid(),
  referral_id uuid not null unique references public.hearttalk_referrals(id) on delete restrict,
  referrer_id uuid not null references auth.users(id) on delete cascade,
  invitee_id uuid not null unique references auth.users(id) on delete cascade,
  reward_type text not null check (reward_type in ('user_coins','host_reward_coins')),
  amount integer not null check (amount = 20),
  ledger_reference text not null unique,
  created_at timestamptz not null default now()
);
create index if not exists hearttalk_referral_rewards_referrer_idx
  on public.hearttalk_referral_rewards(referrer_id, created_at desc);
alter table public.hearttalk_referral_rewards enable row level security;
revoke all on public.hearttalk_referral_rewards from public, anon, authenticated;

-- Allow the new wallet entry type without changing existing ledger rows.
alter table public.wallet_ledger drop constraint if exists wallet_ledger_entry_type_check;
alter table public.wallet_ledger add constraint wallet_ledger_entry_type_check
  check (entry_type in ('purchase','spend','refund','admin_adjustment','login_bonus','referral_reward'));
create unique index if not exists wallet_ledger_referral_reference_unique_idx
  on public.wallet_ledger(reference_id) where entry_type = 'referral_reward' and reference_id is not null;

-- Allow Host referral rewards in the existing separate Host cash ledger.
alter table public.hearttalk_host_cash_ledger drop constraint if exists hearttalk_host_cash_ledger_entry_type_check;
alter table public.hearttalk_host_cash_ledger add constraint hearttalk_host_cash_ledger_entry_type_check
  check (entry_type in ('earning_credit','withdrawal_hold','withdrawal_release','withdrawal_paid','admin_adjustment','referral_reward'));
create unique index if not exists hearttalk_host_cash_referral_reference_unique_idx
  on public.hearttalk_host_cash_ledger(source_reference)
  where entry_type = 'referral_reward' and source_reference is not null;

-- Backfill one code for every existing profile/auth account. The code is
-- random, not sequential, and does not expose the internal user UUID.
do $$
declare
  r record;
  v_code text;
  i integer;
begin
  for r in
    select p.id as user_id from public.profiles p
    union
    select h.user_id from public.hosts h
  loop
    if not exists (select 1 from public.hearttalk_referral_codes c where c.user_id = r.user_id) then
      for i in 1..12 loop
        v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
        if not exists (select 1 from public.hearttalk_referral_codes c where c.code = v_code) then
          insert into public.hearttalk_referral_codes(user_id, code)
          values (r.user_id, v_code)
          on conflict (user_id) do nothing;
          exit;
        end if;
      end loop;
    end if;
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- Referral RPCs
-- ---------------------------------------------------------------------------
create or replace function public.hearttalk_get_or_create_referral_code()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_code text;
  i integer;
begin
  if v_user is null then
    raise exception 'Authentication required';
  end if;

  select code into v_code
  from public.hearttalk_referral_codes
  where user_id = v_user;

  if v_code is null then
    for i in 1..12 loop
      v_code := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10));
      begin
        insert into public.hearttalk_referral_codes(user_id, code)
        values (v_user, v_code)
        on conflict (user_id) do nothing;
      exception when unique_violation then
        v_code := null;
      end;
      if v_code is not null then
        exit;
      end if;
    end loop;
    select code into v_code from public.hearttalk_referral_codes where user_id = v_user;
  end if;

  if v_code is null then
    raise exception 'Could not create a referral code. Please try again.';
  end if;
  return jsonb_build_object('code', v_code);
end;
$$;
revoke all on function public.hearttalk_get_or_create_referral_code() from public, anon;
grant execute on function public.hearttalk_get_or_create_referral_code() to authenticated;

create or replace function public.hearttalk_record_referral_visit(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_code text := upper(trim(coalesce(p_code, '')));
  v_referrer uuid;
  v_visit uuid;
  v_expires timestamptz;
begin
  if v_code !~ '^[A-Z0-9]{8,12}$' then
    raise exception 'Invalid referral code';
  end if;
  select user_id into v_referrer
  from public.hearttalk_referral_codes
  where code = v_code;
  if v_referrer is null then
    raise exception 'Referral code not found';
  end if;

  insert into public.hearttalk_referral_visits(referral_code, referrer_id)
  values (v_code, v_referrer)
  returning id, expires_at into v_visit, v_expires;

  return jsonb_build_object('visit_id', v_visit, 'expires_at', v_expires);
end;
$$;
revoke all on function public.hearttalk_record_referral_visit(text) from public;
grant execute on function public.hearttalk_record_referral_visit(text) to anon, authenticated;

create or replace function public.hearttalk_claim_referral(p_visit_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_visit public.hearttalk_referral_visits%rowtype;
  v_user_created timestamptz;
  v_user_email text;
  v_user_phone text;
  v_ref_email text;
  v_ref_phone text;
  v_profile public.profiles%rowtype;
  v_is_host boolean;
  v_referral_id uuid;
  v_reward_type text;
  v_ledger_ref text := 'referral:' || auth.uid()::text;
  v_existing public.hearttalk_referrals%rowtype;
begin
  if v_user is null then
    raise exception 'Authentication required';
  end if;
  if p_visit_id is null then
    raise exception 'Referral visit is missing';
  end if;

  select * into v_existing
  from public.hearttalk_referrals
  where invitee_id = v_user;
  if found then
    return jsonb_build_object(
      'status', 'already_processed',
      'credited', v_existing.status = 'credited',
      'reward_type', v_existing.reward_type,
      'reward_amount', v_existing.reward_amount
    );
  end if;

  select * into v_visit
  from public.hearttalk_referral_visits
  where id = p_visit_id
  for update;
  if not found then
    raise exception 'This referral link is not valid';
  end if;
  if v_visit.consumed_at is not null then
    raise exception 'This referral link was already used';
  end if;
  if now() > v_visit.expires_at then
    raise exception 'This referral link has expired';
  end if;
  if v_visit.referrer_id = v_user then
    raise exception 'You cannot use your own referral link';
  end if;

  select created_at, lower(coalesce(email, '')), coalesce(phone, '')
  into v_user_created, v_user_email, v_user_phone
  from auth.users where id = v_user;
  if v_user_created is null or v_user_created < v_visit.created_at then
    raise exception 'Referral rewards are only for new HeartTalk accounts';
  end if;

  select lower(coalesce(email, '')), coalesce(phone, '')
  into v_ref_email, v_ref_phone
  from auth.users where id = v_visit.referrer_id;
  if v_ref_email is null and v_ref_phone is null then
    raise exception 'The referrer account is not available';
  end if;
  if (v_user_email <> '' and v_user_email = v_ref_email)
     or (v_user_phone <> '' and v_user_phone = v_ref_phone) then
    raise exception 'Self-referral is not allowed';
  end if;

  select * into v_profile
  from public.profiles
  where id = v_user;
  if not found
     or v_profile.terms_accepted_at is null
     or coalesce(v_profile.age, 0) < 18
     or lower(coalesce(v_profile.gender, '')) not in ('female','male') then
    raise exception 'Complete your HeartTalk profile before claiming this referral';
  end if;

  select public.hearttalk_is_host_account(v_visit.referrer_id) into v_is_host;
  v_reward_type := case when v_is_host then 'host_reward_coins' else 'user_coins' end;

  insert into public.hearttalk_referrals(
    referral_code, referrer_id, invitee_id, visit_id, status, reward_type,
    reward_amount, credited_at
  ) values (
    v_visit.referral_code, v_visit.referrer_id, v_user, v_visit.id, 'credited',
    v_reward_type, 20, now()
  )
  on conflict (invitee_id) do nothing
  returning id into v_referral_id;

  if v_referral_id is null then
    select * into v_existing from public.hearttalk_referrals where invitee_id = v_user;
    return jsonb_build_object(
      'status', 'already_processed',
      'credited', v_existing.status = 'credited',
      'reward_type', v_existing.reward_type,
      'reward_amount', v_existing.reward_amount
    );
  end if;

  if v_is_host then
    insert into public.hearttalk_host_cash_ledger(
      host_id, amount_paise, entry_type, reference_id, source_reference, note
    ) values (
      v_visit.referrer_id, 1000, 'referral_reward', v_referral_id, v_ledger_ref,
      'Referral reward: 20 Host reward coins (₹10.00 at ₹0.50 per Host reward coin)'
    );
  else
    insert into public.wallet_ledger(user_id, amount, entry_type, reference_id)
    values (v_visit.referrer_id, 20, 'referral_reward', v_ledger_ref);
  end if;

  insert into public.hearttalk_referral_rewards(
    referral_id, referrer_id, invitee_id, reward_type, amount, ledger_reference
  ) values (
    v_referral_id, v_visit.referrer_id, v_user, v_reward_type, 20, v_ledger_ref
  );

  update public.hearttalk_referral_visits
  set consumed_at = now(), consumed_by = v_user
  where id = v_visit.id;

  return jsonb_build_object(
    'status', 'credited',
    'credited', true,
    'reward_type', v_reward_type,
    'reward_amount', 20
  );
end;
$$;
revoke all on function public.hearttalk_claim_referral(uuid) from public, anon;
grant execute on function public.hearttalk_claim_referral(uuid) to authenticated;

create or replace function public.hearttalk_get_my_referral_summary()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_code text;
  v_referrals jsonb;
begin
  if v_user is null then
    raise exception 'Authentication required';
  end if;
  select code into v_code from public.hearttalk_referral_codes where user_id = v_user;
  select coalesce(jsonb_agg(jsonb_build_object(
    'status', r.status,
    'reward_type', r.reward_type,
    'reward_amount', r.reward_amount,
    'credited_at', r.credited_at,
    'attributed_at', r.attributed_at
  ) order by r.attributed_at desc), '[]'::jsonb)
  into v_referrals
  from public.hearttalk_referrals r
  where r.referrer_id = v_user;

  return jsonb_build_object(
    'code', v_code,
    'credited_count', (
      select count(*) from public.hearttalk_referrals r
      where r.referrer_id = v_user and r.status = 'credited'
    ),
    'reward_total', (
      select coalesce(sum(r.reward_amount), 0) from public.hearttalk_referrals r
      where r.referrer_id = v_user and r.status = 'credited'
    ),
    'referrals', v_referrals
  );
end;
$$;
revoke all on function public.hearttalk_get_my_referral_summary() from public, anon;
grant execute on function public.hearttalk_get_my_referral_summary() to authenticated;

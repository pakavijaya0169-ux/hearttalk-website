-- HeartTalk product audit phase 1.
-- Additive security and discovery fixes. Preserves existing wallet, call, gift,
-- withdrawal, referral and support records.

-- ---------------------------------------------------------------------------
-- Profile schema used by onboarding and discovery.
-- Some production databases may already have preferred_language from an
-- earlier manual SQL change. IF NOT EXISTS keeps this migration safe.
-- ---------------------------------------------------------------------------
alter table public.profiles
  add column if not exists preferred_language text;
alter table public.profiles
  add column if not exists interests text[] not null default '{}'::text[];

create index if not exists profiles_preferred_language_idx
  on public.profiles(preferred_language);
create index if not exists profiles_account_status_created_idx
  on public.profiles(account_status, created_at desc);

-- ---------------------------------------------------------------------------
-- Login bonus: eligible active normal Users only. Hosts are never eligible.
-- Return shape now matches the frontend: { credited, bonus_coins, reason }.
-- Existing ledger records are preserved.
-- ---------------------------------------------------------------------------
drop function if exists public.hearttalk_claim_login_bonus();
create or replace function public.hearttalk_claim_login_bonus()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_rows integer := 0;
begin
  if v_user is null then
    raise exception 'Authentication required';
  end if;

  if public.hearttalk_is_host_account(v_user) then
    return jsonb_build_object('credited', false, 'bonus_coins', 0, 'reason', 'hosts_are_not_eligible');
  end if;

  if not exists (
    select 1
    from public.profiles p
    where p.id = v_user
      and p.account_status = 'active'
      and lower(coalesce(p.gender, '')) = 'male'
  ) then
    return jsonb_build_object('credited', false, 'bonus_coins', 0, 'reason', 'eligible_normal_users_only');
  end if;

  insert into public.wallet_ledger(user_id, amount, entry_type, reference_id)
  values (v_user, 10, 'login_bonus', 'first-login')
  on conflict (user_id) where entry_type = 'login_bonus' do nothing;
  get diagnostics v_rows = row_count;

  return jsonb_build_object(
    'credited', v_rows = 1,
    'bonus_coins', case when v_rows = 1 then 10 else 0 end,
    'reason', case when v_rows = 1 then 'credited' else 'already_claimed' end
  );
end;
$$;
revoke all on function public.hearttalk_claim_login_bonus() from public, anon;
grant execute on function public.hearttalk_claim_login_bonus() to authenticated;

-- ---------------------------------------------------------------------------
-- Server-side discovery feed.
-- One read-only RPC returns only public profile fields, excludes blocked users
-- in both directions, applies role/language/search/interest filters, and sorts
-- verified online Hosts first. No private auth fields are returned.
-- ---------------------------------------------------------------------------
create or replace function public.hearttalk_get_discover_feed(
  p_limit integer default 60,
  p_offset integer default 0,
  p_role text default 'all',
  p_language text default null,
  p_search text default null,
  p_interest text default null
)
returns table(
  user_id uuid,
  display_name text,
  username text,
  age integer,
  country text,
  bio text,
  avatar_url text,
  gender text,
  preferred_language text,
  is_host boolean,
  is_verified_host boolean,
  is_online boolean,
  last_seen timestamptz,
  total_count bigint
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_limit integer := greatest(1, least(coalesce(p_limit, 60), 100));
  v_offset integer := greatest(0, coalesce(p_offset, 0));
  v_role text := case when p_role in ('hosts', 'members') then p_role else 'all' end;
  v_language text := nullif(trim(coalesce(p_language, '')), '');
  v_search text := nullif(trim(coalesce(p_search, '')), '');
  v_interest text := nullif(trim(coalesce(p_interest, '')), '');
  v_preferred text;
begin
  if v_user is null then
    raise exception 'Authentication required';
  end if;

  select nullif(trim(coalesce(p.preferred_language, '')), '')
    into v_preferred
  from public.profiles p
  where p.id = v_user;

  return query
  with host_info as (
    select
      h.user_id,
      exists (
        select 1 from public.host_applications a
        where a.user_id = h.user_id and a.status = 'approved'
      ) and exists (
        select 1 from public.host_kyc_documents d
        where d.user_id = h.user_id
          and d.document_type = 'video_selfie'
          and d.status = 'approved'
      ) as verified
    from public.hosts h
    where h.host_status = 'active'
  ),
  filtered as (
    select
      p.id,
      coalesce(p.display_name, '') as display_name,
      p.username,
      p.age,
      coalesce(p.country, '') as country,
      coalesce(p.bio, '') as bio,
      p.avatar_url,
      p.gender,
      p.preferred_language,
      p.created_at,
      (hi.user_id is not null) as is_host,
      coalesce(hi.verified, false) as is_verified_host,
      coalesce(pr.last_seen >= now() - interval '90 seconds', false) as is_online,
      pr.last_seen
    from public.profiles p
    left join host_info hi on hi.user_id = p.id
    left join public.hearttalk_presence pr on pr.user_id = p.id
    where p.account_status = 'active'
      and p.id <> v_user
      and coalesce(trim(p.display_name), '') <> ''
      and coalesce(p.age, 0) >= 18
      and not exists (
        select 1 from public.blocked_users b
        where (b.blocker_id = v_user and b.blocked_user_id = p.id)
           or (b.blocker_id = p.id and b.blocked_user_id = v_user)
      )
      and (
        v_role = 'all'
        or (v_role = 'hosts' and hi.user_id is not null)
        or (v_role = 'members' and hi.user_id is null)
      )
      and (
        v_language is null
        or lower(coalesce(p.preferred_language, '')) = lower(v_language)
      )
      and (
        v_search is null
        or (
          coalesce(p.display_name, '') || ' ' ||
          coalesce(p.username, '') || ' ' ||
          coalesce(p.country, '') || ' ' ||
          coalesce(p.bio, '')
        ) ilike '%' || v_search || '%'
      )
      and (
        v_interest is null
        or coalesce(p.interests, '{}'::text[]) @> array[v_interest]
        or coalesce(p.bio, '') ilike '%' || v_interest || '%'
      )
  ),
  counted as (
    select f.*, count(*) over() as total_count
    from filtered f
  )
  select
    c.id,
    c.display_name,
    c.username,
    c.age,
    c.country,
    c.bio,
    c.avatar_url,
    c.gender,
    c.preferred_language,
    c.is_host,
    c.is_verified_host,
    c.is_online,
    c.last_seen,
    c.total_count
  from counted c
  order by
    c.is_verified_host desc,
    c.is_online desc,
    c.is_host desc,
    case
      when v_preferred is not null
       and lower(coalesce(c.preferred_language, '')) = lower(v_preferred)
      then 0 else 1
    end,
    c.is_online desc,
    c.created_at desc
  limit v_limit
  offset v_offset;
end;
$$;
revoke all on function public.hearttalk_get_discover_feed(integer, integer, text, text, text, text) from public, anon;
grant execute on function public.hearttalk_get_discover_feed(integer, integer, text, text, text, text) to authenticated;

-- ---------------------------------------------------------------------------
-- Referral hardening:
-- * rate limit anonymous visit creation per code
-- * reject inactive referrer accounts
-- * require a confirmed contact channel for the claiming invitee
-- * require active profiles for both sides
-- Reward amounts, once-only rules and wallet separation are unchanged.
-- ---------------------------------------------------------------------------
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
  v_recent integer;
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

  if exists (
    select 1 from public.profiles p
    where p.id = v_referrer and p.account_status <> 'active'
  ) then
    raise exception 'Referral code is not available';
  end if;

  select count(*) into v_recent
  from public.hearttalk_referral_visits v
  where v.referral_code = v_code
    and v.created_at > now() - interval '10 minutes';
  if v_recent >= 25 then
    raise exception 'Too many referral visits. Please try again later.';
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
  v_user_email_confirmed_at timestamptz;
  v_user_phone_confirmed_at timestamptz;
  v_ref_email text;
  v_ref_phone text;
  v_ref_status text;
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

  select
    created_at,
    lower(coalesce(email, '')),
    coalesce(phone, ''),
    email_confirmed_at,
    phone_confirmed_at
  into
    v_user_created,
    v_user_email,
    v_user_phone,
    v_user_email_confirmed_at,
    v_user_phone_confirmed_at
  from auth.users where id = v_user;
  if v_user_created is null or v_user_created < v_visit.created_at then
    raise exception 'Referral rewards are only for new HeartTalk accounts';
  end if;
  if v_user_email_confirmed_at is null and v_user_phone_confirmed_at is null then
    raise exception 'Verify your email or phone before claiming this referral';
  end if;

  select lower(coalesce(email, '')), coalesce(phone, '')
  into v_ref_email, v_ref_phone
  from auth.users where id = v_visit.referrer_id;
  if v_ref_email is null and v_ref_phone is null then
    raise exception 'The referrer account is not available';
  end if;

  select p.account_status into v_ref_status
  from public.profiles p where p.id = v_visit.referrer_id;
  if v_ref_status is not null and v_ref_status <> 'active' then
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
     or v_profile.account_status <> 'active'
     or v_profile.terms_accepted_at is null
     or coalesce(v_profile.age, 0) < 18
     or lower(coalesce(v_profile.gender, '')) not in ('female', 'male') then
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

-- ---------------------------------------------------------------------------
-- Host earnings summary: include the existing 20-coin Host referral reward
-- (₹10.00 = 1000 paise) in totals, breakdown and history. Existing fields and
-- all gift/call earning rules are preserved.
-- ---------------------------------------------------------------------------
create or replace function public.hearttalk_get_host_earnings()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_gift_coins bigint;
  v_call_coins bigint;
  v_referral_coins bigint;
  v_total bigint;
  v_gift_count bigint;
  v_call_count bigint;
  v_referral_count bigint;
  v_recent jsonb;
  v_available_paise bigint;
begin
  if v_user is null then raise exception 'Authentication required'; end if;

  select coalesce(sum(earned_coins), 0) into v_gift_coins
  from public.hearttalk_host_earnings where host_id = v_user;
  select coalesce(sum(earned_coins), 0), count(*) into v_call_coins, v_call_count
  from public.hearttalk_call_session_earnings where host_id = v_user;
  select coalesce(sum(amount), 0), count(*) into v_referral_coins, v_referral_count
  from public.hearttalk_referral_rewards
  where referrer_id = v_user and reward_type = 'host_reward_coins' and amount = 20;
  select count(*) into v_gift_count
  from public.hearttalk_host_earnings where host_id = v_user;

  v_total := v_gift_coins + v_call_coins + v_referral_coins;

  select coalesce(sum(amount_paise), 0) into v_available_paise
  from public.hearttalk_host_cash_ledger where host_id = v_user;

  select coalesce(jsonb_agg(item order by sort_at desc), '[]'::jsonb) into v_recent
  from (
    select item, sort_at from (
      select jsonb_build_object(
        'gift_event_id', e.gift_event_id,
        'earned_coins', e.earned_coins,
        'created_at', e.created_at,
        'gift_title', c.title,
        'emoji', c.emoji,
        'earned_value_paise', e.earned_coins::bigint * 50
      ) item, e.created_at sort_at
      from public.hearttalk_host_earnings e
      join public.hearttalk_gift_events g on g.id = e.gift_event_id
      join public.hearttalk_gift_catalog c on c.gift_code = g.gift_code
      where e.host_id = v_user
      union all
      select jsonb_build_object(
        'gift_event_id', null,
        'call_id', e.call_id,
        'earned_coins', e.earned_coins,
        'created_at', e.created_at,
        'gift_title', case when e.call_type = 'voice' then 'Voice call earnings' else 'Video call earnings' end,
        'emoji', '📞',
        'earned_value_paise', e.earned_coins::bigint * 50
      ) item, e.created_at sort_at
      from public.hearttalk_call_session_earnings e
      where e.host_id = v_user
      union all
      select jsonb_build_object(
        'gift_event_id', null,
        'referral_reward_id', r.id,
        'earned_coins', 20,
        'created_at', r.created_at,
        'gift_title', 'Referral reward (20 Host reward coins)',
        'emoji', '🎉',
        'earned_value_paise', 1000
      ) item, r.created_at sort_at
      from public.hearttalk_referral_rewards r
      where r.referrer_id = v_user and r.reward_type = 'host_reward_coins'
    ) history_rows
  ) q;

  return jsonb_build_object(
    'earned_coins', v_total,
    'gift_earned_coins', v_gift_coins,
    'call_earned_coins', v_call_coins,
    'referral_earned_coins', v_referral_coins,
    'gift_count', v_gift_count,
    'call_count', v_call_count,
    'referral_reward_count', v_referral_count,
    'earning_count', v_gift_count + v_call_count + v_referral_count,
    'history', v_recent,
    'available_amount_paise', v_available_paise,
    'host_coin_value_paise', 50,
    'cash_withdrawal_enabled', true,
    'chat_billing_coins', 0
  );
end;
$$;
revoke all on function public.hearttalk_get_host_earnings() from public, anon;
grant execute on function public.hearttalk_get_host_earnings() to authenticated;

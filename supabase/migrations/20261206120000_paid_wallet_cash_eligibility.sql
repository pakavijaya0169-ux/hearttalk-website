-- HeartTalk: separate non-cash login bonus from paid coins used for Host-earning actions.
-- Cashfree Edge Functions and credit_verified_cashfree_coin_purchase() are intentionally untouched.
-- This migration is designed for review/testing on the free GitHub working branch first.

begin;

alter table public.wallet_ledger
  add column if not exists coin_source text not null default 'paid';

do $ht$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'wallet_ledger_coin_source_check'
      and conrelid = 'public.wallet_ledger'::regclass
  ) then
    alter table public.wallet_ledger
      add constraint wallet_ledger_coin_source_check
      check (coin_source in ('paid','bonus'));
  end if;
end;
$ht$;

-- Preserve the existing total wallet balance; only mark the original bonus credits as bonus.
update public.wallet_ledger
set coin_source = 'bonus'
where (entry_type = 'login_bonus' or (entry_type = 'admin_adjustment' and amount > 0))
  and coin_source <> 'bonus';

comment on column public.wallet_ledger.coin_source is
  'paid = purchased/admin-paid wallet value; bonus = non-cash promotional value. Calls and Host gifts may only consume paid coins.';

-- This helper conservatively limits paid balance to the actual net wallet balance.
-- Historical spends predate source tracking; this prevents reclassifying more coins
-- as paid than the user's real net wallet balance.
create or replace function public.hearttalk_get_paid_wallet_balance(p_user_id uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $function$
  with balances as (
    select
      coalesce(sum(amount), 0)::bigint as total_balance,
      coalesce(sum(amount) filter (where coin_source = 'paid'), 0)::bigint as paid_ledger_balance
    from public.wallet_ledger
    where user_id = p_user_id
  )
  select greatest(
    0::bigint,
    least(greatest(total_balance, 0::bigint), paid_ledger_balance)
  )
  from balances;
$function$;

revoke all on function public.hearttalk_get_paid_wallet_balance(uuid)
  from public, anon, authenticated;


-- Positive Admin grants are promotional value, not verified paid recharge value.
do $ht$
declare
  v_definition text;
  v_old text;
  v_new text;
begin
  v_definition := pg_get_functiondef('public.admin_adjust_wallet_balance(uuid,integer,text)'::regprocedure);

  v_old := $old$ insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
 values(p_user_id,p_amount,'admin_adjustment',v_ref);$old$;
  v_new := $new$ insert into public.wallet_ledger(user_id,amount,entry_type,reference_id,coin_source)
 values(p_user_id,p_amount,'admin_adjustment',v_ref,case when p_amount > 0 then 'bonus' else 'paid' end);$new$;
  if position(v_old in v_definition) = 0 then
    raise exception 'Could not safely patch admin_adjust_wallet_balance; review current definition';
  end if;
  v_definition := replace(v_definition, v_old, v_new);
  execute v_definition;
end;
$ht$;

-- A self-only read API for the wallet screen; it never accepts another user's ID.
create or replace function public.hearttalk_get_paid_wallet_balance()
returns bigint
language plpgsql
stable
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;
  return public.hearttalk_get_paid_wallet_balance(auth.uid());
end;
$function$;

revoke all on function public.hearttalk_get_paid_wallet_balance()
  from public, anon;
grant execute on function public.hearttalk_get_paid_wallet_balance()
  to authenticated;

-- Login bonus is for an adult, active regular account only. A pending/approved Host
-- applicant or an existing Host cannot claim it. Existing pre-Host claims remain valid.
create or replace function public.hearttalk_claim_login_bonus()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user uuid := auth.uid();
  v_inserted integer;
begin
  if v_user is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1
    from public.profiles p
    where p.id = v_user
      and p.age >= 18
      and p.account_status = 'active'
      and not exists (
        select 1 from public.hosts h where h.user_id = v_user
      )
      and not exists (
        select 1
        from public.host_applications a
        where a.user_id = v_user and a.status in ('pending','approved')
      )
  ) then
    return jsonb_build_object(
      'success', true,
      'credited', false,
      'bonus_coins', 0,
      'message', 'Login bonus is available to eligible regular User accounts only'
    );
  end if;

  insert into public.wallet_ledger(user_id, amount, entry_type, reference_id, coin_source)
  values (v_user, 10, 'login_bonus', 'welcome_bonus_10', 'bonus')
  on conflict (user_id) where entry_type = 'login_bonus' do nothing;

  get diagnostics v_inserted = row_count;

  return jsonb_build_object(
    'success', true,
    'credited', (v_inserted = 1),
    'bonus_coins', case when v_inserted = 1 then 10 else 0 end,
    'message', case when v_inserted = 1 then '10 coins credited' else 'Login bonus already claimed' end
  );
end;
$function$;

revoke all on function public.hearttalk_claim_login_bonus() from public, anon;
grant execute on function public.hearttalk_claim_login_bonus() to authenticated;

-- Eligibility gate for new Cashfree coin orders. The payment provider code is not changed.
-- It blocks non-User, underage, inactive, or Host accounts before a payment order is created.
create or replace function public.hearttalk_enforce_cashfree_recharge_eligibility()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if lower(coalesce(new.provider, '')) <> 'cashfree' then
    return new;
  end if;

  if not exists (
    select 1
    from public.profiles p
    where p.id = new.user_id
      and lower(coalesce(p.gender, '')) = 'male'
      and p.age >= 18
      and p.account_status = 'active'
      and not exists (
        select 1 from public.hosts h where h.user_id = new.user_id
      )
      and not exists (
        select 1
        from public.host_applications a
        where a.user_id = new.user_id and a.status in ('pending','approved')
      )
  ) then
    raise exception 'Cashfree coin recharge is available only to active adult regular User accounts';
  end if;

  return new;
end;
$function$;

revoke all on function public.hearttalk_enforce_cashfree_recharge_eligibility()
  from public, anon, authenticated;

drop trigger if exists hearttalk_cashfree_recharge_eligibility on public.payment_orders;
create trigger hearttalk_cashfree_recharge_eligibility
before insert on public.payment_orders
for each row
execute function public.hearttalk_enforce_cashfree_recharge_eligibility();

-- Calls now reserve purchased coins only. Login bonus coins remain available for
-- non-cash Store purchases but cannot fund Host cash earnings.
do $ht$
declare
  v_definition text;
  v_old text;
  v_new text;
begin
  v_definition := pg_get_functiondef('public.hearttalk_accept_call(uuid)'::regprocedure);

  v_old := $old$      select coalesce(sum(amount),0)
        into v_balance
      from public.wallet_ledger
      where user_id=v_payer;$old$;
  v_new := $new$      v_balance := public.hearttalk_get_paid_wallet_balance(v_payer);$new$;
  if position(v_old in v_definition) = 0 then
    raise exception 'Could not safely patch hearttalk_accept_call balance query; review current definition';
  end if;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$      insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
      values(v_payer,-v_reserve,'spend','call_reservation:'||target_call_id::text);$old$;
  v_new := $new$      insert into public.wallet_ledger(user_id,amount,entry_type,reference_id,coin_source)
      values(v_payer,-v_reserve,'spend','call_reservation:'||target_call_id::text,'paid');$new$;
  if position(v_old in v_definition) = 0 then
    raise exception 'Could not safely patch hearttalk_accept_call reservation insert; review current definition';
  end if;
  v_definition := replace(v_definition, v_old, v_new);

  execute v_definition;
end;
$ht$;

-- Backward-compatible unreserved calls also settle against paid coins only.
-- Calls that were already reserved before this migration remain grandfathered.
do $ht$
declare
  v_definition text;
  v_old text;
  v_new text;
begin
  v_definition := pg_get_functiondef('public.hearttalk_end_call(uuid,text)'::regprocedure);

  v_old := $old$    select coalesce(sum(amount),0) into v_balance
    from public.wallet_ledger where user_id=v_user;$old$;
  v_new := $new$    v_balance := public.hearttalk_get_paid_wallet_balance(v_user);$new$;
  if position(v_old in v_definition) = 0 then
    raise exception 'Could not safely patch hearttalk_end_call legacy balance query; review current definition';
  end if;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$      insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
      values(v_user,-v_charged_coins,'spend','call_session:'||target_call_id::text);$old$;
  v_new := $new$      insert into public.wallet_ledger(user_id,amount,entry_type,reference_id,coin_source)
      values(v_user,-v_charged_coins,'spend','call_session:'||target_call_id::text,'paid');$new$;
  if position(v_old in v_definition) = 0 then
    raise exception 'Could not safely patch hearttalk_end_call legacy spend; review current definition';
  end if;
  v_definition := replace(v_definition, v_old, v_new);

  execute v_definition;
end;
$ht$;

-- Standard gifts must be funded by purchased coins, not by the free login bonus.
do $ht$
declare
  v_definition text;
  v_old text;
  v_new text;
begin
  v_definition := pg_get_functiondef('public.hearttalk_send_gift(uuid,text,uuid)'::regprocedure);

  v_old := $old$ select coalesce(sum(amount),0) into v_balance
 from public.wallet_ledger where user_id=v_sender;$old$;
  v_new := $new$ v_balance := public.hearttalk_get_paid_wallet_balance(v_sender);$new$;
  if position(v_old in v_definition) = 0 then
    raise exception 'Could not safely patch hearttalk_send_gift balance query; review current definition';
  end if;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$ insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
 values(v_sender,-v_price,'spend','gift:'||pg_catalog.gen_random_uuid()::text);$old$;
  v_new := $new$ insert into public.wallet_ledger(user_id,amount,entry_type,reference_id,coin_source)
 values(v_sender,-v_price,'spend','gift:'||pg_catalog.gen_random_uuid()::text,'paid');$new$;
  if position(v_old in v_definition) = 0 then
    raise exception 'Could not safely patch hearttalk_send_gift spend insert; review current definition';
  end if;
  v_definition := replace(v_definition, v_old, v_new);

  execute v_definition;
end;
$ht$;

-- Live-room gifts follow the same paid-coin-only rule.
do $ht$
declare
  v_definition text;
  v_old text;
  v_new text;
begin
  v_definition := pg_get_functiondef('public.hearttalk_send_live_room_gift(uuid,text,uuid)'::regprocedure);

  v_old := $old$ select coalesce(sum(amount),0) into v_balance
 from public.wallet_ledger where user_id=v_sender;$old$;
  v_new := $new$ v_balance := public.hearttalk_get_paid_wallet_balance(v_sender);$new$;
  if position(v_old in v_definition) = 0 then
    raise exception 'Could not safely patch hearttalk_send_live_room_gift balance query; review current definition';
  end if;
  v_definition := replace(v_definition, v_old, v_new);

  v_old := $old$ insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
 values(v_sender,-v_price,'spend','live_gift:'||p_room_id::text||':'||p_request_id::text);$old$;
  v_new := $new$ insert into public.wallet_ledger(user_id,amount,entry_type,reference_id,coin_source)
 values(v_sender,-v_price,'spend','live_gift:'||p_room_id::text||':'||p_request_id::text,'paid');$new$;
  if position(v_old in v_definition) = 0 then
    raise exception 'Could not safely patch hearttalk_send_live_room_gift spend insert; review current definition';
  end if;
  v_definition := replace(v_definition, v_old, v_new);

  execute v_definition;
end;
$ht$;

commit;

-- Verification after applying on a test database:
-- 1) SELECT entry_type, coin_source, SUM(amount) FROM public.wallet_ledger GROUP BY 1,2;
-- 2) SELECT public.hearttalk_get_paid_wallet_balance() as current_user_paid_coins;
-- 3) Confirm a bonus-only account cannot accept a billable call, send a standard gift,
--    or send a live-room gift, while paid-coin accounts retain the existing rates.
-- 4) Confirm active adult male regular Users can still create Cashfree orders and Host
--    applicants/Hosts cannot. Then perform one real payment reconciliation test.

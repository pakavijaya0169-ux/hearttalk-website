
-- HeartTalk wallet source separation and backend eligibility.
-- This migration does not alter or deploy any Cashfree Edge Function.
ALTER TABLE public.wallet_ledger
  ADD COLUMN IF NOT EXISTS paid_amount integer,
  ADD COLUMN IF NOT EXISTS bonus_amount integer;

-- Gift events may still be delivered using promotional coins, but only the paid portion
-- can be recorded as Host/Platform cash-share coins.
ALTER TABLE public.hearttalk_gift_events
  DROP CONSTRAINT IF EXISTS hearttalk_gift_events_check1;
ALTER TABLE public.hearttalk_gift_events
  ADD CONSTRAINT hearttalk_gift_events_paid_split_check
  CHECK (
    host_share_coins=platform_share_coins
    AND host_share_coins<=coin_price
  );

-- A bonus-funded live-room gift is valid as a virtual gift but earns no cash.
ALTER TABLE public.hearttalk_live_room_gift_events
  DROP CONSTRAINT IF EXISTS hearttalk_live_room_gift_events_host_earned_coins_check,
  DROP CONSTRAINT IF EXISTS hearttalk_live_room_gift_events_host_earned_value_paise_check,
  DROP CONSTRAINT IF EXISTS hearttalk_live_room_gift_event_platform_share_value_paise_check;
ALTER TABLE public.hearttalk_live_room_gift_events
  ADD CONSTRAINT hearttalk_live_room_gift_host_coins_nonnegative
    CHECK (host_earned_coins>=0),
  ADD CONSTRAINT hearttalk_live_room_gift_host_value_nonnegative
    CHECK (host_earned_value_paise>=0),
  ADD CONSTRAINT hearttalk_live_room_gift_platform_value_nonnegative
    CHECK (platform_share_value_paise>=0);

-- Package promotional coins are tracked separately from paid purchase coins.
ALTER TABLE public.wallet_ledger
  DROP CONSTRAINT IF EXISTS wallet_ledger_entry_type_check;
ALTER TABLE public.wallet_ledger
  ADD CONSTRAINT wallet_ledger_entry_type_check
  CHECK (entry_type = ANY (ARRAY[
    'purchase'::text,'spend'::text,'refund'::text,
    'admin_adjustment'::text,'login_bonus'::text,'package_bonus'::text
  ]));

-- Backfill historical ledger rows chronologically so every spend has a funding source.
DO $backfill$
DECLARE
  u record;
  l record;
  v_paid_balance bigint;
  v_bonus_balance bigint;
  v_paid_piece bigint;
  v_bonus_piece bigint;
  v_paid_source bigint;
  v_bonus_source bigint;
  v_base integer;
  v_pack_bonus integer;
  v_source_reference text;
  v_found boolean;
  v_amount bigint;
BEGIN
  FOR u IN SELECT DISTINCT user_id FROM public.wallet_ledger ORDER BY user_id LOOP
    v_paid_balance := 0;
    v_bonus_balance := 0;

    FOR l IN
      SELECT id,amount,entry_type,reference_id
      FROM public.wallet_ledger
      WHERE user_id=u.user_id
      ORDER BY created_at,id
    LOOP
      v_paid_piece := 0;
      v_bonus_piece := 0;
      v_amount := l.amount;

      IF v_amount > 0 THEN
        IF l.entry_type='purchase' AND l.reference_id LIKE 'cashfree:%' THEN
          v_base := NULL;
          v_pack_bonus := NULL;
          SELECT cp.base_coins,cp.bonus_coins
            INTO v_base,v_pack_bonus
          FROM public.payment_orders po
          JOIN public.coin_packages cp ON cp.package_code=po.package_code
          WHERE po.user_id=u.user_id
            AND po.provider='cashfree'
            AND ('cashfree:'||po.provider_payment_id)=l.reference_id
            AND po.coins=l.amount
          LIMIT 1;

          IF FOUND AND coalesce(v_base,0)+coalesce(v_pack_bonus,0)=v_amount THEN
            v_paid_piece := v_base;
            v_bonus_piece := v_pack_bonus;
          ELSE
            v_paid_piece := v_amount;
          END IF;
        ELSIF l.entry_type IN ('login_bonus','package_bonus') THEN
          v_bonus_piece := v_amount;
        ELSIF l.entry_type='refund' THEN
          v_source_reference := NULL;
          IF l.reference_id LIKE 'call_reservation_refund:%' THEN
            v_source_reference := replace(l.reference_id,'call_reservation_refund:','call_reservation:');
          ELSIF l.reference_id LIKE 'call_rounding_refund:%' THEN
            v_source_reference := replace(l.reference_id,'call_rounding_refund:','call_session:');
          END IF;

          IF v_source_reference IS NOT NULL THEN
            SELECT greatest(0,-w.paid_amount),greatest(0,-w.bonus_amount)
              INTO v_paid_source,v_bonus_source
            FROM public.wallet_ledger w
            WHERE w.user_id=u.user_id
              AND w.entry_type='spend'
              AND w.reference_id=v_source_reference
            LIMIT 1;
            v_found := FOUND;
          ELSE
            v_found := false;
          END IF;

          IF v_found THEN
            v_bonus_piece := least(v_amount,v_bonus_source);
            v_paid_piece := v_amount-v_bonus_piece;
            IF v_paid_piece>v_paid_source THEN
              RAISE EXCEPTION 'Refund exceeds original call funding for ledger row %',l.id;
            END IF;
          ELSE
            -- Unknown refunds cannot create cashable Host earnings.
            v_bonus_piece := v_amount;
          END IF;
        ELSIF l.entry_type='purchase' THEN
          v_paid_piece := v_amount;
        ELSE
          -- Unknown/admin credits are promotional, not payment-backed.
          v_bonus_piece := v_amount;
        END IF;

      ELSIF v_amount < 0 THEN
        IF l.entry_type='spend'
           AND (
             l.reference_id LIKE 'call_reservation:%'
             OR l.reference_id LIKE 'call_session:%'
             OR l.reference_id LIKE 'gift:%'
             OR l.reference_id LIKE 'live_gift:%'
           ) THEN
          -- Billable interactions use paid coins first, then promotional coins.
          v_paid_piece := least(v_paid_balance,-v_amount);
          v_bonus_piece := -v_amount-v_paid_piece;
        ELSE
          -- Non-cash features consume promotional coins first.
          v_bonus_piece := least(v_bonus_balance,-v_amount);
          v_paid_piece := -v_amount-v_bonus_piece;
        END IF;

        IF v_paid_piece>v_paid_balance OR v_bonus_piece>v_bonus_balance THEN
          RAISE EXCEPTION 'Historical wallet funding is insufficient for ledger row % (user %)',l.id,u.user_id;
        END IF;
        v_paid_piece := -v_paid_piece;
        v_bonus_piece := -v_bonus_piece;
      END IF;

      UPDATE public.wallet_ledger
      SET paid_amount=v_paid_piece::integer,
          bonus_amount=v_bonus_piece::integer
      WHERE id=l.id;

      v_paid_balance := v_paid_balance+v_paid_piece;
      v_bonus_balance := v_bonus_balance+v_bonus_piece;
    END LOOP;
  END LOOP;
END;
$backfill$;

ALTER TABLE public.wallet_ledger
  ALTER COLUMN paid_amount SET NOT NULL,
  ALTER COLUMN bonus_amount SET NOT NULL;

ALTER TABLE public.wallet_ledger
  ADD CONSTRAINT wallet_ledger_source_split_check
  CHECK (paid_amount+bonus_amount=amount);

CREATE OR REPLACE FUNCTION public.hearttalk_wallet_source_split_before_write()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_paid_balance bigint;
  v_bonus_balance bigint;
  v_paid_piece bigint;
  v_bonus_piece bigint;
  v_source_paid bigint;
  v_source_bonus bigint;
  v_source_reference text;
  v_amount bigint;
BEGIN
  IF NEW.amount IS NULL OR NEW.user_id IS NULL THEN
    RAISE EXCEPTION 'Wallet ledger amount and user are required';
  END IF;

  -- Serialize ledger mutations per member.
  PERFORM 1 FROM auth.users WHERE id=NEW.user_id FOR UPDATE;

  IF NEW.paid_amount IS NOT NULL OR NEW.bonus_amount IS NOT NULL THEN
    NEW.paid_amount := coalesce(NEW.paid_amount,0);
    NEW.bonus_amount := coalesce(NEW.bonus_amount,0);
    IF NEW.paid_amount+NEW.bonus_amount<>NEW.amount THEN
      RAISE EXCEPTION 'Paid and bonus wallet splits must equal the ledger amount';
    END IF;
    RETURN NEW;
  END IF;

  v_amount := NEW.amount;
  NEW.paid_amount := 0;
  NEW.bonus_amount := 0;

  IF NEW.entry_type='refund' AND v_amount>0 THEN
    v_source_reference := NULL;
    IF NEW.reference_id LIKE 'call_reservation_refund:%' THEN
      v_source_reference := replace(NEW.reference_id,'call_reservation_refund:','call_reservation:');
    ELSIF NEW.reference_id LIKE 'call_rounding_refund:%' THEN
      v_source_reference := replace(NEW.reference_id,'call_rounding_refund:','call_session:');
    END IF;

    IF v_source_reference IS NOT NULL THEN
      SELECT greatest(0,-w.paid_amount),greatest(0,-w.bonus_amount)
        INTO v_source_paid,v_source_bonus
      FROM public.wallet_ledger w
      WHERE w.user_id=NEW.user_id AND w.entry_type='spend'
        AND w.reference_id=v_source_reference
      LIMIT 1;
      IF FOUND THEN
        v_bonus_piece := least(v_amount,v_source_bonus);
        v_paid_piece := v_amount-v_bonus_piece;
        IF v_paid_piece>v_source_paid THEN
          RAISE EXCEPTION 'Refund exceeds original call funding';
        END IF;
        NEW.bonus_amount := v_bonus_piece;
        NEW.paid_amount := v_paid_piece;
        RETURN NEW;
      END IF;
    END IF;

    NEW.bonus_amount := v_amount;
    RETURN NEW;
  END IF;


  IF v_amount=0 THEN
    RETURN NEW;
  ELSIF v_amount>0 THEN
    IF NEW.entry_type='purchase' THEN
      NEW.paid_amount := v_amount;
    ELSE
      -- Login, package and admin promotional credits do not create Host cash value.
      NEW.bonus_amount := v_amount;
    END IF;
    RETURN NEW;
  END IF;


  IF NEW.entry_type='spend' THEN
    SELECT coalesce(sum(paid_amount),0),coalesce(sum(bonus_amount),0)
      INTO v_paid_balance,v_bonus_balance
    FROM public.wallet_ledger
    WHERE user_id=NEW.user_id;

    IF NEW.reference_id LIKE 'call_reservation:%'
       OR NEW.reference_id LIKE 'call_session:%'
       OR NEW.reference_id LIKE 'gift:%'
       OR NEW.reference_id LIKE 'live_gift:%' THEN
      v_paid_piece := least(v_paid_balance,-v_amount);
      v_bonus_piece := -v_amount-v_paid_piece;
    ELSE
      v_bonus_piece := least(v_bonus_balance,-v_amount);
      v_paid_piece := -v_amount-v_bonus_piece;
    END IF;

    IF v_paid_piece>v_paid_balance OR v_bonus_piece>v_bonus_balance THEN
      RAISE EXCEPTION 'Insufficient wallet balance by source. Paid %, bonus %, requested %',
        v_paid_balance,v_bonus_balance,-v_amount;
    END IF;

    NEW.paid_amount := -v_paid_piece;
    NEW.bonus_amount := -v_bonus_piece;
    RETURN NEW;
  END IF;

  -- Unknown negative adjustments are taken from promotional coins first.
  SELECT coalesce(sum(paid_amount),0),coalesce(sum(bonus_amount),0)
    INTO v_paid_balance,v_bonus_balance
  FROM public.wallet_ledger
  WHERE user_id=NEW.user_id;
  v_bonus_piece := least(v_bonus_balance,-v_amount);
  v_paid_piece := -v_amount-v_bonus_piece;
  IF v_paid_piece>v_paid_balance OR v_bonus_piece>v_bonus_balance THEN
    RAISE EXCEPTION 'Insufficient wallet balance for adjustment';
  END IF;
  NEW.paid_amount := -v_paid_piece;
  NEW.bonus_amount := -v_bonus_piece;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS hearttalk_wallet_source_split_before_write ON public.wallet_ledger;
CREATE TRIGGER hearttalk_wallet_source_split_before_write
BEFORE INSERT ON public.wallet_ledger
FOR EACH ROW EXECUTE FUNCTION public.hearttalk_wallet_source_split_before_write();

CREATE OR REPLACE FUNCTION public.hearttalk_wallet_funding_balances(p_user_id uuid)
RETURNS TABLE(paid_balance bigint,bonus_balance bigint,total_balance bigint)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT coalesce(sum(w.paid_amount),0)::bigint,
         coalesce(sum(w.bonus_amount),0)::bigint,
         coalesce(sum(w.amount),0)::bigint
  FROM public.wallet_ledger w
  WHERE w.user_id=p_user_id;
$function$;

REVOKE ALL ON FUNCTION public.hearttalk_wallet_funding_balances(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.hearttalk_wallet_source_split_before_write() FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.hearttalk_is_eligible_regular_user(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT EXISTS(
    SELECT 1
    FROM public.profiles p
    WHERE p.id=p_user_id
      AND p.age BETWEEN 18 AND 100
      AND p.account_status='active'
      AND NOT EXISTS(SELECT 1 FROM public.hosts h WHERE h.user_id=p_user_id)
      AND NOT EXISTS(
        SELECT 1 FROM public.hearttalk_user_roles r
        WHERE r.user_id=p_user_id AND lower(r.role)='host'
      )
  );
$function$;

REVOKE ALL ON FUNCTION public.hearttalk_is_eligible_regular_user(uuid) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.hearttalk_claim_login_bonus()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_user uuid:=auth.uid();
  v_inserted integer;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;

  IF NOT public.hearttalk_is_eligible_regular_user(v_user) THEN
    RETURN jsonb_build_object(
      'success',false,'credited',false,'bonus_coins',0,
      'message','Login bonus is available only to active adult regular Users'
    );
  END IF;

  INSERT INTO public.wallet_ledger(user_id,amount,entry_type,reference_id)
  VALUES(v_user,10,'login_bonus','welcome_bonus_10')
  ON CONFLICT(user_id) WHERE entry_type='login_bonus' DO NOTHING;

  GET DIAGNOSTICS v_inserted=ROW_COUNT;

  RETURN jsonb_build_object(
    'success',true,
    'credited',(v_inserted=1),
    'bonus_coins',CASE WHEN v_inserted=1 THEN 10 ELSE 0 END,
    'message',CASE WHEN v_inserted=1 THEN '10 coins credited' ELSE 'Login bonus already claimed' END
  );
END;
$function$;

ALTER TABLE public.payment_orders
  ADD COLUMN IF NOT EXISTS base_coins_snapshot integer,
  ADD COLUMN IF NOT EXISTS bonus_coins_snapshot integer,
  ADD COLUMN IF NOT EXISTS eligibility_verified boolean NOT NULL DEFAULT false;

UPDATE public.payment_orders po
SET base_coins_snapshot=CASE
      WHEN coalesce(cp.base_coins,po.coins)+coalesce(cp.bonus_coins,0)=po.coins
        THEN coalesce(cp.base_coins,po.coins)
      ELSE po.coins END,
    bonus_coins_snapshot=CASE
      WHEN coalesce(cp.base_coins,po.coins)+coalesce(cp.bonus_coins,0)=po.coins
        THEN coalesce(cp.bonus_coins,0)
      ELSE 0 END,
    eligibility_verified=CASE
      WHEN po.status='paid' THEN true
      ELSE public.hearttalk_is_eligible_regular_user(po.user_id)
    END
FROM public.coin_packages cp
WHERE cp.package_code=po.package_code;

UPDATE public.payment_orders po
SET base_coins_snapshot=po.coins,
    bonus_coins_snapshot=0,
    eligibility_verified=CASE
      WHEN po.status='paid' THEN true
      ELSE public.hearttalk_is_eligible_regular_user(po.user_id)
    END
WHERE po.base_coins_snapshot IS NULL;

CREATE OR REPLACE FUNCTION public.hearttalk_enforce_cashfree_order_eligibility()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_package public.coin_packages%rowtype;
BEGIN
  IF NEW.provider='cashfree' AND TG_OP='INSERT' THEN
    IF NOT public.hearttalk_is_eligible_regular_user(NEW.user_id) THEN
      RAISE EXCEPTION 'Cashfree coin recharge is available only to active adult regular Users';
    END IF;

    SELECT * INTO v_package
    FROM public.coin_packages
    WHERE package_code=NEW.package_code AND active=true;

    IF NOT FOUND THEN RAISE EXCEPTION 'Coin package is not active'; END IF;
    IF NEW.coins<>v_package.coins
       OR NEW.amount_paise<>v_package.amount_paise
       OR NEW.currency<>'INR'
       OR coalesce(v_package.base_coins,0)+coalesce(v_package.bonus_coins,0)<>v_package.coins THEN
      RAISE EXCEPTION 'Coin package details do not match the active server catalogue';
    END IF;

    NEW.base_coins_snapshot:=v_package.base_coins;
    NEW.bonus_coins_snapshot:=v_package.bonus_coins;
    NEW.eligibility_verified:=true;
  ELSIF NEW.provider='cashfree' AND TG_OP='UPDATE'
      AND NEW.status='paid' AND OLD.status<>'paid' THEN
    IF NOT NEW.eligibility_verified
       OR NOT public.hearttalk_is_eligible_regular_user(NEW.user_id) THEN
      RAISE EXCEPTION 'Cashfree order cannot be credited to an ineligible account';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS hearttalk_enforce_cashfree_order_eligibility ON public.payment_orders;
CREATE TRIGGER hearttalk_enforce_cashfree_order_eligibility
BEFORE INSERT OR UPDATE OF status ON public.payment_orders
FOR EACH ROW EXECUTE FUNCTION public.hearttalk_enforce_cashfree_order_eligibility();

CREATE OR REPLACE FUNCTION public.credit_verified_cashfree_coin_purchase(
  p_provider_order_id text,
  p_provider_payment_id text,
  p_amount_paise bigint,
  p_currency text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_order public.payment_orders%rowtype;
  v_base integer;
  v_bonus integer;
BEGIN
  IF p_provider_order_id IS NULL OR p_provider_payment_id IS NULL
     OR p_amount_paise IS NULL OR p_currency IS NULL THEN
    RAISE EXCEPTION 'Payment verification details are incomplete';
  END IF;

  SELECT * INTO v_order
  FROM public.payment_orders
  WHERE provider_order_id=p_provider_order_id
    AND provider='cashfree'
  FOR UPDATE;

  IF NOT FOUND THEN RAISE EXCEPTION 'Cashfree payment order not found'; END IF;

  IF v_order.status='paid'
     AND v_order.provider_payment_id=p_provider_payment_id THEN
    RETURN jsonb_build_object('status','already_credited','coins',v_order.coins);
  END IF;

  IF v_order.status<>'created' THEN RAISE EXCEPTION 'Payment order is not payable'; END IF;
  IF NOT coalesce(v_order.eligibility_verified,false)
     OR NOT public.hearttalk_is_eligible_regular_user(v_order.user_id) THEN
    RAISE EXCEPTION 'Cashfree recharge is restricted to active adult regular Users';
  END IF;
  IF v_order.amount_paise<>p_amount_paise OR v_order.currency<>p_currency THEN
    RAISE EXCEPTION 'Payment amount or currency mismatch';
  END IF;

  v_base:=coalesce(v_order.base_coins_snapshot,v_order.coins);
  v_bonus:=coalesce(v_order.bonus_coins_snapshot,0);
  IF v_base<0 OR v_bonus<0 OR v_base+v_bonus<>v_order.coins THEN
    RAISE EXCEPTION 'Cashfree coin split does not match the verified order';
  END IF;

  INSERT INTO public.payment_transactions(
    user_id,provider,provider_transaction_id,amount_paise,currency,status
  ) VALUES(
    v_order.user_id,'cashfree',p_provider_payment_id,p_amount_paise,p_currency,'succeeded'
  );

  IF v_base>0 THEN
    INSERT INTO public.wallet_ledger(user_id,amount,entry_type,reference_id)
    VALUES(v_order.user_id,v_base,'purchase','cashfree:'||p_provider_payment_id);
  END IF;

  IF v_bonus>0 THEN
    INSERT INTO public.wallet_ledger(user_id,amount,entry_type,reference_id)
    VALUES(v_order.user_id,v_bonus,'package_bonus','cashfree_bonus:'||p_provider_payment_id);
  END IF;

  UPDATE public.payment_orders
  SET status='paid',provider_payment_id=p_provider_payment_id,paid_at=now()
  WHERE id=v_order.id;

  RETURN jsonb_build_object('status','credited','coins',v_order.coins);
END;
$function$;

REVOKE ALL ON FUNCTION public.credit_verified_cashfree_coin_purchase(text,text,bigint,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.credit_verified_cashfree_coin_purchase(text,text,bigint,text) TO service_role;



-- Gift cash earnings use only the payment-backed portion of the gift.
CREATE OR REPLACE FUNCTION public.hearttalk_send_gift(target_host_id uuid, selected_gift_code text, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_sender uuid:=auth.uid();
 v_price integer;
 v_title text;
 v_emoji text;
 v_host_share integer;
 v_platform_share integer;
 v_host_share_paise bigint;
 v_platform_share_paise bigint;
 v_event uuid;
 v_balance bigint;
 v_result jsonb;
 v_sender_name text;
 v_spend_reference text;
 v_paid_spent integer:=0;
begin
 if v_sender is null then raise exception 'Authentication required'; end if;
 if not exists(
  select 1 from public.profiles p
  where p.id=v_sender and p.gender='male' and p.account_status='active' and p.age>=18
    and not exists(select 1 from public.hosts h where h.user_id=v_sender)
    and not exists(select 1 from public.hearttalk_user_roles r where r.user_id=v_sender and lower(r.role)='host')
 ) then raise exception 'Only active male Users can send gifts'; end if;
 if p_request_id is null then raise exception 'Gift request ID is required'; end if;
 if target_host_id is null or target_host_id=v_sender then raise exception 'Choose another member'; end if;

 perform 1 from auth.users where id in (v_sender,target_host_id) order by id for update;

 select result into v_result
 from public.hearttalk_gift_requests
 where sender_id=v_sender and request_id=p_request_id;
 if v_result is not null then return v_result; end if;

 if exists(
  select 1 from public.blocked_users b
  where (b.blocker_id=v_sender and b.blocked_user_id=target_host_id)
     or (b.blocker_id=target_host_id and b.blocked_user_id=v_sender)
 ) then
  raise exception 'You cannot send a gift because this conversation is blocked';
 end if;

 if not exists(
  select 1 from public.hosts h
  join public.host_applications a on a.user_id=h.user_id and a.status='approved'
  join public.profiles p on p.id=h.user_id
   and p.gender='female' and p.age>=18 and p.account_status='active'
  join public.profile_review_queue q on q.profile_id=h.user_id and q.status='approved'
  join public.host_kyc_documents d on d.user_id=h.user_id
   and d.document_type='video_selfie' and d.status='approved'
  where h.user_id=target_host_id and h.host_status='active'
 ) then
  raise exception 'Host is not approved';
 end if;

 select coin_price,title,emoji into v_price,v_title,v_emoji
 from public.hearttalk_gift_catalog
 where gift_code=selected_gift_code and active=true;

 if v_price is null or v_price<1 then raise exception 'Gift is unavailable'; end if;

 select coalesce(sum(amount),0) into v_balance
 from public.wallet_ledger where user_id=v_sender;
 if v_balance<v_price then raise exception 'Not enough coins'; end if;

 -- Gift coins may be paid or promotional. Only the paid portion generates cash earnings.
 v_spend_reference:='gift:'||pg_catalog.gen_random_uuid()::text;
 insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
 values(v_sender,-v_price,'spend',v_spend_reference);
 select greatest(0,-paid_amount)::integer into v_paid_spent
 from public.wallet_ledger
 where user_id=v_sender and entry_type='spend' and reference_id=v_spend_reference;
 v_host_share:=coalesce(v_paid_spent,0);
 v_platform_share:=v_host_share;
 v_host_share_paise:=v_host_share::bigint*50;
 v_platform_share_paise:=v_platform_share::bigint*50;

 insert into public.hearttalk_gift_events(
  sender_id,host_id,gift_code,coin_price,
  host_share_coins,platform_share_coins,host_share_paise,platform_share_paise
 )
 values(
  v_sender,target_host_id,selected_gift_code,v_price,
  v_host_share,v_platform_share,v_host_share_paise,v_platform_share_paise
 )
 returning id into v_event;

 if v_host_share>0 then
  insert into public.hearttalk_host_earnings(host_id,gift_event_id,earned_coins)
  values(target_host_id,v_event,v_host_share);

  insert into public.hearttalk_host_cash_ledger(
   host_id,amount_paise,entry_type,reference_id,source_reference,note,created_by
  )
  values(
   target_host_id,v_host_share_paise,'earning_credit',v_event,
   'gift:'||v_event::text,'Paid-coin gift rewards at ₹0.50 per eligible Host Reward Coin',null
  )
  on conflict(host_id,source_reference) do nothing;
 end if;

 select coalesce(nullif(trim(p.display_name),''),nullif(trim(p.username),''),'A HeartTalk member')
 into v_sender_name from public.profiles p where p.id=v_sender;
 if v_sender_name is null then v_sender_name:='A HeartTalk member'; end if;

 insert into public.messages(sender_id,receiver_id,message)
 values(
  v_sender,target_host_id,
  '[[GIFT]]'||jsonb_build_object(
   'gift_event_id',v_event,'gift_code',selected_gift_code,
   'title',v_title,'emoji',v_emoji,'coin_price',v_price,
   'host_earned_coins',v_host_share,
   'host_earned_value_paise',v_host_share_paise,
   'platform_share_coins',v_platform_share,
   'platform_share_value_paise',v_platform_share_paise
  )::text
 );

 insert into public.notifications(user_id,kind,title,body,data)
 values(
  target_host_id,'gift_received','You received a gift!',
  v_sender_name||' sent you '||coalesce(v_emoji,'🎁')||' '||v_title||'.',
  jsonb_build_object(
   'gift_event_id',v_event,'sender_id',v_sender,'sender_name',v_sender_name,
   'gift_code',selected_gift_code,'gift_title',v_title,'gift_emoji',v_emoji,
   'coin_price',v_price,'host_earned_coins',v_host_share,
   'host_earned_value_paise',v_host_share_paise,
   'platform_share_coins',v_platform_share,
   'platform_share_value_paise',v_platform_share_paise,
   'conversation_user_id',v_sender
  )
 );

 v_result:=jsonb_build_object(
  'gift_event_id',v_event,'gift_code',selected_gift_code,
  'gift_title',v_title,'gift_emoji',v_emoji,'coin_price',v_price,
  'host_earned_coins',v_host_share,'host_earned_value_paise',v_host_share_paise,
  'platform_share_coins',v_platform_share,
  'platform_share_value_paise',v_platform_share_paise,
  'status','delivered'
 );

 insert into public.hearttalk_gift_requests(sender_id,request_id,result)
 values(v_sender,p_request_id,v_result);

 return v_result;
end;
$function$;

-- Live-room gift cash earnings use only the payment-backed portion.
CREATE OR REPLACE FUNCTION public.hearttalk_send_live_room_gift(p_room_id uuid, p_gift_code text, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_sender uuid:=auth.uid();
 v_host uuid;
 v_price integer;
 v_title text;
 v_emoji text;
 v_balance bigint;
 v_event uuid;
 v_live_event uuid;
 v_sender_name text;
 v_result jsonb;
 v_host_share integer;
 v_cash_paise bigint;
 v_paid_spent integer:=0;
 v_spend_reference text;
begin
 if v_sender is null then raise exception 'Authentication required'; end if;
 if not exists(
  select 1 from public.profiles p
  where p.id=v_sender and p.gender='male' and p.account_status='active' and p.age>=18
    and not exists(select 1 from public.hosts h where h.user_id=v_sender)
    and not exists(select 1 from public.hearttalk_user_roles r where r.user_id=v_sender and lower(r.role)='host')
 ) then raise exception 'Only active male Users can send gifts'; end if;
 if p_room_id is null or p_gift_code is null or p_request_id is null then
  raise exception 'Live room, gift and request ID are required';
 end if;

 perform 1 from auth.users where id=v_sender for update;

 select result into v_result
 from public.hearttalk_gift_requests
 where sender_id=v_sender and request_id=p_request_id;
 if v_result is not null then return v_result; end if;

 select r.host_id into v_host
 from public.live_rooms r
 where r.id=p_room_id and r.status='live'
 for update;
 if v_host is null then raise exception 'This live room is no longer active'; end if;
 if v_host=v_sender then raise exception 'Hosts cannot send gifts to themselves'; end if;

 if not exists(
  select 1 from public.live_room_members m
  where m.room_id=p_room_id and m.user_id=v_sender and m.left_at is null
 ) then raise exception 'Join the live room before sending a gift'; end if;

 if not exists(
  select 1 from public.hosts h
  join public.host_applications a on a.user_id=h.user_id and a.status='approved'
  join public.profiles p on p.id=h.user_id
   and p.gender='female' and p.age>=18 and p.account_status='active'
  join public.profile_review_queue q on q.profile_id=h.user_id and q.status='approved'
  join public.host_kyc_documents d on d.user_id=h.user_id
   and d.status='approved' and d.document_type in ('selfie','video_selfie')
  where h.user_id=v_host and h.host_status='active'
 ) then raise exception 'Live Host verification is not active'; end if;

 if exists(
  select 1 from public.blocked_users b
  where (b.blocker_id=v_sender and b.blocked_user_id=v_host)
     or (b.blocker_id=v_host and b.blocked_user_id=v_sender)
 ) then raise exception 'You cannot gift this Host because the member relationship is blocked'; end if;

 select c.coin_price,c.title,c.emoji
 into v_price,v_title,v_emoji
 from public.hearttalk_gift_catalog c
 where c.gift_code=p_gift_code and c.active=true;
 if v_price is null or v_price<1 then raise exception 'Gift is unavailable'; end if;

 select coalesce(sum(amount),0) into v_balance
 from public.wallet_ledger where user_id=v_sender;
 if v_balance<v_price then raise exception 'Not enough coins'; end if;

 v_spend_reference:='live_gift:'||p_room_id::text||':'||p_request_id::text;
 insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
 values(v_sender,-v_price,'spend',v_spend_reference);
 select greatest(0,-paid_amount)::integer into v_paid_spent
 from public.wallet_ledger
 where user_id=v_sender and entry_type='spend' and reference_id=v_spend_reference;
 v_host_share:=coalesce(v_paid_spent,0);
 v_cash_paise:=v_host_share::bigint*50;

 insert into public.hearttalk_gift_events(
  sender_id,host_id,gift_code,coin_price,
  host_share_coins,platform_share_coins,host_share_paise,platform_share_paise
 )
 values(
  v_sender,v_host,p_gift_code,v_price,
  v_host_share,v_host_share,v_cash_paise,v_cash_paise
 )
 returning id into v_event;

 if v_host_share>0 then
  insert into public.hearttalk_host_earnings(host_id,gift_event_id,earned_coins)
  values(v_host,v_event,v_host_share);

  insert into public.hearttalk_host_cash_ledger(
   host_id,amount_paise,entry_type,reference_id,source_reference,note,created_by
  )
  values(
   v_host,v_cash_paise,'earning_credit',v_event,'gift:'||v_event::text,
   'Paid-coin live gift rewards at ₹0.50 per eligible Host Reward Coin',null
  )
  on conflict(host_id,source_reference) do nothing;
 end if;

 select coalesce(nullif(trim(p.display_name),''),nullif(trim(p.username),''),'A HeartTalk member')
 into v_sender_name
 from public.profiles p where p.id=v_sender;
 if v_sender_name is null then v_sender_name:='A HeartTalk member'; end if;

 insert into public.hearttalk_live_room_gift_events(
  room_id,gift_event_id,request_id,sender_id,host_id,sender_name,
  gift_code,gift_title,emoji,coin_price,host_earned_coins,
  host_earned_value_paise,platform_share_value_paise
 )
 values(
  p_room_id,v_event,p_request_id,v_sender,v_host,v_sender_name,
  p_gift_code,v_title,v_emoji,v_price,v_host_share,
  v_cash_paise,v_cash_paise
 )
 returning id into v_live_event;

 insert into public.notifications(user_id,kind,title,body,data)
 values(
  v_host,'gift_received','You received a live gift!',
  v_sender_name||' sent you '||coalesce(v_emoji,'🎁')||' '||v_title||' in your live room.',
  jsonb_build_object(
   'gift_event_id',v_event,'live_gift_event_id',v_live_event,
   'room_id',p_room_id,'sender_id',v_sender,'sender_name',v_sender_name,
   'gift_code',p_gift_code,'gift_title',v_title,'gift_emoji',v_emoji,
   'coin_price',v_price,'host_earned_coins',v_host_share,
   'host_earned_value_paise',v_cash_paise,
   'platform_share_value_paise',v_cash_paise
  )
 );

 v_result:=jsonb_build_object(
  'request_id',p_request_id,'gift_event_id',v_event,
  'emoji',v_emoji,'gift_title',v_title,
  'coin_price',v_price,
  'host_earned_coins',v_host_share,
  'host_earned_value_paise',v_cash_paise,
  'platform_share_value_paise',v_cash_paise,
  'status','delivered'
 );

 insert into public.hearttalk_gift_requests(sender_id,request_id,result)
 values(v_sender,p_request_id,v_result);

 return v_result;
end;
$function$;

-- Call Host earnings are the paid portion; promotional coins remain spendable but are non-cash.
CREATE OR REPLACE FUNCTION public.hearttalk_end_call(target_call_id uuid, final_status text DEFAULT 'ended'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid:=auth.uid();
  v_call public.call_sessions%rowtype;
  v_host uuid;
  v_user uuid;
  v_seconds integer;
  v_completed_minutes integer;
  v_rate integer;
  v_required_coins integer;
  v_charged_coins integer;
  v_host_share integer;
  v_platform_share integer;
  v_balance bigint;
  v_refund_coins integer:=0;
  v_billing_status text;
  v_end_time timestamptz;
  v_paid_charged integer:=0;
  v_reserved_paid bigint:=0;
  v_refunded_paid bigint:=0;
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if final_status not in ('rejected','ended','cancelled','busy') then
    raise exception 'Invalid final call status';
  end if;

  select * into v_call
  from public.call_sessions
  where id=target_call_id
    and (caller_id=v_actor or callee_id=v_actor)
  for update;

  if not found then raise exception 'Call not found'; end if;

  if v_call.status not in ('ringing','accepted') then
    return jsonb_build_object(
      'updated',false,'status',v_call.status,
      'charged_coins',v_call.charged_coins,
      'host_earned_coins',v_call.host_earned_coins,
      'billing_status',v_call.billing_status
    );
  end if;

  v_end_time:=coalesce(v_call.ended_at,now());

  update public.call_sessions
  set status=final_status,ended_at=v_end_time
  where id=target_call_id and status in ('ringing','accepted');

  if v_call.status<>'accepted' or v_call.started_at is null then
    return jsonb_build_object(
      'updated',true,'status',final_status,'charged_coins',0,
      'host_earned_coins',0,'billing_status','not_billable'
    );
  end if;

  v_seconds:=greatest(0,floor(extract(epoch from(v_end_time-v_call.started_at)))::integer);
  v_completed_minutes:=floor(v_seconds/60.0)::integer;
  v_rate:=case when v_call.call_type='voice' then 1 else 2 end;
  v_required_coins:=v_completed_minutes*v_rate;

  if v_call.reserved_coins>0 then
    v_user:=v_call.billed_user_id;
    v_host:=v_call.billed_host_id;
    if v_user is null or v_host is null then
      raise exception 'Call reservation is missing its payer or Host';
    end if;

    v_charged_coins:=least(v_required_coins,v_call.reserved_coins);
    v_refund_coins:=v_call.reserved_coins-v_charged_coins;
    v_billing_status:=case
      when v_required_coins>v_call.reserved_coins then 'reserved_limit_reached'
      when v_charged_coins=0 then 'no_charge'
      else 'charged'
    end;

    if v_refund_coins>0
       and not exists(
         select 1 from public.wallet_ledger
         where reference_id='call_reservation_refund:'||target_call_id::text
           and entry_type='refund'
       ) then
      insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
      values(v_user,v_refund_coins,'refund','call_reservation_refund:'||target_call_id::text);
    end if;

    select coalesce(-r.paid_amount,0),coalesce(f.paid_amount,0)
      into v_reserved_paid,v_refunded_paid
    from public.wallet_ledger r
    left join public.wallet_ledger f
      on f.user_id=r.user_id
     and f.entry_type='refund'
     and f.reference_id='call_reservation_refund:'||target_call_id::text
    where r.user_id=v_user
      and r.entry_type='spend'
      and r.reference_id='call_reservation:'||target_call_id::text;
    v_paid_charged:=greatest(0,(v_reserved_paid-v_refunded_paid)::integer);
    v_host_share:=v_paid_charged;
    v_platform_share:=v_paid_charged;
  else
    -- Backward-compatible settlement for calls created before reservation was added.
    select h.user_id into v_host
    from public.hosts h
    join public.host_applications a on a.user_id=h.user_id and a.status='approved'
    join public.host_kyc_documents d
      on d.user_id=h.user_id
     and d.document_type='video_selfie'
     and d.status='approved'
    where h.host_status='active'
      and h.user_id in (v_call.caller_id,v_call.callee_id)
    limit 1;

    if v_host is null then
      update public.call_sessions set billing_status='not_billable' where id=target_call_id;
      return jsonb_build_object('updated',true,'status','ended','charged_coins',0,'billing_status','not_billable');
    end if;

    v_user:=case when v_call.caller_id=v_host then v_call.callee_id else v_call.caller_id end;

    if not exists(
      select 1 from public.profiles p
      where p.id=v_user and lower(coalesce(p.gender,''))='male'
    ) then
      update public.call_sessions set billing_status='not_billable' where id=target_call_id;
      return jsonb_build_object('updated',true,'status','ended','charged_coins',0,'billing_status','not_billable');
    end if;

    perform 1 from auth.users where id=v_user for update;
    select coalesce(sum(amount),0) into v_balance
    from public.wallet_ledger where user_id=v_user;

    if v_balance<v_required_coins then
      update public.call_sessions
      set billed_user_id=v_user,billed_host_id=v_host,billed_seconds=v_seconds,
          charged_coins=0,host_earned_coins=0,platform_earned_coins=0,
          billing_status='insufficient_coins'
      where id=target_call_id;

      return jsonb_build_object(
        'updated',true,'status','ended','billed_seconds',v_seconds,
        'completed_minutes',v_completed_minutes,'required_coins',v_required_coins,
        'charged_coins',0,'billing_status','insufficient_coins'
      );
    end if;

    v_charged_coins:=v_required_coins;
    v_billing_status:=case when v_charged_coins=0 then 'no_charge' else 'charged' end;

    if v_charged_coins>0 then
      insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
      values(v_user,-v_charged_coins,'spend','call_session:'||target_call_id::text);
      select greatest(0,-paid_amount)::integer into v_paid_charged
      from public.wallet_ledger
      where user_id=v_user and entry_type='spend'
        and reference_id='call_session:'||target_call_id::text;
    else
      v_paid_charged:=0;
    end if;
    v_host_share:=coalesce(v_paid_charged,0);
    v_platform_share:=v_host_share;
  end if;

  update public.call_sessions
  set billed_user_id=v_user,billed_host_id=v_host,billed_seconds=v_seconds,
      charged_coins=v_charged_coins,host_earned_coins=v_host_share,
      platform_earned_coins=v_platform_share,billing_status=v_billing_status
  where id=target_call_id;

  if v_charged_coins>0 then
    insert into public.hearttalk_call_session_earnings(
      call_id,host_id,user_id,call_type,billed_seconds,charged_coins,earned_coins
    )
    values(
      target_call_id,v_host,v_user,v_call.call_type,v_seconds,v_charged_coins,v_host_share
    )
    on conflict(call_id) do nothing;
  end if;

  return jsonb_build_object(
    'updated',true,'status','ended','billed_seconds',v_seconds,
    'completed_minutes',v_completed_minutes,'required_coins',v_required_coins,
    'reserved_coins',v_call.reserved_coins,'refunded_coins',v_refund_coins,
    'charged_coins',v_charged_coins,'host_earned_coins',v_host_share,
    'platform_earned_coins',v_platform_share,
    'host_earned_value_paise',v_host_share::bigint*50,
    'platform_earned_value_paise',v_platform_share::bigint*50,
    'billing_status',v_billing_status
  );
end;
$function$;

-- Host earnings summary nets financial reversals while preserving original ledger rows.
CREATE OR REPLACE FUNCTION public.hearttalk_get_host_earnings()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 v_user uuid:=auth.uid();
 v_total bigint;
 v_count bigint;
 v_gift_count bigint;
 v_recent jsonb;
 v_available_paise bigint;
 v_reversed_gift_coins bigint:=0;
 v_reversed_call_coins bigint:=0;
begin
 if v_user is null then raise exception 'Authentication required'; end if;

 -- Chat is free and does not create new earnings. Count only gift and call rewards.
 select
  coalesce((select sum(earned_coins) from public.hearttalk_host_earnings where host_id=v_user),0)
  +coalesce((select sum(earned_coins) from public.hearttalk_call_session_earnings where host_id=v_user),0),
  (select count(*) from public.hearttalk_host_earnings where host_id=v_user)
  +(select count(*) from public.hearttalk_call_session_earnings where host_id=v_user),
  (select count(*) from public.hearttalk_host_earnings where host_id=v_user)
 into v_total,v_count,v_gift_count;

 select coalesce(sum(amount_paise),0) into v_available_paise
 from public.hearttalk_host_cash_ledger where host_id=v_user;

 select coalesce(sum(abs(amount_paise)),0)/50 into v_reversed_gift_coins
 from public.hearttalk_host_cash_ledger
 where host_id=v_user and entry_type='admin_adjustment'
   and source_reference like 'eligibility_reversal:gift:%';

 select coalesce(sum(abs(amount_paise)),0)/50 into v_reversed_call_coins
 from public.hearttalk_host_cash_ledger
 where host_id=v_user and entry_type='admin_adjustment'
   and source_reference like 'eligibility_reversal:call:%';

 v_total:=greatest(0,v_total-v_reversed_gift_coins-v_reversed_call_coins);

 select coalesce(jsonb_agg(item order by sort_at desc),'[]'::jsonb)
 into v_recent
 from (
  select item,sort_at
  from (
   select jsonb_build_object(
    'gift_event_id',e.gift_event_id,'earned_coins',e.earned_coins,
    'created_at',e.created_at,'gift_title',c.title,'emoji',c.emoji,
    'earned_value_paise',e.earned_coins::bigint*50
   ) item,e.created_at sort_at
   from public.hearttalk_host_earnings e
   join public.hearttalk_gift_events g on g.id=e.gift_event_id
   join public.hearttalk_gift_catalog c on c.gift_code=g.gift_code
   where e.host_id=v_user

   union all

   select jsonb_build_object(
    'gift_event_id',null,'call_id',e.call_id,'earned_coins',e.earned_coins,
    'created_at',e.created_at,
    'gift_title',case when e.call_type='voice' then 'Voice call earnings' else 'Video call earnings' end,
    'emoji','📞','earned_value_paise',e.earned_coins::bigint*50
   ) item,e.created_at sort_at
   from public.hearttalk_call_session_earnings e where e.host_id=v_user

   union all

   select jsonb_build_object(
    'gift_event_id',null,'call_id',null,
    'earned_coins',-(abs(l.amount_paise)/50)::integer,
    'created_at',l.created_at,'gift_title','Historical earning reversal',
    'emoji','↩️','earned_value_paise',l.amount_paise,'note',l.note
   ) item,l.created_at sort_at
   from public.hearttalk_host_cash_ledger l
   where l.host_id=v_user and l.entry_type='admin_adjustment'
     and l.source_reference like 'eligibility_reversal:%'
  ) history_rows
 ) q;

 return jsonb_build_object(
  'earned_coins',v_total,
  'gift_earned_coins',greatest(0,coalesce((select sum(earned_coins) from public.hearttalk_host_earnings where host_id=v_user),0)-v_reversed_gift_coins),
  'call_earned_coins',greatest(0,coalesce((select sum(earned_coins) from public.hearttalk_call_session_earnings where host_id=v_user),0)-v_reversed_call_coins),
  'gift_count',v_gift_count,
  'call_count',(select count(*) from public.hearttalk_call_session_earnings where host_id=v_user),
  'earning_count',v_count,
  'history',v_recent,'available_amount_paise',v_available_paise,
  'host_coin_value_paise',50,'cash_withdrawal_enabled',true,'chat_billing_coins',0
 );
end;
$function$;

-- Reverse the current historical cash entries that were generated by ineligible Host senders
-- or entirely bonus-funded legacy calls. Keep original rows for audit.
DO $reversal$
DECLARE
  v_earning_count bigint;
  v_earning_paise bigint;
  v_gift_count bigint;
  v_gift_paise bigint;
  v_call_count bigint;
  v_call_paise bigint;
  r record;
BEGIN
  IF EXISTS(SELECT 1 FROM public.hearttalk_host_payout_requests)
     OR EXISTS(SELECT 1 FROM public.host_payout_requests)
     OR EXISTS(SELECT 1 FROM public.hearttalk_cashfree_payout_requests) THEN
    RAISE EXCEPTION 'Host payout records exist; historical cash corrections require manual reconciliation';
  END IF;

  SELECT count(*),coalesce(sum(amount_paise),0)
    INTO v_earning_count,v_earning_paise
  FROM public.hearttalk_host_cash_ledger
  WHERE entry_type='earning_credit';

  SELECT count(*),coalesce(sum(l.amount_paise),0)
    INTO v_gift_count,v_gift_paise
  FROM public.hearttalk_host_cash_ledger l
  JOIN public.hearttalk_gift_events g ON g.id=l.reference_id
  JOIN public.hosts sender_host
    ON sender_host.user_id=g.sender_id
   AND sender_host.created_at<=g.created_at
  WHERE l.entry_type='earning_credit';

  SELECT count(*),coalesce(sum(l.amount_paise),0)
    INTO v_call_count,v_call_paise
  FROM public.hearttalk_host_cash_ledger l
  JOIN public.hearttalk_call_session_earnings e ON e.call_id=l.reference_id
  WHERE l.entry_type='earning_credit'
    AND EXISTS(
      SELECT 1
      FROM public.wallet_ledger w
      WHERE w.user_id=e.user_id
        AND w.entry_type='spend'
        AND w.reference_id IN ('call_session:'||e.call_id::text,'call_reservation:'||e.call_id::text)
        AND w.paid_amount=0
        AND w.bonus_amount<0
    );

  IF v_earning_count<>6 OR v_earning_paise<>1900
     OR v_gift_count<>4 OR v_gift_paise<>1800
     OR v_call_count<>2 OR v_call_paise<>100 THEN
    RAISE EXCEPTION 'Historical Host cash ledger changed since audit (all %, all paise %, gifts %/% calls %/%); stop for manual review',
      v_earning_count,v_earning_paise,v_gift_count,v_gift_paise,v_call_count,v_call_paise;
  END IF;

  FOR r IN
    SELECT l.host_id,g.id AS gift_id,sum(l.amount_paise) AS amount_paise
    FROM public.hearttalk_host_cash_ledger l
    JOIN public.hearttalk_gift_events g ON g.id=l.reference_id
    JOIN public.hosts sender_host
      ON sender_host.user_id=g.sender_id
     AND sender_host.created_at<=g.created_at
    WHERE l.entry_type='earning_credit'
    GROUP BY l.host_id,g.id
  LOOP
    INSERT INTO public.hearttalk_host_cash_ledger(
      host_id,amount_paise,entry_type,reference_id,source_reference,note,created_by
    )
    VALUES(
      r.host_id,-r.amount_paise,'admin_adjustment',r.gift_id,
      'eligibility_reversal:gift:'||r.gift_id::text,
      'Reversal: gift sent after sender became a Host; Host accounts cannot earn through their own gifts',null
    )
    ON CONFLICT(host_id,source_reference) DO NOTHING;
  END LOOP;

  FOR r IN
    SELECT l.host_id,e.call_id,sum(l.amount_paise) AS amount_paise
    FROM public.hearttalk_host_cash_ledger l
    JOIN public.hearttalk_call_session_earnings e ON e.call_id=l.reference_id
    WHERE l.entry_type='earning_credit'
      AND EXISTS(
        SELECT 1 FROM public.wallet_ledger w
        WHERE w.user_id=e.user_id
          AND w.entry_type='spend'
          AND w.reference_id IN ('call_session:'||e.call_id::text,'call_reservation:'||e.call_id::text)
          AND w.paid_amount=0
          AND w.bonus_amount<0
      )
    GROUP BY l.host_id,e.call_id
  LOOP
    INSERT INTO public.hearttalk_host_cash_ledger(
      host_id,amount_paise,entry_type,reference_id,source_reference,note,created_by
    )
    VALUES(
      r.host_id,-r.amount_paise,'admin_adjustment',r.call_id,
      'eligibility_reversal:call:'||r.call_id::text,
      'Reversal: call Host reward was funded entirely by non-cash login bonus coins',null
    )
    ON CONFLICT(host_id,source_reference) DO NOTHING;
  END LOOP;
END;
$reversal$;

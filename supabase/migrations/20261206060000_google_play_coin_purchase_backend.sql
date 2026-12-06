
-- Google Play one-time consumable products. Cashfree website recharge path is unchanged.
ALTER TABLE public.coin_packages
  ADD COLUMN IF NOT EXISTS google_play_product_id text;

UPDATE public.coin_packages
SET google_play_product_id = CASE package_code
  WHEN 'trial' THEN 'hearttalk_coins_trial'
  WHEN 'mini' THEN 'hearttalk_coins_mini'
  WHEN 'basic' THEN 'hearttalk_coins_basic'
  WHEN 'value' THEN 'hearttalk_coins_value'
  WHEN 'plus' THEN 'hearttalk_coins_plus'
  WHEN 'pro' THEN 'hearttalk_coins_pro'
  WHEN 'ultra' THEN 'hearttalk_coins_ultra'
  ELSE google_play_product_id
END
WHERE package_code IN ('trial','mini','basic','value','plus','pro','ultra');

CREATE UNIQUE INDEX IF NOT EXISTS coin_packages_google_play_product_id_uidx
  ON public.coin_packages(google_play_product_id)
  WHERE google_play_product_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.hearttalk_credit_verified_google_play_purchase(
  p_user_id uuid,
  p_product_id text,
  p_purchase_token text,
  p_google_order_id text,
  p_amount_paise bigint,
  p_currency text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_package public.coin_packages%rowtype;
  v_order public.payment_orders%rowtype;
  v_provider_order_id text;
  v_base_coins integer;
  v_bonus_coins integer;
  v_already boolean:=false;
BEGIN
  IF p_user_id IS NULL OR p_product_id IS NULL OR p_purchase_token IS NULL
     OR p_google_order_id IS NULL OR p_amount_paise IS NULL OR p_currency IS NULL THEN
    RAISE EXCEPTION 'Google Play purchase verification fields are incomplete';
  END IF;
  IF length(p_purchase_token)<20 OR length(p_purchase_token)>2048
     OR length(p_google_order_id)<5 OR length(p_google_order_id)>128 THEN
    RAISE EXCEPTION 'Google Play purchase reference is invalid';
  END IF;
  IF p_currency<>'INR' THEN RAISE EXCEPTION 'HeartTalk Google Play products are configured for INR only'; END IF;
  IF NOT public.hearttalk_is_eligible_regular_user(p_user_id) THEN
    RAISE EXCEPTION 'Coin recharge is available only to active adult regular Users';
  END IF;

  SELECT * INTO v_package
  FROM public.coin_packages
  WHERE google_play_product_id=p_product_id AND active=true
  FOR SHARE;

  IF NOT FOUND THEN RAISE EXCEPTION 'Google Play coin product is unknown or inactive'; END IF;
  v_base_coins:=coalesce(v_package.base_coins,v_package.paid_coins,v_package.coins-v_package.bonus_coins);
  v_bonus_coins:=coalesce(v_package.bonus_coins,0);

  IF v_base_coins<1 OR v_bonus_coins<0
     OR v_base_coins+v_bonus_coins<>v_package.coins
     OR v_package.amount_paise<>p_amount_paise THEN
    RAISE EXCEPTION 'Google Play product amount or coin split does not match the server catalogue';
  END IF;

  v_provider_order_id:='googleplay:'||p_google_order_id;

  SELECT * INTO v_order
  FROM public.payment_orders
  WHERE provider='google_play' AND provider_order_id=v_provider_order_id
  FOR UPDATE;

  IF FOUND THEN
    IF v_order.user_id<>p_user_id
       OR v_order.package_code<>v_package.package_code
       OR v_order.provider_payment_id IS DISTINCT FROM p_purchase_token THEN
      IF v_order.status='paid' THEN
        RAISE EXCEPTION 'Google Play order is already linked to another account or receipt';
      END IF;
    END IF;
    IF v_order.status='paid' AND v_order.provider_payment_id=p_purchase_token THEN
      RETURN jsonb_build_object(
        'success',true,'status','already_credited','coins',v_order.coins,
        'base_coins',v_order.base_coins_snapshot,'bonus_coins',v_order.bonus_coins_snapshot
      );
    END IF;
    IF v_order.status<>'created' THEN RAISE EXCEPTION 'Google Play order is not payable'; END IF;
  ELSE
    IF EXISTS(
      SELECT 1 FROM public.payment_transactions
      WHERE provider_transaction_id='googleplay:'||p_purchase_token
    ) THEN
      RAISE EXCEPTION 'Google Play purchase token has already been processed';
    END IF;
    INSERT INTO public.payment_orders(
      user_id,package_code,coins,amount_paise,currency,provider,provider_order_id,status,
      base_coins_snapshot,bonus_coins_snapshot,eligibility_verified
    ) VALUES(
      p_user_id,v_package.package_code,v_package.coins,v_package.amount_paise,'INR',
      'google_play',v_provider_order_id,'created',
      v_base_coins,v_bonus_coins,true
    )
    RETURNING * INTO v_order;
  END IF;

  IF EXISTS(
    SELECT 1 FROM public.payment_transactions
    WHERE provider_transaction_id='googleplay:'||p_purchase_token
  ) THEN
    RAISE EXCEPTION 'Google Play purchase token has already been processed';
  END IF;

  INSERT INTO public.payment_transactions(
    user_id,provider,provider_transaction_id,amount_paise,currency,status
  ) VALUES(
    p_user_id,'google_play','googleplay:'||p_purchase_token,p_amount_paise,'INR','succeeded'
  );

  IF v_base_coins>0 THEN
    INSERT INTO public.wallet_ledger(user_id,amount,entry_type,reference_id)
    VALUES(p_user_id,v_base_coins,'purchase','googleplay:'||p_purchase_token);
  END IF;
  IF v_bonus_coins>0 THEN
    INSERT INTO public.wallet_ledger(user_id,amount,entry_type,reference_id)
    VALUES(p_user_id,v_bonus_coins,'package_bonus','googleplay_bonus:'||p_purchase_token);
  END IF;

  UPDATE public.payment_orders
  SET status='paid',provider_payment_id=p_purchase_token,paid_at=now(),
      base_coins_snapshot=v_base_coins,bonus_coins_snapshot=v_bonus_coins,
      eligibility_verified=true
  WHERE id=v_order.id;

  RETURN jsonb_build_object(
    'success',true,'status','credited','coins',v_package.coins,
    'base_coins',v_base_coins,'bonus_coins',v_bonus_coins
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.hearttalk_credit_verified_google_play_purchase(uuid,text,text,text,bigint,text)
  FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.hearttalk_credit_verified_google_play_purchase(uuid,text,text,text,bigint,text)
  TO service_role;

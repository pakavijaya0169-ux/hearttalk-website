-- Add separate gift-earned and call-earned coin totals to the existing
-- Host Wallet RPC. Preserve total earnings, withdrawal calculations,
-- history rows, SECURITY DEFINER, search_path, and all existing permissions.

do $hearttalk_host_breakdown$
declare
  v_definition text;
begin
  select pg_catalog.pg_get_functiondef(
    'public.hearttalk_get_host_earnings()'::pg_catalog.regprocedure
  )
  into v_definition;

  if v_definition is null then
    raise exception 'public.hearttalk_get_host_earnings() was not found';
  end if;

  if pg_catalog.strpos(v_definition, E'\'earned_coins\',v_total,\'gift_count\',v_gift_count,\'earning_count\',v_count,') = 0 then
    raise exception 'Expected Host earnings JSON anchor was not found; refusing to replace an unexpected function definition';
  end if;

  if pg_catalog.strpos(v_definition, 'gift_earned_coins') > 0
     or pg_catalog.strpos(v_definition, 'call_earned_coins') > 0 then
    raise exception 'Host earnings breakdown already exists; refusing duplicate modification';
  end if;

  v_definition := pg_catalog.replace(
    v_definition,
    E'\'earned_coins\',v_total,\'gift_count\',v_gift_count,\'earning_count\',v_count,',
    E'\'earned_coins\',v_total,\n  \'gift_earned_coins\',coalesce((select sum(earned_coins) from public.hearttalk_host_earnings where host_id=v_user),0),\n  \'call_earned_coins\',coalesce((select sum(earned_coins) from public.hearttalk_call_session_earnings where host_id=v_user),0),\n  \'gift_count\',v_gift_count,\n  \'call_count\',(select count(*) from public.hearttalk_call_session_earnings where host_id=v_user),\n  \'earning_count\',v_count,'
  );

  execute v_definition;
end;
$hearttalk_host_breakdown$;

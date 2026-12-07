-- Make call and withdrawal role/age enforcement consistent with the 18+ regular User / Host model.
CREATE OR REPLACE FUNCTION public.hearttalk_start_call(target_user_id uuid, requested_call_type text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_user uuid:=auth.uid(); v_call_id uuid;
begin
  if v_user is null then raise exception 'Authentication required'; end if;
  if target_user_id is null or target_user_id=v_user then raise exception 'Choose another member'; end if;
  if requested_call_type not in ('voice','video') then raise exception 'Invalid call type'; end if;
  if not exists(
    select 1 from public.profiles p
    where p.id=v_user and p.age between 18 and 100 and p.account_status='active'
  ) then raise exception 'HeartTalk is available only to active adults aged 18 and above'; end if;
  if not exists(
    select 1 from public.profiles p
    where p.id=target_user_id and p.age between 18 and 100 and p.account_status='active'
  ) then raise exception 'Calls are available only with active adults aged 18 and above'; end if;
  if exists(select 1 from public.hosts h where h.user_id in (v_user,target_user_id)
    and (h.host_status<>'active' or not exists(
      select 1 from public.host_applications a where a.user_id=h.user_id and a.status='approved'
    ) or not exists(select 1 from public.host_kyc_documents d where d.user_id=h.user_id and d.document_type='video_selfie' and d.status='approved'))
  ) then raise exception 'Host verification is not active'; end if;
  perform 1 from auth.users where id in (v_user,target_user_id) order by id for update;
  update public.call_sessions set status='missed',ended_at=now()
  where status='ringing' and created_at<=now()-interval '50 seconds'
    and (caller_id in (v_user,target_user_id) or callee_id in (v_user,target_user_id));
  if exists(select 1 from public.call_sessions where status in ('ringing','accepted')
    and (caller_id in (v_user,target_user_id) or callee_id in (v_user,target_user_id))) then
    raise exception 'User is already on another call';
  end if;
  if exists(select 1 from public.user_blocks where (blocker_id=v_user and blocked_id=target_user_id)
    or (blocker_id=target_user_id and blocked_id=v_user)) then raise exception 'Calls are unavailable for blocked users'; end if;
  insert into public.call_sessions(caller_id,callee_id,call_type,status)
  values(v_user,target_user_id,requested_call_type,'ringing') returning id into v_call_id;
  return jsonb_build_object('call_id',v_call_id,'status','ringing','ring_timeout_seconds',50);
end; $function$
;

CREATE OR REPLACE FUNCTION public.hearttalk_accept_call(target_call_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid:=auth.uid();
  v_call public.call_sessions%rowtype;
  v_host uuid;
  v_payer uuid;
  v_balance bigint;
  v_rate integer;
  v_reserve integer;
begin
  if v_user is null then raise exception 'Authentication required'; end if;

  select * into v_call
  from public.call_sessions
  where id=target_call_id;

  if not found or v_call.callee_id<>v_user then
    raise exception 'Call not found';
  end if;

  if (
    select count(*) from public.profiles p
    where p.id in (v_call.caller_id,v_call.callee_id)
      and p.age between 18 and 100
      and p.account_status='active'
  )<>2 then
    raise exception 'Calls are available only between active adults aged 18 and above';
  end if;

  if exists(
    select 1
    from public.hosts h
    where h.user_id in (v_call.caller_id,v_call.callee_id)
      and (
        h.host_status<>'active'
        or not exists(
          select 1 from public.host_applications a
          where a.user_id=h.user_id and a.status='approved'
        )
        or not exists(
          select 1 from public.host_kyc_documents d
          where d.user_id=h.user_id
            and d.document_type='video_selfie'
            and d.status='approved'
        )
      )
  ) then
    raise exception 'Host verification is not active';
  end if;

  -- Serialize calls for both participants before inspecting wallet or call state.
  perform 1 from auth.users
  where id in (v_call.caller_id,v_call.callee_id)
  order by id
  for update;

  select * into v_call
  from public.call_sessions
  where id=target_call_id
  for update;

  -- Duplicate accept requests are idempotent; never reserve twice.
  if v_call.status='accepted' then
    return jsonb_build_object(
      'accepted',true,
      'status','accepted',
      'reserved_coins',v_call.reserved_coins,
      'billing_status',v_call.billing_status
    );
  end if;

  if v_call.status<>'ringing' then
    return jsonb_build_object('accepted',false,'status',v_call.status);
  end if;

  if v_call.created_at<=now()-interval '50 seconds' then
    update public.call_sessions
    set status='missed',ended_at=now()
    where id=target_call_id and status='ringing';
    return jsonb_build_object('accepted',false,'status','missed');
  end if;

  update public.call_sessions
  set status='missed',ended_at=now()
  where status='ringing'
    and id<>target_call_id
    and created_at<=now()-interval '50 seconds'
    and (
      caller_id in (v_call.caller_id,v_call.callee_id)
      or callee_id in (v_call.caller_id,v_call.callee_id)
    );

  if exists(
    select 1
    from public.call_sessions
    where id<>target_call_id
      and status in ('ringing','accepted')
      and (
        caller_id in (v_call.caller_id,v_call.callee_id)
        or callee_id in (v_call.caller_id,v_call.callee_id)
      )
  ) then
    return jsonb_build_object('accepted',false,'status','busy');
  end if;

  -- Identify the approved active Host and the male User who pays in either call direction.
  select h.user_id into v_host
  from public.hosts h
  join public.host_applications a
    on a.user_id=h.user_id and a.status='approved'
  join public.host_kyc_documents d
    on d.user_id=h.user_id
   and d.document_type='video_selfie'
   and d.status='approved'
  join public.profiles hp
    on hp.id=h.user_id
   and hp.gender='female'
   and hp.age between 18 and 100
   and hp.account_status='active'
  where h.host_status='active'
    and h.user_id in (v_call.caller_id,v_call.callee_id)
  limit 1;

  if v_host is not null then
    v_payer:=case
      when v_call.caller_id=v_host then v_call.callee_id
      else v_call.caller_id
    end;

    if exists(
      select 1 from public.profiles p
      where p.id=v_payer
        and lower(coalesce(p.gender,''))='male'
        and public.hearttalk_is_eligible_regular_user(p.id)
    ) then
      v_rate:=case when v_call.call_type='voice' then 1 else 2 end;

      select coalesce(sum(amount),0)
        into v_balance
      from public.wallet_ledger
      where user_id=v_payer;

      v_reserve:=((greatest(0,least(v_balance,2147483647::bigint))/v_rate)*v_rate)::integer;

      if v_reserve<v_rate then
        update public.call_sessions
        set status='ended',
            ended_at=now(),
            billed_user_id=v_payer,
            billed_host_id=v_host,
            billed_seconds=0,
            charged_coins=0,
            host_earned_coins=0,
            platform_earned_coins=0,
            reserved_coins=0,
            billing_status='insufficient_coins'
        where id=target_call_id and status='ringing';

        return jsonb_build_object(
          'accepted',false,
          'status','insufficient_coins',
          'required_coins',v_rate,
          'available_coins',v_balance
        );
      end if;

      -- Reserve all currently spendable coins in full-minute increments.
      -- The wallet cannot spend these coins again while the call is active.
      insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
      values(v_payer,-v_reserve,'spend','call_reservation:'||target_call_id::text);

      update public.call_sessions
      set status='accepted',
          started_at=now(),
          billed_user_id=v_payer,
          billed_host_id=v_host,
          reserved_coins=v_reserve,
          billing_status='reserved'
      where id=target_call_id and status='ringing';

      return jsonb_build_object(
        'accepted',true,
        'status','accepted',
        'reserved_coins',v_reserve,
        'rate_per_minute',v_rate,
        'billing_status','reserved'
      );
    end if;
  end if;

  -- Calls outside the approved Host ↔ male User billing model remain non-billable.
  update public.call_sessions
  set status='accepted',
      started_at=now(),
      reserved_coins=0,
      billing_status='not_billable'
  where id=target_call_id and status='ringing';

  return jsonb_build_object(
    'accepted',true,
    'status','accepted',
    'reserved_coins',0,
    'billing_status','not_billable'
  );
end;
$function$
;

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
      where p.id=v_user
        and lower(coalesce(p.gender,''))='male'
        and public.hearttalk_is_eligible_regular_user(p.id)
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
$function$
;

CREATE OR REPLACE FUNCTION public.hearttalk_can_request_host_withdrawal()
 RETURNS boolean
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select auth.uid() is not null and exists(
    select 1
    from public.profiles p
    join public.hosts h on h.user_id=p.id and h.host_status='active'
    join public.host_applications a on a.user_id=p.id and a.status='approved'
    join public.host_kyc_documents d on d.user_id=p.id
      and d.document_type='video_selfie' and d.status='approved'
    where p.id=auth.uid()
      and lower(trim(coalesce(p.gender,'')))='female'
      and p.age between 18 and 100
      and p.account_status='active'
  );
$function$
;

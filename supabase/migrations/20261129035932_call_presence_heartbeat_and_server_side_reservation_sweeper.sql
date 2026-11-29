-- Server-side call presence heartbeat and abandoned-call settlement.
-- Each participant heartbeats while connected. A 45-second stale heartbeat ends the
-- call at the last confirmed activity time, charges only completed minutes and refunds
-- unused reserved coins. A scheduler also enforces the prepaid whole-minute limit.
create extension if not exists pg_cron with schema pg_catalog;

create table if not exists public.hearttalk_call_presence (
  call_id uuid not null references public.call_sessions(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  last_seen_at timestamptz not null default now(),
  primary key(call_id,user_id)
);
create index if not exists hearttalk_call_presence_last_seen_idx
  on public.hearttalk_call_presence(last_seen_at);
alter table public.hearttalk_call_presence enable row level security;
revoke all on public.hearttalk_call_presence from public,anon,authenticated,service_role;

-- Presence rows are initialized when the call transitions to accepted.
create or replace function public.hearttalk_initialize_call_presence()
returns trigger
language plpgsql
security definer
set search_path=''
as $$
begin
  if new.status='accepted' and old.status is distinct from 'accepted' then
    insert into public.hearttalk_call_presence(call_id,user_id,last_seen_at)
    values
      (new.id,new.caller_id,now()),
      (new.id,new.callee_id,now())
    on conflict(call_id,user_id)
    do update set last_seen_at=excluded.last_seen_at;
  end if;
  return new;
end;
$$;

drop trigger if exists hearttalk_initialize_call_presence_trigger on public.call_sessions;
create trigger hearttalk_initialize_call_presence_trigger
after update of status on public.call_sessions
for each row
when (new.status='accepted' and old.status is distinct from 'accepted')
execute function public.hearttalk_initialize_call_presence();

create or replace function public.hearttalk_cleanup_call_presence()
returns trigger
language plpgsql
security definer
set search_path=''
as $$
begin
  if new.status<>'accepted' and old.status='accepted' then
    delete from public.hearttalk_call_presence where call_id=new.id;
  end if;
  return new;
end;
$$;

drop trigger if exists hearttalk_cleanup_call_presence_trigger on public.call_sessions;
create trigger hearttalk_cleanup_call_presence_trigger
after update of status on public.call_sessions
for each row
when (old.status='accepted' and new.status<>'accepted')
execute function public.hearttalk_cleanup_call_presence();

-- Backfill both participant heartbeats for any call that was already accepted at deployment.
insert into public.hearttalk_call_presence(call_id,user_id,last_seen_at)
select id,caller_id,now() from public.call_sessions where status='accepted'
union all
select id,callee_id,now() from public.call_sessions where status='accepted'
on conflict(call_id,user_id) do nothing;

create or replace function public.hearttalk_touch_call(target_call_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_user uuid:=auth.uid();
  v_updated integer;
begin
  if v_user is null then raise exception 'Authentication required'; end if;

  update public.hearttalk_call_presence p
  set last_seen_at=now()
  from public.call_sessions s
  where p.call_id=target_call_id
    and p.user_id=v_user
    and s.id=p.call_id
    and s.status='accepted';

  get diagnostics v_updated=row_count;
  if v_updated=0 then
    return jsonb_build_object('updated',false,'status','not_active');
  end if;

  return jsonb_build_object('updated',true,'last_seen_at',now());
end;
$$;

revoke all on function public.hearttalk_touch_call(uuid) from public,anon;
grant execute on function public.hearttalk_touch_call(uuid) to authenticated;

-- Preserve a scheduler-supplied ended_at so settlement uses the last confirmed
-- participant heartbeat rather than overcharging until the cron execution time.
create or replace function public.hearttalk_end_call(
  target_call_id uuid,
  final_status text default 'ended'
)
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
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
    v_host_share:=v_charged_coins;
    v_platform_share:=v_charged_coins;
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
    v_host_share:=v_charged_coins;
    v_platform_share:=v_charged_coins;
    v_billing_status:=case when v_charged_coins=0 then 'no_charge' else 'charged' end;

    if v_charged_coins>0 then
      insert into public.wallet_ledger(user_id,amount,entry_type,reference_id)
      values(v_user,-v_charged_coins,'spend','call_session:'||target_call_id::text);
    end if;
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
$$;

revoke all on function public.hearttalk_end_call(uuid,text) from public,anon;
grant execute on function public.hearttalk_end_call(uuid,text) to authenticated;


-- Trusted cron-only sweep. A call is stopped if either participant's heartbeat is
-- missing/stale for 45 seconds, or if a reserved call reaches its prepaid time limit.
-- For stale calls, ended_at is the last confirmed heartbeat, not cron execution time.
create or replace function public.hearttalk_sweep_stale_call_reservations()
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_call record;
  v_presence_count integer;
  v_last_seen timestamptz;
  v_stale boolean;
  v_reserved_minutes integer;
  v_rate integer;
  v_prepaid_end timestamptz;
  v_end_time timestamptz;
  v_actor uuid;
  v_result jsonb;
  v_closed integer:=0;
  v_details jsonb:='[]'::jsonb;
begin
  for v_call in
    select s.id,s.caller_id,s.callee_id,s.billed_user_id,s.call_type,
           s.reserved_coins,s.started_at
    from public.call_sessions s
    where s.status='accepted' and s.started_at is not null
    order by s.started_at
    for update of s skip locked
  loop
    select count(*)::integer,min(p.last_seen_at)
      into v_presence_count,v_last_seen
    from public.hearttalk_call_presence p
    where p.call_id=v_call.id;

    v_stale := v_presence_count<2
      or v_last_seen is null
      or v_last_seen<now()-interval '45 seconds';

    v_prepaid_end:=null;
    if v_call.reserved_coins>0 then
      v_rate:=case when v_call.call_type='voice' then 1 else 2 end;
      v_reserved_minutes:=floor(v_call.reserved_coins::numeric/v_rate)::integer;
      v_prepaid_end:=v_call.started_at+make_interval(secs=>v_reserved_minutes*60);
    end if;

    if not v_stale and (v_prepaid_end is null or now()<v_prepaid_end) then
      continue;
    end if;

    if v_stale then
      v_end_time:=greatest(v_call.started_at,coalesce(v_last_seen,v_call.started_at));
    else
      v_end_time:=v_prepaid_end;
    end if;

    if v_prepaid_end is not null then
      v_end_time:=least(v_end_time,v_prepaid_end);
    end if;

    update public.call_sessions
    set ended_at=v_end_time
    where id=v_call.id and status='accepted';

    v_actor:=coalesce(v_call.billed_user_id,v_call.caller_id);
    perform set_config('request.jwt.claim.sub',v_actor::text,true);
    perform set_config(
      'request.jwt.claims',
      jsonb_build_object('sub',v_actor,'role','authenticated')::text,
      true
    );

    v_result:=public.hearttalk_end_call(v_call.id,'ended');
    if coalesce((v_result->>'updated')::boolean,false) then
      v_closed:=v_closed+1;
      v_details:=v_details||jsonb_build_array(jsonb_build_object(
        'call_id',v_call.id,
        'reason',case when v_stale then 'participant_heartbeat_stale' else 'prepaid_limit_reached' end,
        'ended_at',v_end_time,
        'billing',v_result
      ));
    end if;
  end loop;

  return jsonb_build_object('closed_calls',v_closed,'details',v_details);
end;
$$;

revoke all on function public.hearttalk_sweep_stale_call_reservations() from public,anon,authenticated,service_role;
grant execute on function public.hearttalk_sweep_stale_call_reservations() to postgres;

do $$
begin
  if not exists(select 1 from cron.job where jobname='hearttalk-call-reservation-sweeper') then
    perform cron.schedule(
      'hearttalk-call-reservation-sweeper',
      '* * * * *',
      'select public.hearttalk_sweep_stale_call_reservations();'
    );
  end if;
end
$$;
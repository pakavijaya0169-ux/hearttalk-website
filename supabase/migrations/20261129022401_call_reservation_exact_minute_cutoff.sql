-- Tighten prepaid call cutoff: end at the end of the last reserved whole-minute window.
-- This replaces only the reservation guard; existing call rows and ledger are untouched.
create or replace function public.hearttalk_enforce_call_reservation(target_call_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_user uuid:=auth.uid();
  v_call public.call_sessions%rowtype;
  v_rate integer;
  v_reserved_minutes integer;
  v_elapsed_seconds integer;
  v_end_result jsonb;
begin
  if v_user is null then raise exception 'Authentication required'; end if;

  select * into v_call
  from public.call_sessions
  where id=target_call_id
    and (caller_id=v_user or callee_id=v_user)
  for update;

  if not found then raise exception 'Call not found'; end if;

  if v_call.status<>'accepted' or v_call.reserved_coins<=0 or v_call.started_at is null then
    return jsonb_build_object('ended_due_to_reservation',false,'status',v_call.status);
  end if;

  v_rate:=case when v_call.call_type='voice' then 1 else 2 end;
  v_reserved_minutes:=floor(v_call.reserved_coins::numeric/v_rate)::integer;
  v_elapsed_seconds:=greatest(0,floor(extract(epoch from(now()-v_call.started_at)))::integer);

  -- End as soon as the prepaid whole-minute window is exhausted.
  -- The normal settlement still charges only completed minutes and refunds the remainder.
  if v_elapsed_seconds >= v_reserved_minutes*60 then
    v_end_result:=public.hearttalk_end_call(target_call_id,'ended');
    return jsonb_build_object(
      'ended_due_to_reservation',true,
      'status','ended',
      'billing',v_end_result
    );
  end if;

  return jsonb_build_object(
    'ended_due_to_reservation',false,
    'status','accepted',
    'reserved_minutes',v_reserved_minutes,
    'elapsed_seconds',v_elapsed_seconds,
    'seconds_remaining_in_reserved_window',greatest(0,(v_reserved_minutes*60)-v_elapsed_seconds)
  );
end;
$$;

revoke all on function public.hearttalk_enforce_call_reservation(uuid) from public,anon;
grant execute on function public.hearttalk_enforce_call_reservation(uuid) to authenticated;
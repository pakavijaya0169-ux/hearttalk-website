-- Recheck Host eligibility at the moment the Admin approves a manual UPI withdrawal.
-- Prevents an old pending request from being approved after the account is no longer
-- an active, approved female Host with an approved video selfie.

do $hearttalk_approve_gender_guard$
declare
  v_definition text;
  v_old text := $old$
 if not found or v.status<>'pending' then
    raise exception 'Pending request not found';
  end if;

  update public.hearttalk_host_payout_requests
$old$;
  v_new text := $new$
 if not found or v.status<>'pending' then
    raise exception 'Pending request not found';
  end if;

  if not exists(
    select 1
    from public.profiles p
    join public.hosts h on h.user_id=p.id and h.host_status='active'
    join public.host_applications a on a.user_id=p.id and a.status='approved'
    join public.host_kyc_documents d on d.user_id=p.id
      and d.document_type='video_selfie' and d.status='approved'
    where p.id=v.host_id
      and lower(trim(coalesce(p.gender,'')))='female'
  ) then
    raise exception 'Only active, approved female Hosts with an approved video selfie can receive withdrawal approval';
  end if;

  update public.hearttalk_host_payout_requests
$new$;
begin
  select pg_catalog.pg_get_functiondef(
    'public.admin_approve_host_payout(uuid,text)'::pg_catalog.regprocedure
  )
  into v_definition;

  if v_definition is null then
    raise exception 'admin_approve_host_payout(uuid,text) was not found';
  end if;

  if pg_catalog.strpos(v_definition,v_old)=0 then
    raise exception 'Expected approval transition anchor not found; refusing to modify an unexpected function';
  end if;

  if pg_catalog.strpos(v_definition,'approved video selfie')>0 then
    raise exception 'Approval eligibility guard is already installed';
  end if;

  v_definition:=pg_catalog.replace(v_definition,v_old,v_new);
  execute v_definition;
end;
$hearttalk_approve_gender_guard$;

-- Manual Host UPI payout: one immutable QR reference per request and one-time app settlement.
-- The QR is a standard UPI payment intent; it cannot be remotely disabled inside a UPI app.
-- HeartTalk makes the request payable only while approved and consumes it atomically on Mark Paid.
alter table public.hearttalk_host_payout_requests
  add column if not exists upi_transaction_reference text,
  add column if not exists upi_qr_issued_at timestamptz,
  add column if not exists upi_qr_consumed_at timestamptz;

-- Give every historical request its own stable 34-character UPI transaction reference.
update public.hearttalk_host_payout_requests
set upi_transaction_reference = 'HT' || replace(gen_random_uuid()::text, '-', '')
where upi_transaction_reference is null;

alter table public.hearttalk_host_payout_requests
  alter column upi_transaction_reference
  set default ('HT' || replace(gen_random_uuid()::text, '-', ''));

alter table public.hearttalk_host_payout_requests
  alter column upi_transaction_reference set not null;

update public.hearttalk_host_payout_requests
set upi_qr_issued_at = coalesce(reviewed_at, updated_at, created_at)
where status='approved' and upi_qr_issued_at is null;

update public.hearttalk_host_payout_requests
set upi_qr_consumed_at = coalesce(paid_at, updated_at, created_at)
where status='paid' and upi_qr_consumed_at is null;

create unique index if not exists hearttalk_host_payout_upi_reference_unique_idx
  on public.hearttalk_host_payout_requests(upi_transaction_reference);

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid='public.hearttalk_host_payout_requests'::regclass
      and conname='hearttalk_host_payout_paid_qr_consumed_check'
  ) then
    alter table public.hearttalk_host_payout_requests
      add constraint hearttalk_host_payout_paid_qr_consumed_check
      check (status <> 'paid' or upi_qr_consumed_at is not null);
  end if;
end
$$;

create or replace function public.hearttalk_get_manual_upi_withdrawals()
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_user uuid:=auth.uid();
  v_balance bigint;
  v_rows jsonb;
begin
  if v_user is null then raise exception 'Authentication required'; end if;

  select coalesce(sum(amount_paise),0)
    into v_balance
  from public.hearttalk_host_cash_ledger
  where host_id=v_user;

  select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc),'[]'::jsonb)
    into v_rows
  from (
    select id,amount_paise,upi_id,account_holder_name,status,utr,admin_note,
           upi_transaction_reference,upi_qr_issued_at,upi_qr_consumed_at,
           created_at,updated_at,paid_at
    from public.hearttalk_host_payout_requests
    where host_id=v_user
    order by created_at desc
    limit 30
  ) q;

  return jsonb_build_object(
    'available_amount_paise',v_balance,
    'minimum_amount_paise',50000,
    'requests',v_rows
  );
end;
$$;

revoke all on function public.hearttalk_get_manual_upi_withdrawals() from public,anon;
grant execute on function public.hearttalk_get_manual_upi_withdrawals() to authenticated;


create or replace function public.admin_list_host_payout_requests(p_status text default 'all')
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_rows jsonb;
begin
  if auth.uid() is null or not public.has_hearttalk_admin_permission('finance.view') then
    raise exception 'Finance permission required';
  end if;

  if p_status not in ('all','pending','approved','paid','rejected') then
    raise exception 'Invalid status filter';
  end if;

  select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc),'[]'::jsonb)
    into v_rows
  from (
    select r.id,r.host_id,r.amount_paise,r.upi_id,r.account_holder_name,
           r.status,r.utr,r.admin_note,r.upi_transaction_reference,
           r.upi_qr_issued_at,r.upi_qr_consumed_at,
           r.created_at,r.reviewed_at,r.paid_at,
           coalesce(u.raw_user_meta_data->>'display_name',
                    u.raw_user_meta_data->>'username',u.email,'HeartTalk Host') as host_name
    from public.hearttalk_host_payout_requests r
    left join auth.users u on u.id=r.host_id
    where p_status='all' or r.status=p_status
    order by r.created_at desc
    limit 500
  ) q;

  return v_rows;
end;
$$;

revoke all on function public.admin_list_host_payout_requests(text) from public,anon;
grant execute on function public.admin_list_host_payout_requests(text) to authenticated;


create or replace function public.admin_approve_host_payout(
  p_request_id uuid,
  p_admin_note text default ''
) returns boolean
language plpgsql
security definer
set search_path=''
as $$
declare
  v public.hearttalk_host_payout_requests%rowtype;
begin
  if auth.uid() is null or not public.has_hearttalk_admin_permission('withdrawals.manage') then
    raise exception 'Withdrawal management permission required';
  end if;

  select * into v
  from public.hearttalk_host_payout_requests
  where id=p_request_id
  for update;

  if not found or v.status<>'pending' then
    raise exception 'Pending request not found';
  end if;

  update public.hearttalk_host_payout_requests
  set status='approved',
      admin_note=coalesce(p_admin_note,''),
      reviewed_by=auth.uid(),
      reviewed_at=now(),
      upi_qr_issued_at=coalesce(upi_qr_issued_at,now()),
      updated_at=now()
  where id=p_request_id and status='pending';

  if not found then raise exception 'Request status changed; refresh and try again'; end if;

  insert into public.hearttalk_admin_audit_log(admin_user_id,action,target_type,target_id,details)
  values(
    auth.uid(),'host_payout_approved','payout',p_request_id::text,
    jsonb_build_object('host_id',v.host_id,'amount_paise',v.amount_paise,
                       'upi_transaction_reference',v.upi_transaction_reference)
  );

  return true;
end;
$$;

revoke all on function public.admin_approve_host_payout(uuid,text) from public,anon;
grant execute on function public.admin_approve_host_payout(uuid,text) to authenticated;


create or replace function public.admin_mark_host_payout_paid(
  p_request_id uuid,
  p_utr text,
  p_admin_note text default ''
) returns boolean
language plpgsql
security definer
set search_path=''
as $$
declare
  v public.hearttalk_host_payout_requests%rowtype;
begin
  if auth.uid() is null or not public.has_hearttalk_admin_permission('withdrawals.manage') then
    raise exception 'Withdrawal management permission required';
  end if;

  if p_utr is null or char_length(btrim(p_utr)) not between 6 and 100 then
    raise exception 'Enter valid UTR / UPI reference ID';
  end if;

  select * into v
  from public.hearttalk_host_payout_requests
  where id=p_request_id
  for update;

  if not found or v.status<>'approved' then
    raise exception 'Only an approved, unused withdrawal QR can be marked paid';
  end if;

  if v.upi_qr_consumed_at is not null then
    raise exception 'This withdrawal QR has already been used';
  end if;

  if exists(
    select 1
    from public.hearttalk_host_payout_requests
    where upper(btrim(utr))=upper(btrim(p_utr))
      and status='paid'
      and id<>p_request_id
  ) then
    raise exception 'This UTR has already been used';
  end if;

  update public.hearttalk_host_payout_requests
  set status='paid',
      utr=btrim(p_utr),
      admin_note=coalesce(p_admin_note,''),
      reviewed_by=auth.uid(),
      reviewed_at=now(),
      paid_at=now(),
      upi_qr_consumed_at=now(),
      updated_at=now()
  where id=p_request_id and status='approved' and upi_qr_consumed_at is null;

  if not found then raise exception 'Withdrawal status changed; refresh and try again'; end if;

  insert into public.hearttalk_admin_audit_log(admin_user_id,action,target_type,target_id,details)
  values(
    auth.uid(),'host_payout_marked_paid','payout',p_request_id::text,
    jsonb_build_object(
      'host_id',v.host_id,
      'amount_paise',v.amount_paise,
      'utr',btrim(p_utr),
      'upi_transaction_reference',v.upi_transaction_reference,
      'qr_consumed_at',now()
    )
  );

  return true;
end;
$$;

revoke all on function public.admin_mark_host_payout_paid(uuid,text,text) from public,anon;
grant execute on function public.admin_mark_host_payout_paid(uuid,text,text) to authenticated;


create or replace function public.admin_reject_host_payout(
  p_request_id uuid,
  p_admin_note text
) returns boolean
language plpgsql
security definer
set search_path=''
as $$
declare
  v public.hearttalk_host_payout_requests%rowtype;
begin
  if auth.uid() is null or not public.has_hearttalk_admin_permission('withdrawals.manage') then
    raise exception 'Withdrawal management permission required';
  end if;

  select * into v
  from public.hearttalk_host_payout_requests
  where id=p_request_id
  for update;

  if not found or v.status not in ('pending','approved') then
    raise exception 'Request cannot be rejected';
  end if;

  update public.hearttalk_host_payout_requests
  set status='rejected',
      admin_note=coalesce(p_admin_note,'Request rejected'),
      reviewed_by=auth.uid(),
      reviewed_at=now(),
      updated_at=now()
  where id=p_request_id and status in ('pending','approved');

  if not found then raise exception 'Request status changed; refresh and try again'; end if;

  insert into public.hearttalk_host_cash_ledger(
    host_id,amount_paise,entry_type,reference_id,source_reference,note,created_by
  )
  values(
    v.host_id,v.amount_paise,'withdrawal_release',v.id,
    'manual-upi-reject:'||v.id::text,
    'Reserved funds released after manual UPI withdrawal rejection',
    auth.uid()
  )
  on conflict(host_id,source_reference) do nothing;

  insert into public.hearttalk_admin_audit_log(admin_user_id,action,target_type,target_id,details)
  values(
    auth.uid(),'host_payout_rejected','payout',p_request_id::text,
    jsonb_build_object('host_id',v.host_id,'amount_paise',v.amount_paise,'note',coalesce(p_admin_note,''))
  );

  return true;
end;
$$;

revoke all on function public.admin_reject_host_payout(uuid,text) from public,anon;
grant execute on function public.admin_reject_host_payout(uuid,text) to authenticated;
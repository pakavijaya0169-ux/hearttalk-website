create or replace function public.hearttalk_request_manual_upi_withdrawal(
 p_amount_paise bigint,
 p_upi_id text,
 p_account_holder_name text
) returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
 v_user uuid:=auth.uid();
 v_available bigint;
 v_id uuid;
 v_reference text;
begin
 if v_user is null then raise exception 'Authentication required'; end if;

 if not exists(
  select 1
  from public.hosts h
  join public.host_applications a on a.user_id=h.user_id
  join public.host_kyc_documents d on d.user_id=h.user_id
   and d.document_type='video_selfie' and d.status='approved'
  where h.user_id=v_user and h.host_status='active' and a.status='approved'
 ) then
  raise exception 'Host verification is required before withdrawal';
 end if;

 if p_amount_paise is null or p_amount_paise<50000 then
  raise exception 'Minimum withdrawal is ₹500';
 end if;

 -- The request table limits UPI IDs to 120 characters. Keep this regex below
 -- PostgreSQL's 255 repetition limit so valid IDs can be submitted reliably.
 if p_upi_id is null
    or char_length(trim(p_upi_id))>120
    or p_upi_id !~* '^[a-z0-9._-]{2,120}@[a-z][a-z0-9]{1,20}$' then
  raise exception 'Enter a valid UPI ID';
 end if;

 if p_account_holder_name is null
    or char_length(trim(p_account_holder_name)) not between 2 and 100 then
  raise exception 'Enter account holder name';
 end if;

 perform 1 from auth.users where id=v_user for update;

 if exists(
  select 1 from public.hearttalk_host_payout_requests
  where host_id=v_user and status in ('pending','approved')
 ) then
  raise exception 'You already have an open withdrawal request';
 end if;

 -- Prevent overlapping holds across manual and Cashfree withdrawal workflows.
 if exists(
  select 1 from public.hearttalk_cashfree_payout_requests
  where host_id=v_user and status in ('pending','approved','processing')
 ) then
  raise exception 'You already have an open Cashfree payout request';
 end if;

 select coalesce(sum(amount_paise),0)
 into v_available
 from public.hearttalk_host_cash_ledger
 where host_id=v_user;

 if v_available<p_amount_paise then
  raise exception 'Insufficient available earnings';
 end if;

 insert into public.hearttalk_host_payout_requests(
  host_id,amount_paise,upi_id,account_holder_name
 )
 values(v_user,p_amount_paise,trim(p_upi_id),trim(p_account_holder_name))
 returning id,upi_transaction_reference into v_id,v_reference;

 insert into public.hearttalk_host_cash_ledger(
  host_id,amount_paise,entry_type,reference_id,note,created_by
 )
 values(
  v_user,-p_amount_paise,'withdrawal_hold',v_id,
  'Reserved for manual UPI withdrawal',
  v_user
 );

 return jsonb_build_object(
  'request_id',v_id,
  'upi_transaction_reference',v_reference,
  'amount_paise',p_amount_paise,
  'status','pending'
 );
end;
$$;

revoke all on function public.hearttalk_request_manual_upi_withdrawal(bigint,text,text) from public,anon;
grant execute on function public.hearttalk_request_manual_upi_withdrawal(bigint,text,text) to authenticated;
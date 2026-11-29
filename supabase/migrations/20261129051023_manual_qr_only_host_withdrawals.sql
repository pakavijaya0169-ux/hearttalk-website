-- HeartTalk host withdrawals now use the one-time manual UPI QR workflow only.
-- Cashfree Payment Gateway coin recharges are not affected. Existing Cashfree payout
-- request rows, tables, webhooks, and audit history are preserved for review.
create or replace function public.hearttalk_request_cashfree_payout(
 p_amount_paise bigint,
 p_payout_method text,
 p_upi_id text,
 p_account_holder_name text,
 p_bank_account_number text,
 p_bank_ifsc text,
 p_idempotency_key uuid
) returns jsonb
language plpgsql
security definer
set search_path=''
as $$
begin
 if auth.uid() is null then
  raise exception 'Authentication required';
 end if;
 raise exception 'Cashfree host payouts are disabled. Use the one-time Manual UPI QR withdrawal option.';
end;
$$;

revoke all on function public.hearttalk_request_cashfree_payout(bigint,text,text,text,text,text,uuid) from public,anon;
grant execute on function public.hearttalk_request_cashfree_payout(bigint,text,text,text,text,text,uuid) to authenticated;
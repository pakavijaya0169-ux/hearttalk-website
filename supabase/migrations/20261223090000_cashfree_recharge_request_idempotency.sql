-- Cashfree recharge request idempotency.
-- Additive only: preserves all existing payment orders and wallet/payment history.
alter table public.payment_orders
  add column if not exists client_request_id uuid,
  add column if not exists provider_idempotency_key uuid,
  add column if not exists payment_session_id text;

create unique index if not exists payment_orders_cashfree_user_request_uidx
  on public.payment_orders(user_id, client_request_id)
  where provider = 'cashfree' and client_request_id is not null;

create unique index if not exists payment_orders_cashfree_idempotency_key_uidx
  on public.payment_orders(provider_idempotency_key)
  where provider = 'cashfree' and provider_idempotency_key is not null;

comment on column public.payment_orders.client_request_id is
  'Client-generated stable UUID used to make one Cashfree recharge intent idempotent.';
comment on column public.payment_orders.provider_idempotency_key is
  'Stable Cashfree provider idempotency key reused for retries of the same order.';
comment on column public.payment_orders.payment_session_id is
  'Cashfree checkout session returned for the persisted provider order.';

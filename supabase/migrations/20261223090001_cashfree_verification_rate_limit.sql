-- Rate-limit Cashfree payment verification/recovery per authenticated user.
-- Additive and isolated from recharge pricing, wallet credit, and payout flows.
create schema if not exists private;
revoke all on schema private from public, anon, authenticated;
grant usage on schema private to service_role;

create table if not exists private.cashfree_verification_rate_limits (
  user_id uuid primary key references auth.users(id) on delete cascade,
  window_started_at timestamptz not null default now(),
  request_count integer not null default 0 check (request_count >= 0)
);
alter table private.cashfree_verification_rate_limits enable row level security;
revoke all on private.cashfree_verification_rate_limits from public, anon, authenticated;
grant select, insert, update, delete on private.cashfree_verification_rate_limits to service_role;

create or replace function public.consume_cashfree_verification_rate_limit(p_user_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if p_user_id is null then
    raise exception 'Authenticated user required';
  end if;

  insert into private.cashfree_verification_rate_limits(user_id, window_started_at, request_count)
  values (p_user_id, now(), 1)
  on conflict (user_id) do update
  set window_started_at = case
        when private.cashfree_verification_rate_limits.window_started_at <= now() - interval '60 seconds'
        then now()
        else private.cashfree_verification_rate_limits.window_started_at
      end,
      request_count = case
        when private.cashfree_verification_rate_limits.window_started_at <= now() - interval '60 seconds'
        then 1
        else private.cashfree_verification_rate_limits.request_count + 1
      end
  returning request_count into v_count;

  return v_count <= 10;
end;
$$;

revoke all on function public.consume_cashfree_verification_rate_limit(uuid) from public, anon, authenticated;
grant execute on function public.consume_cashfree_verification_rate_limit(uuid) to service_role;

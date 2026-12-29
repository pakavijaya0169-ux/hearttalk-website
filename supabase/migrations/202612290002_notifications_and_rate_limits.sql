-- HeartTalk product audit phase 2:
-- In-app notification inbox RPCs and server-side abuse rate limits.
-- Additive migration. Existing notifications, reports, gifts and support
-- history are preserved. No wallet or call billing rules are changed.

create index if not exists notifications_user_unread_idx
  on public.notifications(user_id, created_at desc)
  where read_at is null;

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (
       select 1 from pg_publication_tables
       where pubname = 'supabase_realtime'
         and schemaname = 'public'
         and tablename = 'notifications'
     ) then
    alter publication supabase_realtime add table public.notifications;
  end if;
end $$;

create or replace function public.hearttalk_get_notifications(
  p_limit integer default 50,
  p_before timestamptz default null
)
returns table(
  id bigint,
  kind text,
  title text,
  body text,
  data jsonb,
  read_at timestamptz,
  created_at timestamptz,
  unread_count bigint
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    n.id,
    n.kind,
    n.title,
    n.body,
    n.data,
    n.read_at,
    n.created_at,
    (
      select count(*) from public.notifications u
      where u.user_id = auth.uid() and u.read_at is null
    ) as unread_count
  from public.notifications n
  where n.user_id = auth.uid()
    and (p_before is null or n.created_at < p_before)
  order by n.created_at desc, n.id desc
  limit greatest(1, least(coalesce(p_limit, 50), 100));
$$;
revoke all on function public.hearttalk_get_notifications(integer, timestamptz) from public, anon;
grant execute on function public.hearttalk_get_notifications(integer, timestamptz) to authenticated;

create or replace function public.hearttalk_get_unread_notification_count()
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)
  from public.notifications n
  where n.user_id = auth.uid() and n.read_at is null;
$$;
revoke all on function public.hearttalk_get_unread_notification_count() from public, anon;
grant execute on function public.hearttalk_get_unread_notification_count() to authenticated;

create or replace function public.hearttalk_mark_notifications_read(p_ids bigint[] default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_count integer := 0;
begin
  if v_user is null then
    raise exception 'Authentication required';
  end if;

  update public.notifications
  set read_at = now()
  where user_id = v_user
    and read_at is null
    and (p_ids is null or id = any(p_ids));
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke all on function public.hearttalk_mark_notifications_read(bigint[]) from public, anon;
grant execute on function public.hearttalk_mark_notifications_read(bigint[]) to authenticated;

-- Gift velocity limit: the existing idempotency check still returns the first
-- result for a retried request ID. This limit only blocks new gift events.
create or replace function public.hearttalk_limit_gift_velocity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_recent integer;
begin
  if new.sender_id is null then
    return new;
  end if;

  select count(*) into v_recent
  from public.hearttalk_gift_events e
  where e.sender_id = new.sender_id
    and e.created_at > now() - interval '1 minute';

  if v_recent >= 20 then
    raise exception 'Too many gifts sent. Please wait a moment and try again.';
  end if;

  return new;
end;
$$;
revoke all on function public.hearttalk_limit_gift_velocity() from public, anon;
drop trigger if exists hearttalk_gift_velocity_limit on public.hearttalk_gift_events;
create trigger hearttalk_gift_velocity_limit
  before insert on public.hearttalk_gift_events
  for each row execute function public.hearttalk_limit_gift_velocity();

-- User report rate limit: 5 reports in 10 minutes per reporter.
create or replace function public.hearttalk_limit_report_velocity()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_recent integer;
begin
  if new.reporter_id is null then
    return new;
  end if;

  select count(*) into v_recent
  from public.user_reports r
  where r.reporter_id = new.reporter_id
    and r.created_at > now() - interval '10 minutes';

  if v_recent >= 5 then
    raise exception 'Too many reports submitted. Please wait before trying again.';
  end if;

  return new;
end;
$$;
revoke all on function public.hearttalk_limit_report_velocity() from public, anon;
drop trigger if exists hearttalk_report_velocity_limit on public.user_reports;
create trigger hearttalk_report_velocity_limit
  before insert on public.user_reports
  for each row execute function public.hearttalk_limit_report_velocity();

-- Support message rate limit: preserve the subject-free flow and history, but
-- limit new user messages to 20 per minute.
create or replace function public.hearttalk_send_support_message(
  p_thread_id uuid default null,
  p_message text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_message text := trim(coalesce(p_message, ''));
  v_thread_id uuid := p_thread_id;
  v_message_id bigint;
  v_created_at timestamptz;
  v_status text;
  v_recent integer;
begin
  if v_user is null then
    raise exception 'Authentication required';
  end if;
  if char_length(v_message) < 1 or char_length(v_message) > 4000 then
    raise exception 'Message must be 1 to 4000 characters';
  end if;

  select count(*) into v_recent
  from public.support_messages m
  where m.sender_id = v_user
    and m.sender_role = 'user'
    and m.created_at > now() - interval '1 minute';
  if v_recent >= 20 then
    raise exception 'Too many support messages. Please wait a minute and try again.';
  end if;

  if v_thread_id is not null then
    select t.id, t.status into v_thread_id, v_status
    from public.support_threads t
    where t.id = v_thread_id and t.user_id = v_user
    for update;
    if not found or v_status = 'closed' then
      v_thread_id := null;
    end if;
  end if;

  if v_thread_id is null then
    insert into public.support_threads(user_id, subject, status)
    values (v_user, 'Support chat', 'open')
    returning id into v_thread_id;
  else
    update public.support_threads
    set status = 'open', updated_at = now()
    where id = v_thread_id;
  end if;

  insert into public.support_messages(thread_id, sender_id, sender_role, message)
  values (v_thread_id, v_user, 'user', v_message)
  returning id, created_at into v_message_id, v_created_at;

  return jsonb_build_object(
    'thread_id', v_thread_id,
    'message_id', v_message_id,
    'created_at', v_created_at
  );
end;
$$;
revoke all on function public.hearttalk_send_support_message(uuid, text) from public, anon;
grant execute on function public.hearttalk_send_support_message(uuid, text) to authenticated;

-- HeartTalk support chat upgrade.
-- Additive migration. Keeps existing support_threads/support_messages rows and
-- their subjects. Adds read markers and safe RPCs for subject-free chat.
-- Apply only after owner approval.

alter table public.support_messages
  add column if not exists user_read_at timestamptz,
  add column if not exists admin_read_at timestamptz;

create index if not exists support_messages_thread_sender_created_idx
  on public.support_messages(thread_id, sender_role, created_at);

-- Existing RLS lets thread owners read their messages. Add read-only access for
-- staff with support.manage so the existing admin inbox can receive Realtime events.
drop policy if exists "Support staff can read support messages" on public.support_messages;
create policy "Support staff can read support messages"
  on public.support_messages for select to authenticated
  using (public.has_hearttalk_admin_permission('support.manage'));
drop policy if exists "Support staff can read support threads" on public.support_threads;
create policy "Support staff can read support threads"
  on public.support_threads for select to authenticated
  using (public.has_hearttalk_admin_permission('support.manage'));

-- User sends a message without a subject. If no open thread exists, create
-- one with the safe default subject "Support chat". Existing history is kept.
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
begin
  if v_user is null then
    raise exception 'Authentication required';
  end if;
  if char_length(v_message) < 1 or char_length(v_message) > 4000 then
    raise exception 'Message must be 1 to 4000 characters';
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

-- Mark admin replies as read by the thread owner.
create or replace function public.hearttalk_mark_support_read(p_thread_id uuid)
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
  if not exists (
    select 1 from public.support_threads t
    where t.id = p_thread_id and t.user_id = v_user
  ) then
    raise exception 'Support conversation not found';
  end if;

  update public.support_messages
  set user_read_at = now()
  where thread_id = p_thread_id
    and sender_role = 'admin'
    and user_read_at is null;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke all on function public.hearttalk_mark_support_read(uuid) from public, anon;
grant execute on function public.hearttalk_mark_support_read(uuid) to authenticated;

-- Admin marks customer messages as read. Uses the existing support.manage permission.
create or replace function public.admin_mark_support_read(p_thread_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer := 0;
begin
  if auth.uid() is null or not public.has_hearttalk_admin_permission('support.manage') then
    raise exception 'Support permission required';
  end if;
  if not exists (select 1 from public.support_threads t where t.id = p_thread_id) then
    raise exception 'Support conversation not found';
  end if;

  update public.support_messages
  set admin_read_at = now()
  where thread_id = p_thread_id
    and sender_role = 'user'
    and admin_read_at is null;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke all on function public.admin_mark_support_read(uuid) from public, anon;
grant execute on function public.admin_mark_support_read(uuid) to authenticated;

-- Preserve every existing inbox field and add read markers to each message.
create or replace function public.admin_get_support_inbox()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if auth.uid() is null or not public.has_hearttalk_admin_permission('support.manage') then
    raise exception 'Support permission required';
  end if;
  select coalesce(jsonb_agg(x), '[]'::jsonb) into v_result from (
    select jsonb_build_object(
      'thread_id', t.id,
      'user_id', t.user_id,
      'subject', t.subject,
      'status', t.status,
      'created_at', t.created_at,
      'updated_at', t.updated_at,
      'email', u.email,
      'display_name', p.display_name,
      'username', p.username,
      'messages', coalesce((
        select jsonb_agg(jsonb_build_object(
          'id', m.id,
          'sender_role', m.sender_role,
          'message', m.message,
          'created_at', m.created_at,
          'user_read_at', m.user_read_at,
          'admin_read_at', m.admin_read_at
        ) order by m.created_at)
        from public.support_messages m
        where m.thread_id = t.id
      ), '[]'::jsonb)
    ) x
    from public.support_threads t
    left join auth.users u on u.id = t.user_id
    left join public.profiles p on p.id = t.user_id
    order by t.updated_at desc
    limit 100
  ) q;
  return v_result;
end;
$$;
revoke all on function public.admin_get_support_inbox() from public, anon;
grant execute on function public.admin_get_support_inbox() to authenticated;

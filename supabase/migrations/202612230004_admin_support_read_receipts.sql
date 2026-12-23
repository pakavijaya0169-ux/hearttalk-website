-- Additive admin read receipts for the existing HeartTalk support inbox.
-- Existing customer conversations and message rows are preserved.
alter table public.support_messages
  add column if not exists admin_read_at timestamptz;

create index if not exists support_messages_admin_unread_idx
  on public.support_messages(thread_id, created_at)
  where sender_role = 'user' and admin_read_at is null;

create or replace function public.admin_get_support_team_inbox(p_gender text default 'all')
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_result jsonb;
begin
  if auth.uid() is null or not public.has_hearttalk_admin_permission('support.manage') then
    raise exception 'Support permission required';
  end if;
  if p_gender not in ('all','male','female') then
    raise exception 'Invalid gender queue';
  end if;

  select coalesce(jsonb_agg(x order by x->>'updated_at' desc),'[]'::jsonb)
    into v_result
  from (
    select jsonb_build_object(
      'thread_id',t.id,
      'user_id',t.user_id,
      'subject',t.subject,
      'status',t.status,
      'created_at',t.created_at,
      'updated_at',t.updated_at,
      'email',u.email,
      'display_name',p.display_name,
      'username',p.username,
      'gender',lower(coalesce(p.gender,'unknown')),
      'assigned_to',meta.assigned_to,
      'assigned_email',assignee.email,
      'priority',coalesce(meta.priority,'normal'),
      'last_customer_at',lasts.last_customer_at,
      'last_admin_at',lasts.last_admin_at,
      'unread_count',coalesce(unread.count,0),
      'unread',coalesce(unread.count,0)>0,
      'sla_state',case
        when lasts.last_customer_at is null
          or lasts.last_customer_at<=coalesce(lasts.last_admin_at,'-infinity'::timestamptz) then 'responded'
        when now()>lasts.last_customer_at+interval '4 hours' then 'overdue'
        when now()>lasts.last_customer_at+interval '3 hours' then 'at_risk'
        else 'on_track'
      end,
      'messages',coalesce((
        select jsonb_agg(jsonb_build_object(
          'id',m.id,
          'sender_role',m.sender_role,
          'message',m.message,
          'created_at',m.created_at,
          'admin_read_at',m.admin_read_at
        ) order by m.created_at)
        from public.support_messages m where m.thread_id=t.id
      ),'[]'::jsonb),
      'internal_notes',coalesce((
        select jsonb_agg(jsonb_build_object(
          'id',n.id,'note',n.note,'author_id',n.author_id,
          'author_email',author.email,'created_at',n.created_at
        ) order by n.created_at desc)
        from public.hearttalk_support_internal_notes n
        left join auth.users author on author.id=n.author_id
        where n.thread_id=t.id
      ),'[]'::jsonb)
    ) as x
    from public.support_threads t
    left join public.profiles p on p.id=t.user_id
    left join auth.users u on u.id=t.user_id
    left join public.hearttalk_support_thread_admin_meta meta on meta.thread_id=t.id
    left join auth.users assignee on assignee.id=meta.assigned_to
    left join lateral (
      select
        max(m.created_at) filter(where m.sender_role='user') as last_customer_at,
        max(m.created_at) filter(where m.sender_role='admin') as last_admin_at
      from public.support_messages m where m.thread_id=t.id
    ) lasts on true
    left join lateral (
      select count(*)::integer as count
      from public.support_messages m
      where m.thread_id=t.id and m.sender_role='user' and m.admin_read_at is null
    ) unread on true
    where p_gender='all' or lower(coalesce(p.gender,'unknown'))=p_gender
    order by t.updated_at desc
    limit 200
  ) q;
  return v_result;
end;
$$;

create or replace function public.admin_mark_support_thread_read(p_thread_id uuid)
returns integer
language plpgsql
security definer
set search_path=''
as $$
declare
  v_count integer;
begin
  if auth.uid() is null or not public.has_hearttalk_admin_permission('support.manage') then
    raise exception 'Support permission required';
  end if;
  if not exists(select 1 from public.support_threads where id=p_thread_id) then
    raise exception 'Support conversation not found';
  end if;

  update public.support_messages
     set admin_read_at=now()
   where thread_id=p_thread_id
     and sender_role='user'
     and admin_read_at is null;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

revoke all on function public.admin_get_support_team_inbox(text) from public,anon;
revoke all on function public.admin_mark_support_thread_read(uuid) from public,anon;
grant execute on function public.admin_get_support_team_inbox(text) to authenticated;
grant execute on function public.admin_mark_support_thread_read(uuid) to authenticated;

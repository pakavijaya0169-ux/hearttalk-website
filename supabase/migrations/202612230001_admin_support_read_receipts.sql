-- Additive admin read receipts for the existing HeartTalk support inbox.
-- Does not delete or rewrite existing support messages or user data.
alter table public.support_messages
 add column if not exists admin_read_at timestamptz;

create index if not exists support_messages_unread_by_thread_idx
 on public.support_messages(thread_id, created_at)
 where sender_role='user' and admin_read_at is null;

create or replace function public.admin_get_support_inbox()
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_result jsonb;
begin
 if auth.uid() is null or not public.is_hearttalk_admin() then
  raise exception 'Admin access required';
 end if;
 select coalesce(jsonb_agg(x),'[]'::jsonb) into v_result from (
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
   'gender',coalesce(to_jsonb(p)->>'gender',to_jsonb(p)->>'user_gender'),
   'messages',coalesce((
    select jsonb_agg(jsonb_build_object(
     'id',m.id,
     'sender_role',m.sender_role,
     'message',m.message,
     'created_at',m.created_at,
     'admin_read_at',m.admin_read_at
    ) order by m.created_at)
    from public.support_messages m where m.thread_id=t.id
   ),'[]'::jsonb)
  ) x
  from public.support_threads t
  left join auth.users u on u.id=t.user_id
  left join public.profiles p on p.id=t.user_id
  order by t.updated_at desc limit 100
 ) q;
 return v_result;
end; $$;

revoke all on function public.admin_get_support_inbox() from public,anon;
grant execute on function public.admin_get_support_inbox() to authenticated;

create or replace function public.admin_mark_support_thread_read(p_thread_id uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare v_count integer;
begin
 if auth.uid() is null or not public.is_hearttalk_admin() then
  raise exception 'Admin access required';
 end if;
 update public.support_messages
 set admin_read_at=now()
 where thread_id=p_thread_id
   and sender_role='user'
   and admin_read_at is null;
 get diagnostics v_count = row_count;
 if not exists(select 1 from public.support_threads where id=p_thread_id) then
  raise exception 'Support conversation not found';
 end if;
 return v_count;
end; $$;

revoke all on function public.admin_mark_support_thread_read(uuid) from public,anon;
grant execute on function public.admin_mark_support_thread_read(uuid) to authenticated;

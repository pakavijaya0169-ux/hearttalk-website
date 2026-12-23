-- Support operations upgrade: priority, SLA visibility, staff directory and saved replies.
-- Additive only; existing conversations and messages remain intact.
alter table public.hearttalk_support_thread_admin_meta
  add column if not exists priority text not null default 'normal'
    check (priority in ('low','normal','high','urgent')),
  add column if not exists last_admin_seen_at timestamptz;

create table if not exists public.hearttalk_support_saved_replies (
  id uuid primary key default gen_random_uuid(),
  title text not null check (char_length(trim(title)) between 2 and 80),
  body text not null check (char_length(trim(body)) between 2 and 2000),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.hearttalk_support_saved_replies enable row level security;
revoke all on public.hearttalk_support_saved_replies from public,anon,authenticated;

insert into public.hearttalk_support_saved_replies(title,body)
select seed.title,seed.body from (values
 ('Greeting','Hello! Thank you for contacting HeartTalk Support. We are checking your request and will update you shortly.'),
 ('Need more details','Could you please share a little more detail about the issue, along with the approximate time it happened? Please do not share your password or OTP.'),
 ('Payment review','We are reviewing the payment status. Please do not make another payment until we confirm the transaction result.'),
 ('Resolved','We have completed the review and applied the necessary update. Please sign in again and check whether the issue is resolved.')
) as seed(title,body)
where not exists(select 1 from public.hearttalk_support_saved_replies r where r.title=seed.title);

create or replace function public.admin_get_support_team_inbox(p_gender text default 'all')
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_result jsonb;
begin
 if auth.uid() is null or not public.has_hearttalk_admin_permission('support.manage') then
   raise exception 'Support permission required';
 end if;
 if p_gender not in ('all','male','female') then raise exception 'Invalid gender queue'; end if;
 select coalesce(jsonb_agg(x order by x->>'updated_at' desc),'[]'::jsonb) into v_result
 from (
  select jsonb_build_object(
   'thread_id',t.id,'user_id',t.user_id,'subject',t.subject,'status',t.status,
   'created_at',t.created_at,'updated_at',t.updated_at,
   'email',u.email,'display_name',p.display_name,'username',p.username,
   'gender',lower(coalesce(p.gender,'unknown')),
   'assigned_to',meta.assigned_to,'assigned_email',assignee.email,
   'priority',coalesce(meta.priority,'normal'),
   'last_customer_at',lasts.last_customer_at,'last_admin_at',lasts.last_admin_at,
   'unread',coalesce(lasts.last_customer_at>coalesce(lasts.last_admin_at,'-infinity'::timestamptz),false),
   'sla_state',case
      when lasts.last_customer_at is null or lasts.last_customer_at<=coalesce(lasts.last_admin_at,'-infinity'::timestamptz) then 'responded'
      when now()>lasts.last_customer_at+interval '4 hours' then 'overdue'
      when now()>lasts.last_customer_at+interval '3 hours' then 'at_risk'
      else 'on_track' end,
   'messages',coalesce((select jsonb_agg(jsonb_build_object(
      'id',m.id,'sender_role',m.sender_role,'message',m.message,'created_at',m.created_at
    ) order by m.created_at) from public.support_messages m where m.thread_id=t.id),'[]'::jsonb),
   'internal_notes',coalesce((select jsonb_agg(jsonb_build_object(
      'id',n.id,'note',n.note,'author_id',n.author_id,'author_email',author.email,'created_at',n.created_at
    ) order by n.created_at desc) from public.hearttalk_support_internal_notes n
      left join auth.users author on author.id=n.author_id where n.thread_id=t.id),'[]'::jsonb)
  ) as x
  from public.support_threads t
  left join public.profiles p on p.id=t.user_id
  left join auth.users u on u.id=t.user_id
  left join public.hearttalk_support_thread_admin_meta meta on meta.thread_id=t.id
  left join auth.users assignee on assignee.id=meta.assigned_to
  left join lateral (
    select max(m.created_at) filter(where m.sender_role='user') as last_customer_at,
           max(m.created_at) filter(where m.sender_role='admin') as last_admin_at
    from public.support_messages m where m.thread_id=t.id
  ) lasts on true
  where p_gender='all' or lower(coalesce(p.gender,'unknown'))=p_gender
  order by t.updated_at desc limit 200
 ) q;
 return v_result;
end; $$;

create or replace function public.admin_get_support_staff()
returns jsonb language sql security definer set search_path=''
as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',u.id,'email',u.email,'role',
   case when exists(select 1 from public.hearttalk_user_roles r where r.user_id=u.id and r.role='admin')
        then 'admin' else 'support' end) order by u.email),'[]'::jsonb)
 from auth.users u
 where public.has_hearttalk_admin_permission('support.manage') and (
   exists(select 1 from public.hearttalk_user_roles r where r.user_id=u.id and r.role='admin')
   or exists(select 1 from public.hearttalk_admin_staff_roles s where s.user_id=u.id and s.staff_role='support')
 );
$$;

create or replace function public.admin_get_support_saved_replies()
returns jsonb language sql security definer set search_path=''
as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',id,'title',title,'body',body) order by title),'[]'::jsonb)
 from public.hearttalk_support_saved_replies
 where public.has_hearttalk_admin_permission('support.manage');
$$;

create or replace function public.admin_save_support_saved_reply(p_title text,p_body text)
returns uuid language plpgsql security definer set search_path=''
as $$
declare v_id uuid;
begin
 if auth.uid() is null or not public.has_hearttalk_admin_permission('support.manage') then
  raise exception 'Support permission required';
 end if;
 if char_length(trim(coalesce(p_title,''))) not between 2 and 80
    or char_length(trim(coalesce(p_body,''))) not between 2 and 2000 then
  raise exception 'Saved reply title or message length is invalid';
 end if;
 insert into public.hearttalk_support_saved_replies(title,body,created_by)
 values(trim(p_title),trim(p_body),auth.uid()) returning id into v_id;
 return v_id;
end; $$;

create or replace function public.admin_set_support_priority(p_thread_id uuid,p_priority text)
returns boolean language plpgsql security definer set search_path=''
as $$
begin
 if auth.uid() is null or not public.has_hearttalk_admin_permission('support.manage') then
  raise exception 'Support permission required';
 end if;
 if p_priority not in ('low','normal','high','urgent') then raise exception 'Invalid priority'; end if;
 if not exists(select 1 from public.support_threads where id=p_thread_id) then
  raise exception 'Support conversation not found';
 end if;
 insert into public.hearttalk_support_thread_admin_meta(thread_id,priority,updated_by,updated_at)
 values(p_thread_id,p_priority,auth.uid(),now())
 on conflict(thread_id) do update set priority=excluded.priority,updated_by=auth.uid(),updated_at=now();
 insert into public.hearttalk_admin_audit_log(admin_user_id,action,target_type,target_id,details)
 values(auth.uid(),'support_priority_changed','support_thread',p_thread_id::text,jsonb_build_object('priority',p_priority));
 return true;
end; $$;

revoke all on function public.admin_get_support_team_inbox(text) from public,anon;
revoke all on function public.admin_get_support_staff() from public,anon;
revoke all on function public.admin_get_support_saved_replies() from public,anon;
revoke all on function public.admin_save_support_saved_reply(text,text) from public,anon;
revoke all on function public.admin_set_support_priority(uuid,text) from public,anon;
grant execute on function public.admin_get_support_team_inbox(text) to authenticated;
grant execute on function public.admin_get_support_staff() to authenticated;
grant execute on function public.admin_get_support_saved_replies() to authenticated;
grant execute on function public.admin_save_support_saved_reply(text,text) to authenticated;
grant execute on function public.admin_set_support_priority(uuid,text) to authenticated;

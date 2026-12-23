-- Enforce gender-separated support queues on the server, not only in the UI.
-- Super Admins can access both queues. Support staff must be explicitly assigned Male or Female.
create table if not exists public.hearttalk_support_staff_queue_access (
  user_id uuid not null references auth.users(id) on delete cascade,
  gender text not null check (gender in ('male','female')),
  assigned_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key(user_id,gender)
);
alter table public.hearttalk_support_staff_queue_access enable row level security;
revoke all on public.hearttalk_support_staff_queue_access from public,anon,authenticated;

create or replace function public.admin_can_access_support_thread(p_thread_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path=''
as $$
declare
  v_gender text;
  v_uid uuid := auth.uid();
begin
  if v_uid is null or not public.has_hearttalk_admin_permission('support.manage') then
    return false;
  end if;
  if exists(select 1 from public.hearttalk_user_roles r where r.user_id=v_uid and r.role='admin') then
    return true;
  end if;
  select lower(coalesce(p.gender,'unknown')) into v_gender
    from public.support_threads t
    left join public.profiles p on p.id=t.user_id
   where t.id=p_thread_id;
  if v_gender not in ('male','female') then return false; end if;
  return exists(
    select 1 from public.hearttalk_support_staff_queue_access a
    where a.user_id=v_uid and a.gender=v_gender
  );
end;
$$;

create or replace function public.admin_get_my_support_queue_access()
returns jsonb
language plpgsql
security definer
set search_path=''
as $
declare v_result jsonb; v_is_admin boolean;
begin
  if auth.uid() is null or not public.has_hearttalk_admin_permission('support.manage') then
    raise exception 'Support permission required';
  end if;
  select exists(select 1 from public.hearttalk_user_roles r where r.user_id=auth.uid() and r.role='admin') into v_is_admin;
  if v_is_admin then return '["all","male","female"]'::jsonb; end if;
  select coalesce(jsonb_agg(a.gender order by a.gender),'[]'::jsonb) into v_result
  from public.hearttalk_support_staff_queue_access a where a.user_id=auth.uid();
  return v_result;
end;
$;

create or replace function public.admin_get_support_queue_access()
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare v_result jsonb;
begin
  if auth.uid() is null or not exists(
    select 1 from public.hearttalk_user_roles r where r.user_id=auth.uid() and r.role='admin'
  ) then raise exception 'Super Admin access required'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'user_id',u.id,'email',u.email,'gender',a.gender,'created_at',a.created_at
  ) order by u.email,a.gender),'[]'::jsonb)
  into v_result
  from public.hearttalk_support_staff_queue_access a
  join auth.users u on u.id=a.user_id;
  return v_result;
end;
$$;

create or replace function public.admin_set_support_queue_access(p_user_id uuid,p_gender text,p_enabled boolean)
returns boolean
language plpgsql
security definer
set search_path=''
as $$
begin
  if auth.uid() is null or not exists(
    select 1 from public.hearttalk_user_roles r where r.user_id=auth.uid() and r.role='admin'
  ) then raise exception 'Super Admin access required'; end if;
  if p_gender not in ('male','female') then raise exception 'Invalid support queue'; end if;
  if not exists(
    select 1 from public.hearttalk_admin_staff_roles s
    where s.user_id=p_user_id and s.staff_role='support'
  ) then raise exception 'User must first be assigned the Support staff role'; end if;
  if p_enabled then
    insert into public.hearttalk_support_staff_queue_access(user_id,gender,assigned_by)
    values(p_user_id,p_gender,auth.uid())
    on conflict(user_id,gender) do update set assigned_by=auth.uid(),created_at=now();
  else
    delete from public.hearttalk_support_staff_queue_access
    where user_id=p_user_id and gender=p_gender;
  end if;
  insert into public.hearttalk_admin_audit_log(admin_user_id,action,target_type,target_id,details)
  values(auth.uid(),'support_queue_access_changed','support_staff',p_user_id::text,
    jsonb_build_object('gender',p_gender,'enabled',p_enabled));
  return true;
end;
$$;

create or replace function public.admin_get_support_staff()
returns jsonb
language plpgsql
security definer
set search_path=''
as $
declare v_result jsonb; v_is_admin boolean;
begin
  if auth.uid() is null or not public.has_hearttalk_admin_permission('support.manage') then
    raise exception 'Support permission required';
  end if;
  select exists(select 1 from public.hearttalk_user_roles r where r.user_id=auth.uid() and r.role='admin') into v_is_admin;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',u.id,'email',u.email,
    'role',case when exists(select 1 from public.hearttalk_user_roles r where r.user_id=u.id and r.role='admin')
      then 'admin' else 'support' end
  ) order by u.email),'[]'::jsonb)
  into v_result
  from auth.users u
  where (
    exists(select 1 from public.hearttalk_user_roles r where r.user_id=u.id and r.role='admin')
    or exists(select 1 from public.hearttalk_admin_staff_roles s where s.user_id=u.id and s.staff_role='support')
  )
  and (
    v_is_admin
    or exists(
      select 1
      from public.hearttalk_support_staff_queue_access mine
      join public.hearttalk_support_staff_queue_access theirs on theirs.gender=mine.gender
      where mine.user_id=auth.uid() and theirs.user_id=u.id
    )
  );
  return v_result;
end;
$;

create or replace function public.admin_get_support_team_inbox(p_gender text default 'all')
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare v_result jsonb; v_is_admin boolean;
begin
  if auth.uid() is null or not public.has_hearttalk_admin_permission('support.manage') then
    raise exception 'Support permission required';
  end if;
  if p_gender not in ('all','male','female') then raise exception 'Invalid gender queue'; end if;
  select exists(select 1 from public.hearttalk_user_roles r where r.user_id=auth.uid() and r.role='admin') into v_is_admin;
  if p_gender='all' and not v_is_admin then raise exception 'Only Super Admin can view all support queues'; end if;
  if p_gender<>'all' and not v_is_admin and not exists(
    select 1 from public.hearttalk_support_staff_queue_access a where a.user_id=auth.uid() and a.gender=p_gender
  ) then raise exception 'You are not assigned to this support queue'; end if;

  select coalesce(jsonb_agg(x order by x->>'updated_at' desc),'[]'::jsonb) into v_result
  from (
    select jsonb_build_object(
      'thread_id',t.id,'user_id',t.user_id,'subject',t.subject,'status',t.status,
      'created_at',t.created_at,'updated_at',t.updated_at,
      'email',u.email,'display_name',p.display_name,'username',p.username,
      'gender',lower(coalesce(p.gender,'unknown')),
      'assigned_to',meta.assigned_to,'assigned_email',assignee.email,
      'priority',coalesce(meta.priority,'normal'),
      'category',coalesce(meta.category,'general'),
      'last_customer_at',lasts.last_customer_at,'last_admin_at',lasts.last_admin_at,
      'unread_count',coalesce(unread.count,0),'unread',coalesce(unread.count,0)>0,
      'sla_state',case
        when lasts.last_customer_at is null or lasts.last_customer_at<=coalesce(lasts.last_admin_at,'-infinity'::timestamptz) then 'responded'
        when now()>lasts.last_customer_at+interval '4 hours' then 'overdue'
        when now()>lasts.last_customer_at+interval '3 hours' then 'at_risk'
        else 'on_track' end,
      'messages',coalesce((select jsonb_agg(jsonb_build_object(
        'id',m.id,'sender_role',m.sender_role,'message',m.message,'created_at',m.created_at,'admin_read_at',m.admin_read_at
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
    left join lateral (
      select count(*)::integer as count from public.support_messages m
      where m.thread_id=t.id and m.sender_role='user' and m.admin_read_at is null
    ) unread on true
    where p_gender='all' or lower(coalesce(p.gender,'unknown'))=p_gender
    order by t.updated_at desc limit 200
  ) q;
  return v_result;
end;
$$;

create or replace function public.admin_assign_support_thread(p_thread_id uuid,p_assigned_to uuid)
returns boolean
language plpgsql
security definer
set search_path=''
as $$
declare v_gender text;
begin
  if not public.admin_can_access_support_thread(p_thread_id) then raise exception 'Support queue access required'; end if;
  select lower(coalesce(p.gender,'unknown')) into v_gender
  from public.support_threads t left join public.profiles p on p.id=t.user_id where t.id=p_thread_id;
  if p_assigned_to is not null and not (
    exists(select 1 from public.hearttalk_user_roles r where r.user_id=p_assigned_to and r.role='admin')
    or exists(select 1 from public.hearttalk_admin_staff_roles s join public.hearttalk_support_staff_queue_access a on a.user_id=s.user_id
      where s.user_id=p_assigned_to and s.staff_role='support' and a.gender=v_gender)
  ) then raise exception 'Assignee is not authorized for this customer gender queue'; end if;
  insert into public.hearttalk_support_thread_admin_meta(thread_id,assigned_to,updated_by,updated_at)
  values(p_thread_id,p_assigned_to,auth.uid(),now())
  on conflict(thread_id) do update set assigned_to=excluded.assigned_to,updated_by=auth.uid(),updated_at=now();
  insert into public.hearttalk_admin_audit_log(admin_user_id,action,target_type,target_id,details)
  values(auth.uid(),'support_thread_assigned','support_thread',p_thread_id::text,jsonb_build_object('assigned_to',p_assigned_to));
  return true;
end;
$$;

create or replace function public.admin_add_support_internal_note(p_thread_id uuid,p_note text)
returns bigint
language plpgsql
security definer
set search_path=''
as $$
declare v_id bigint;
begin
  if not public.admin_can_access_support_thread(p_thread_id) then raise exception 'Support queue access required'; end if;
  if p_note is null or char_length(trim(p_note))<1 or char_length(p_note)>2000 then
    raise exception 'Internal note must be 1 to 2000 characters';
  end if;
  insert into public.hearttalk_support_internal_notes(thread_id,author_id,note)
  values(p_thread_id,auth.uid(),trim(p_note)) returning id into v_id;
  insert into public.hearttalk_admin_audit_log(admin_user_id,action,target_type,target_id,details)
  values(auth.uid(),'support_internal_note_added','support_thread',p_thread_id::text,
    jsonb_build_object('note_length',char_length(trim(p_note))));
  return v_id;
end;
$$;

create or replace function public.admin_set_support_priority(p_thread_id uuid,p_priority text)
returns boolean
language plpgsql
security definer
set search_path=''
as $$
begin
  if not public.admin_can_access_support_thread(p_thread_id) then raise exception 'Support queue access required'; end if;
  if p_priority not in ('low','normal','high','urgent') then raise exception 'Invalid priority'; end if;
  insert into public.hearttalk_support_thread_admin_meta(thread_id,priority,updated_by,updated_at)
  values(p_thread_id,p_priority,auth.uid(),now())
  on conflict(thread_id) do update set priority=excluded.priority,updated_by=auth.uid(),updated_at=now();
  insert into public.hearttalk_admin_audit_log(admin_user_id,action,target_type,target_id,details)
  values(auth.uid(),'support_priority_changed','support_thread',p_thread_id::text,jsonb_build_object('priority',p_priority));
  return true;
end;
$$;

create or replace function public.admin_set_support_category(p_thread_id uuid,p_category text)
returns boolean
language plpgsql
security definer
set search_path=''
as $
begin
  if not public.admin_can_access_support_thread(p_thread_id) then
    raise exception 'Support queue access required';
  end if;
  if p_category not in ('general','account','payments','coins','calls','host','withdrawals','safety','technical') then
    raise exception 'Invalid support category';
  end if;
  insert into public.hearttalk_support_thread_admin_meta(thread_id,category,updated_by,updated_at)
  values(p_thread_id,p_category,auth.uid(),now())
  on conflict(thread_id) do update set category=excluded.category,updated_by=auth.uid(),updated_at=now();
  insert into public.hearttalk_admin_audit_log(admin_user_id,action,target_type,target_id,details)
  values(auth.uid(),'support_category_changed','support_thread',p_thread_id::text,jsonb_build_object('category',p_category));
  return true;
end;
$;

create or replace function public.admin_mark_support_thread_read(p_thread_id uuid)
returns integer
language plpgsql
security definer
set search_path=''
as $$
declare v_count integer;
begin
  if not public.admin_can_access_support_thread(p_thread_id) then raise exception 'Support queue access required'; end if;
  update public.support_messages set admin_read_at=now()
  where thread_id=p_thread_id and sender_role='user' and admin_read_at is null;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

create or replace function public.admin_reply_support_thread(p_thread_id uuid,p_message text)
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare v_admin uuid:=auth.uid(); v_status text;
begin
  if v_admin is null or not public.admin_can_access_support_thread(p_thread_id) then
    raise exception 'Support queue access required';
  end if;
  if p_message is null or char_length(trim(p_message))<1 or char_length(p_message)>4000 then
    raise exception 'Reply must be 1 to 4000 characters';
  end if;
  select status into v_status from public.support_threads where id=p_thread_id for update;
  if not found then raise exception 'Support conversation not found'; end if;
  if v_status='closed' then raise exception 'This support conversation is closed'; end if;
  insert into public.support_messages(thread_id,sender_id,sender_role,message)
  values(p_thread_id,v_admin,'admin',trim(p_message));
  update public.support_threads set status='answered',updated_at=now() where id=p_thread_id;
  insert into public.hearttalk_admin_audit_log(admin_user_id,action,target_type,target_id,details)
  values(v_admin,'support_reply_sent','support_thread',p_thread_id::text,
    jsonb_build_object('message_length',char_length(trim(p_message))));
  return jsonb_build_object('success',true);
end;
$$;

create or replace function public.admin_set_support_status(p_thread_id uuid,p_status text)
returns boolean
language plpgsql
security definer
set search_path=''
as $$
declare v_old_status text;
begin
  if not public.admin_can_access_support_thread(p_thread_id) then raise exception 'Support queue access required'; end if;
  if p_status not in ('open','answered','closed') then raise exception 'Invalid support status'; end if;
  select status into v_old_status from public.support_threads where id=p_thread_id for update;
  if not found then raise exception 'Support conversation not found'; end if;
  update public.support_threads set status=p_status,updated_at=now() where id=p_thread_id;
  insert into public.hearttalk_admin_audit_log(admin_user_id,action,target_type,target_id,details)
  values(auth.uid(),'support_status_changed','support_thread',p_thread_id::text,
    jsonb_build_object('from',v_old_status,'to',p_status));
  return true;
end;
$$;

revoke all on function public.admin_can_access_support_thread(uuid) from public,anon;
revoke all on function public.admin_get_my_support_queue_access() from public,anon;
revoke all on function public.admin_get_support_queue_access() from public,anon;
revoke all on function public.admin_set_support_queue_access(uuid,text,boolean) from public,anon;
grant execute on function public.admin_can_access_support_thread(uuid) to authenticated;
grant execute on function public.admin_get_my_support_queue_access() to authenticated;
grant execute on function public.admin_get_support_queue_access() to authenticated;
grant execute on function public.admin_set_support_queue_access(uuid,text,boolean) to authenticated;
grant execute on function public.admin_get_support_staff() to authenticated;
grant execute on function public.admin_get_support_team_inbox(text) to authenticated;
grant execute on function public.admin_assign_support_thread(uuid,uuid) to authenticated;
grant execute on function public.admin_add_support_internal_note(uuid,text) to authenticated;
grant execute on function public.admin_set_support_priority(uuid,text) to authenticated;
grant execute on function public.admin_set_support_category(uuid,text) to authenticated;
grant execute on function public.admin_mark_support_thread_read(uuid) to authenticated;
grant execute on function public.admin_reply_support_thread(uuid,text) to authenticated;
grant execute on function public.admin_set_support_status(uuid,text) to authenticated;

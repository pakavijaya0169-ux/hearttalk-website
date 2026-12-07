-- Female user onboarding selfie verification (separate from Host applications).
-- Uses the existing private host-verification bucket; no existing Host rows/history are changed.

create table if not exists public.female_user_verifications (
  user_id uuid primary key references auth.users(id) on delete cascade,
  storage_object_path text not null,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references auth.users(id),
  review_note text,
  constraint female_user_verifications_path_owner check (
    storage_object_path like user_id::text || '/female-user-selfie/%'
  )
);

alter table public.female_user_verifications enable row level security;
revoke all on public.female_user_verifications from anon, authenticated;
grant select on public.female_user_verifications to authenticated;

drop policy if exists female_user_verifications_select_self_or_admin on public.female_user_verifications;
create policy female_user_verifications_select_self_or_admin
on public.female_user_verifications for select to authenticated
using (user_id = auth.uid() or public.is_hearttalk_admin());

-- Storage objects remain private. This additive policy permits only an eligible
-- adult female to upload under her own dedicated folder; admins can read for review.
drop policy if exists female_user_selfie_upload on storage.objects;
create policy female_user_selfie_upload
on storage.objects for insert to authenticated
with check (
  bucket_id = 'host-verification'
  and (storage.foldername(name))[1] = auth.uid()::text
  and (storage.foldername(name))[2] = 'female-user-selfie'
  and exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and lower(coalesce(p.gender,'')) = 'female'
      and p.age >= 18
      and p.account_status = 'active'
  )
);

drop policy if exists female_user_selfie_read_self_or_admin on storage.objects;
create policy female_user_selfie_read_self_or_admin
on storage.objects for select to authenticated
using (
  bucket_id = 'host-verification'
  and (storage.foldername(name))[2] = 'female-user-selfie'
  and (
    (storage.foldername(name))[1] = auth.uid()::text
    or public.is_hearttalk_admin()
  )
);

create or replace function public.submit_female_user_verification(p_storage_object_path text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_gender text;
  v_age integer;
  v_account_status text;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;

  select lower(coalesce(p.gender,'')), p.age, p.account_status
    into v_gender, v_age, v_account_status
  from public.profiles p where p.id = auth.uid();

  if not found then raise exception 'Profile not found'; end if;
  if v_gender <> 'female' or v_age is null or v_age < 18 then
    raise exception 'Female verification is available only to adult accounts';
  end if;
  if v_account_status <> 'active' then raise exception 'Account is not active'; end if;
  if p_storage_object_path is null
     or p_storage_object_path not like auth.uid()::text || '/female-user-selfie/%' then
    raise exception 'Invalid private selfie path';
  end if;
  if not exists (
    select 1 from storage.objects o
    where o.bucket_id = 'host-verification' and o.name = p_storage_object_path
  ) then raise exception 'Uploaded selfie video not found'; end if;

  insert into public.female_user_verifications(user_id, storage_object_path, status, submitted_at, reviewed_at, reviewed_by, review_note)
  values(auth.uid(), p_storage_object_path, 'pending', now(), null, null, null)
  on conflict(user_id) do update
    set storage_object_path = excluded.storage_object_path,
        status = 'pending',
        submitted_at = now(),
        reviewed_at = null,
        reviewed_by = null,
        review_note = null
    where public.female_user_verifications.status = 'rejected';

  if not found then
    if exists (select 1 from public.female_user_verifications v where v.user_id=auth.uid() and v.status in ('pending','approved')) then
      raise exception 'Selfie verification is already submitted or approved';
    end if;
  end if;
  return true;
end;
$function$;

revoke all on function public.submit_female_user_verification(text) from public, anon;
grant execute on function public.submit_female_user_verification(text) to authenticated;

create or replace function public.admin_list_female_user_verification_queue()
returns table (
  user_id uuid,
  display_name text,
  username text,
  age integer,
  status text,
  storage_object_path text,
  submitted_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is null or not public.is_hearttalk_admin() then
    raise exception 'Admin access required';
  end if;
  return query
  select v.user_id, p.display_name, p.username, p.age, v.status, v.storage_object_path, v.submitted_at
  from public.female_user_verifications v
  join public.profiles p on p.id=v.user_id
  where v.status='pending'
  order by v.submitted_at asc;
end;
$function$;

revoke all on function public.admin_list_female_user_verification_queue() from public, anon;
grant execute on function public.admin_list_female_user_verification_queue() to authenticated;

create or replace function public.admin_review_female_user_verification(
  p_user_id uuid,
  p_decision text,
  p_review_note text default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_gender text;
  v_age integer;
begin
  if auth.uid() is null or not public.is_hearttalk_admin() then
    raise exception 'Admin access required';
  end if;
  if p_decision not in ('approved','rejected') then
    raise exception 'Decision must be approved or rejected';
  end if;

  update public.female_user_verifications
  set status=p_decision, reviewed_at=now(), reviewed_by=auth.uid(),
      review_note=left(coalesce(p_review_note,''),1000)
  where user_id=p_user_id and status='pending';
  if not found then raise exception 'Pending female user verification not found'; end if;

  select lower(coalesce(p.gender,'')), p.age into v_gender, v_age
  from public.profiles p where p.id=p_user_id;

  if p_decision='approved' then
    if v_gender <> 'female' or v_age is null or v_age < 18 then
      raise exception 'User no longer meets adult female eligibility';
    end if;
    insert into public.hosts(user_id,host_status,approved_at,approved_by)
    values(p_user_id,'active',now(),auth.uid())
    on conflict(user_id) do update
      set host_status='active', approved_at=now(), approved_by=auth.uid(), updated_at=now();
  end if;

  insert into public.hearttalk_admin_audit_log(admin_user_id,action,target_type,target_id,details)
  values(auth.uid(),'female_user_verification_'||p_decision,'female_user_verification',p_user_id::text,
    jsonb_build_object('review_note',left(coalesce(p_review_note,''),1000)));
  return true;
end;
$function$;

revoke all on function public.admin_review_female_user_verification(uuid,text,text) from public, anon;
grant execute on function public.admin_review_female_user_verification(uuid,text,text) to authenticated;

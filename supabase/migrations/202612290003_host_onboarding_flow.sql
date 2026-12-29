-- HeartTalk Host onboarding flow alignment.
-- Additive migration. Reuses host_applications, hosts and host_kyc_documents.
-- Preserves existing users, applications, selfie rows, wallets, withdrawals and history.

-- ---------------------------------------------------------------------------
-- Host application submission: one application per user. Rejected applicants
-- may apply again; pending/approved applicants cannot create duplicates.
-- Female-only, adult and active account checks are unchanged.
-- ---------------------------------------------------------------------------
create or replace function public.submit_host_application(
  p_preferred_language text default 'te',
  p_intro text default ''
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_gender text;
  v_age integer;
  v_account_status text;
  v_existing public.host_applications%rowtype;
  v_application_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required';
  end if;

  select lower(coalesce(p.gender,'')), p.age, p.account_status
    into v_gender, v_age, v_account_status
  from public.profiles p
  where p.id = auth.uid();

  if not found then raise exception 'Profile not found'; end if;
  if v_gender <> 'female' then raise exception 'Only eligible female profiles can apply for official hosting'; end if;
  if v_age is null or v_age < 18 then raise exception 'Applicants must be at least 18 years old'; end if;
  if v_account_status <> 'active' then raise exception 'Account is not active'; end if;
  if p_preferred_language not in ('te','hi','ta','kn','mr','pa','bn','ml','en') then
    raise exception 'Unsupported language';
  end if;

  select * into v_existing
  from public.host_applications
  where user_id = auth.uid()
  for update;

  if found then
    if v_existing.status in ('pending','under_review') then
      raise exception 'A host application is already pending for this account';
    end if;
    if v_existing.status = 'approved' then
      raise exception 'This account is already an approved Host';
    end if;

    update public.host_applications
    set preferred_language = p_preferred_language,
        intro = left(coalesce(p_intro,''),1000),
        status = 'pending',
        submitted_at = now(),
        reviewed_at = null,
        reviewed_by = null,
        review_note = null
    where id = v_existing.id
    returning id into v_application_id;

    return v_application_id;
  end if;

  insert into public.host_applications(user_id, preferred_language, intro)
  values(auth.uid(), p_preferred_language, left(coalesce(p_intro,''),1000))
  returning id into v_application_id;

  return v_application_id;
end;
$$;

revoke all on function public.submit_host_application(text,text) from public;
grant execute on function public.submit_host_application(text,text) to authenticated;

-- ---------------------------------------------------------------------------
-- Private storage bucket: allow identity document types for first-withdrawal KYC.
-- ---------------------------------------------------------------------------
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('host-verification','host-verification',false,10485760,
  array['video/webm','video/mp4','video/quicktime','image/jpeg','image/png','image/webp','application/pdf'])
on conflict(id) do update
set public = false,
    file_size_limit = 10485760,
    allowed_mime_types = array['video/webm','video/mp4','video/quicktime','image/jpeg','image/png','image/webp','application/pdf'];

drop policy if exists "host_withdrawal_kyc_upload" on storage.objects;
create policy "host_withdrawal_kyc_upload"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'host-verification'
  and (storage.foldername(name))[1] = auth.uid()::text
  and (storage.foldername(name))[2] = 'kyc'
  and exists (
    select 1
    from public.profiles p
    join public.hosts h on h.user_id = p.id and h.host_status = 'active'
    join public.host_applications a on a.user_id = p.id and a.status = 'approved'
    where p.id = auth.uid()
      and lower(trim(coalesce(p.gender,''))) = 'female'
  )
);

-- ---------------------------------------------------------------------------
-- Submit the single Host application selfie (3-second live video).
-- Selfie starts only after Apply as Host creates the pending application.
-- Pending or approved selfies are not duplicated; a rejected selfie may be resubmitted.
-- ---------------------------------------------------------------------------
create or replace function public.hearttalk_submit_host_selfie(p_storage_object_path text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_gender text;
  v_age integer;
  v_account_status text;
  v_doc_id uuid;
begin
  if v_user is null then raise exception 'Authentication required'; end if;

  select lower(coalesce(p.gender,'')), p.age, p.account_status
    into v_gender, v_age, v_account_status
  from public.profiles p where p.id = v_user;
  if not found then raise exception 'Profile not found'; end if;
  if v_gender <> 'female' or v_age is null or v_age < 18 then
    raise exception 'Host application is available only to adult female accounts';
  end if;
  if v_account_status <> 'active' then raise exception 'Account is not active'; end if;

  if not exists (
    select 1 from public.host_applications a
    where a.user_id = v_user and a.status in ('pending','under_review')
  ) then
    raise exception 'Submit your Host application before recording the selfie';
  end if;

  if p_storage_object_path is null or p_storage_object_path not like v_user::text || '/%' then
    raise exception 'Invalid private selfie path';
  end if;
  if not exists (
    select 1 from storage.objects o
    where o.bucket_id = 'host-verification' and o.name = p_storage_object_path
  ) then
    raise exception 'Uploaded selfie video not found';
  end if;

  if exists (
    select 1 from public.host_kyc_documents d
    where d.user_id = v_user and d.document_type = 'video_selfie' and d.status = 'approved'
  ) then
    raise exception 'Selfie verification is already approved';
  end if;
  if exists (
    select 1 from public.host_kyc_documents d
    where d.user_id = v_user and d.document_type = 'video_selfie' and d.status = 'pending'
  ) then
    raise exception 'Selfie verification is already pending Admin review';
  end if;

  insert into public.host_kyc_documents(user_id, document_type, storage_object_path, status)
  values (v_user, 'video_selfie', p_storage_object_path, 'pending')
  returning id into v_doc_id;

  return jsonb_build_object('document_id', v_doc_id, 'status', 'pending');
end;
$$;
revoke all on function public.hearttalk_submit_host_selfie(text) from public, anon;
grant execute on function public.hearttalk_submit_host_selfie(text) to authenticated;

-- ---------------------------------------------------------------------------
-- First-withdrawal KYC submission. Available only to approved active female Hosts.
-- Stores only a private storage path and optional masked reference, never full numbers.
-- A verified KYC document is reused for later withdrawals (no duplicate requests).
-- ---------------------------------------------------------------------------
create or replace function public.hearttalk_submit_host_kyc(
  p_document_type text,
  p_storage_object_path text,
  p_masked_reference text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_doc_id uuid;
begin
  if v_user is null then raise exception 'Authentication required'; end if;
  if p_document_type is null or p_document_type not in ('aadhaar','pan') then
    raise exception 'Choose Aadhaar or PAN for withdrawal KYC';
  end if;

  if not exists (
    select 1
    from public.profiles p
    join public.hosts h on h.user_id = p.id and h.host_status = 'active'
    join public.host_applications a on a.user_id = p.id and a.status = 'approved'
    join public.host_kyc_documents d on d.user_id = p.id
      and d.document_type = 'video_selfie' and d.status = 'approved'
    where p.id = v_user
      and lower(trim(coalesce(p.gender,''))) = 'female'
  ) then
    raise exception 'Withdrawal KYC is available only to approved female Hosts';
  end if;

  if p_storage_object_path is null
     or p_storage_object_path not like v_user::text || '/kyc/%' then
    raise exception 'Invalid private KYC path';
  end if;
  if not exists (
    select 1 from storage.objects o
    where o.bucket_id = 'host-verification' and o.name = p_storage_object_path
  ) then
    raise exception 'Uploaded KYC document not found';
  end if;

  if exists (
    select 1 from public.host_kyc_documents d
    where d.user_id = v_user and d.document_type in ('aadhaar','pan') and d.status = 'approved'
  ) then
    return jsonb_build_object('already_verified', true, 'status', 'approved');
  end if;
  if exists (
    select 1 from public.host_kyc_documents d
    where d.user_id = v_user and d.document_type = p_document_type and d.status = 'pending'
  ) then
    raise exception 'Your withdrawal KYC is already pending Admin verification';
  end if;

  insert into public.host_kyc_documents(
    user_id, document_type, storage_object_path, masked_reference, status
  )
  values (
    v_user, p_document_type, p_storage_object_path,
    nullif(left(trim(coalesce(p_masked_reference,'')),40),''), 'pending'
  )
  returning id into v_doc_id;

  return jsonb_build_object('document_id', v_doc_id, 'status', 'pending');
end;
$$;
revoke all on function public.hearttalk_submit_host_kyc(text,text,text) from public, anon;
grant execute on function public.hearttalk_submit_host_kyc(text,text,text) to authenticated;

-- ---------------------------------------------------------------------------
-- Unified onboarding status used by the frontend.
-- ---------------------------------------------------------------------------
create or replace function public.hearttalk_get_host_onboarding_status()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_gender text;
  v_age integer;
  v_account_status text;
  v_app public.host_applications%rowtype;
  v_selfie public.host_kyc_documents%rowtype;
  v_host_status text;
  v_kyc_status text;
begin
  if v_user is null then raise exception 'Authentication required'; end if;

  select lower(coalesce(p.gender,'')), p.age, p.account_status
    into v_gender, v_age, v_account_status
  from public.profiles p where p.id = v_user;

  select * into v_app
  from public.host_applications a where a.user_id = v_user;

  select * into v_selfie
  from public.host_kyc_documents d
  where d.user_id = v_user and d.document_type = 'video_selfie'
  order by d.submitted_at desc
  limit 1;

  select h.host_status into v_host_status
  from public.hosts h where h.user_id = v_user;

  select case
    when exists (
      select 1 from public.host_kyc_documents d
      where d.user_id = v_user and d.document_type in ('aadhaar','pan') and d.status = 'approved'
    ) then 'verified'
    when exists (
      select 1 from public.host_kyc_documents d
      where d.user_id = v_user and d.document_type in ('aadhaar','pan') and d.status = 'pending'
    ) then 'pending'
    when exists (
      select 1 from public.host_kyc_documents d
      where d.user_id = v_user and d.document_type in ('aadhaar','pan') and d.status = 'rejected'
    ) then 'rejected'
    else 'not_started'
  end into v_kyc_status;

  return jsonb_build_object(
    'gender', v_gender,
    'age', v_age,
    'account_status', v_account_status,
    'eligible_female', (v_gender = 'female' and coalesce(v_age,0) >= 18 and v_account_status = 'active'),
    'application', case when v_app.id is null then null else jsonb_build_object(
      'id', v_app.id, 'status', v_app.status, 'review_note', v_app.review_note,
      'submitted_at', v_app.submitted_at
    ) end,
    'selfie', case when v_selfie.id is null then null else jsonb_build_object(
      'id', v_selfie.id, 'status', v_selfie.status, 'review_note', v_selfie.review_note,
      'submitted_at', v_selfie.submitted_at
    ) end,
    'host_status', v_host_status,
    'kyc_status', v_kyc_status,
    'is_active_host', (
      v_host_status = 'active'
      and v_app.status = 'approved'
      and v_selfie.status = 'approved'
    )
  );
end;
$$;
revoke all on function public.hearttalk_get_host_onboarding_status() from public, anon;
grant execute on function public.hearttalk_get_host_onboarding_status() to authenticated;

-- ---------------------------------------------------------------------------
-- One-time Female-only Host opportunity notification and email outbox.
-- No row, notification or email is created for Male Users or applicants.
-- ---------------------------------------------------------------------------
create table if not exists public.hearttalk_host_opportunity_emails (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email text,
  status text not null default 'pending' check (status in ('pending','sent','failed','skipped')),
  attempts integer not null default 0,
  last_error text,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);
alter table public.hearttalk_host_opportunity_emails enable row level security;
revoke all on public.hearttalk_host_opportunity_emails from anon, authenticated;
grant all on public.hearttalk_host_opportunity_emails to service_role;

create or replace function public.hearttalk_notify_host_opportunity()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_gender text;
  v_age integer;
  v_account_status text;
  v_email text;
  v_created boolean := false;
begin
  if v_user is null then raise exception 'Authentication required'; end if;

  select lower(coalesce(p.gender,'')), p.age, p.account_status
    into v_gender, v_age, v_account_status
  from public.profiles p where p.id = v_user;
  if not found or v_gender <> 'female' or coalesce(v_age,0) < 18 or v_account_status <> 'active' then
    return jsonb_build_object('notified', false, 'reason', 'not_eligible');
  end if;
  if exists (select 1 from public.host_applications a where a.user_id = v_user) then
    return jsonb_build_object('notified', false, 'reason', 'already_applied');
  end if;

  if not exists (
    select 1 from public.notifications n
    where n.user_id = v_user and n.kind = 'host_opportunity'
  ) then
    insert into public.notifications(user_id, kind, title, body, data)
    values (
      v_user, 'host_opportunity', 'Apply as Host & Earn',
      'You can apply as a Host on HeartTalk and earn from calls and gifts. This is optional. You can keep using HeartTalk as a normal User.',
      jsonb_build_object('action', 'apply_host')
    );
    v_created := true;
  end if;

  select lower(coalesce(email,'')) into v_email from auth.users where id = v_user;

  insert into public.hearttalk_host_opportunity_emails(user_id, email, status)
  values (v_user, nullif(v_email,''), 'pending')
  on conflict (user_id) do nothing;

  return jsonb_build_object('notified', v_created, 'email_queued', true);
end;
$$;
revoke all on function public.hearttalk_notify_host_opportunity() from public, anon;
grant execute on function public.hearttalk_notify_host_opportunity() to authenticated;

-- ---------------------------------------------------------------------------
-- First-withdrawal KYC gate. Existing withdrawal rules are preserved.
-- KYC is checked only here (never during registration, login or applying).
-- A verified KYC document stays reusable for all later withdrawals.
-- ---------------------------------------------------------------------------
create or replace function public.hearttalk_request_manual_upi_withdrawal(
 p_amount_paise bigint,
 p_upi_id text,
 p_account_holder_name text
)
returns jsonb
language plpgsql
security definer
set search_path=''
as $function$
declare
 v_user uuid:=auth.uid();
 v_available bigint;
 v_id uuid;
 v_reference text;
begin
 if v_user is null then raise exception 'Authentication required'; end if;

 if not exists(
  select 1
  from public.hosts h
  join public.profiles p on p.id=h.user_id
  join public.host_applications a on a.user_id=h.user_id
  join public.host_kyc_documents d on d.user_id=h.user_id
   and d.document_type='video_selfie' and d.status='approved'
  where h.user_id=v_user
    and lower(trim(coalesce(p.gender,'')))='female'
    and h.host_status='active' and a.status='approved'
 ) then
  raise exception 'Host verification is required before withdrawal';
 end if;

 -- First-withdrawal KYC. A verified document is reused automatically.
 if not exists(
  select 1 from public.host_kyc_documents k
  where k.user_id=v_user and k.document_type in ('aadhaar','pan') and k.status='approved'
 ) then
  if exists(
   select 1 from public.host_kyc_documents k
   where k.user_id=v_user and k.document_type in ('aadhaar','pan') and k.status='pending'
  ) then
   raise exception 'Your withdrawal KYC is pending Admin verification';
  elsif exists(
   select 1 from public.host_kyc_documents k
   where k.user_id=v_user and k.document_type in ('aadhaar','pan') and k.status='rejected'
  ) then
   raise exception 'Your withdrawal KYC was rejected. Please submit a new document';
  else
   raise exception 'Complete withdrawal KYC before your first withdrawal';
  end if;
 end if;

 if p_amount_paise is null or p_amount_paise<50000 then
  raise exception 'Minimum withdrawal is ₹500';
 end if;

 -- The request table limits UPI IDs to 120 characters. Keep this regex below
 -- PostgreSQL's 255 repetition limit so valid IDs can be submitted reliably.
 if p_upi_id is null
    or char_length(trim(p_upi_id))>120
    or p_upi_id !~* '^[a-z0-9._-]{2,120}@[a-z][a-z0-9]{1,20}$' then
  raise exception 'Enter a valid UPI ID';
 end if;

 if p_account_holder_name is null
    or char_length(trim(p_account_holder_name)) not between 2 and 100 then
  raise exception 'Enter account holder name';
 end if;

 perform 1 from auth.users where id=v_user for update;

 if exists(
  select 1 from public.hearttalk_host_payout_requests
  where host_id=v_user and status in ('pending','approved')
 ) then
  raise exception 'You already have an open withdrawal request';
 end if;

 select coalesce(sum(amount_paise),0)
 into v_available
 from public.hearttalk_host_cash_ledger
 where host_id=v_user;

 if v_available<p_amount_paise then
  raise exception 'Insufficient available earnings';
 end if;

 insert into public.hearttalk_host_payout_requests(
  host_id,amount_paise,upi_id,account_holder_name
 )
 values(v_user,p_amount_paise,trim(p_upi_id),trim(p_account_holder_name))
 returning id,upi_transaction_reference into v_id,v_reference;

 insert into public.hearttalk_host_cash_ledger(
  host_id,amount_paise,entry_type,reference_id,note,created_by
 )
 values(
  v_user,-p_amount_paise,'withdrawal_hold',v_id,
  'Reserved for manual UPI withdrawal',
  v_user
 );

 return jsonb_build_object(
  'request_id',v_id,
  'upi_transaction_reference',v_reference,
  'amount_paise',p_amount_paise,
  'status','pending'
 );
end;
$function$;

-- ---------------------------------------------------------------------------
-- Admin: withdrawal KYC review queue and private path lookup.
-- Uses the existing admin_review_host_kyc_document decision RPC.
-- ---------------------------------------------------------------------------
create or replace function public.admin_list_host_withdrawal_kyc_queue()
returns table (
  document_id uuid,
  user_id uuid,
  display_name text,
  username text,
  document_type text,
  masked_reference text,
  storage_object_path text,
  submitted_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not public.is_hearttalk_admin() then
    raise exception 'Admin access required';
  end if;
  return query
  select k.id, k.user_id, p.display_name, p.username, k.document_type,
         k.masked_reference, k.storage_object_path, k.submitted_at
  from public.host_kyc_documents k
  join public.profiles p on p.id = k.user_id
  where k.document_type in ('aadhaar','pan') and k.status = 'pending'
  order by k.submitted_at asc;
end;
$$;
revoke all on function public.admin_list_host_withdrawal_kyc_queue() from public, anon;
grant execute on function public.admin_list_host_withdrawal_kyc_queue() to authenticated;

create or replace function public.admin_get_host_kyc_path(p_document_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_path text;
begin
  if auth.uid() is null or not public.is_hearttalk_admin() then
    raise exception 'Admin access required';
  end if;
  select storage_object_path into v_path
  from public.host_kyc_documents
  where id = p_document_id;
  if v_path is null then raise exception 'KYC document not found'; end if;
  return v_path;
end;
$$;
revoke all on function public.admin_get_host_kyc_path(uuid) from public, anon;
grant execute on function public.admin_get_host_kyc_path(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- Admin onboarding funnel metrics. All values come from live database rows
-- and use distinct user counting where the metric describes people.
-- ---------------------------------------------------------------------------
create or replace function public.admin_get_onboarding_funnel()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if auth.uid() is null or not public.is_hearttalk_admin() then
    raise exception 'Admin access required';
  end if;

  select jsonb_build_object(
    'total_female_logged_in', (
      select count(distinct p.id)
      from public.profiles p
      join auth.users u on u.id = p.id
      where lower(trim(coalesce(p.gender,''))) = 'female'
        and u.last_sign_in_at is not null
    ),
    'female_not_applied', (
      select count(distinct p.id)
      from public.profiles p
      join auth.users u on u.id = p.id
      where lower(trim(coalesce(p.gender,''))) = 'female'
        and u.last_sign_in_at is not null
        and not exists (select 1 from public.host_applications a where a.user_id = p.id)
    ),
    'female_verification_incomplete', (
      select count(distinct a.user_id)
      from public.host_applications a
      join public.profiles p on p.id = a.user_id
      where lower(trim(coalesce(p.gender,''))) = 'female'
        and a.status in ('pending','under_review')
        and not exists (
          select 1 from public.host_kyc_documents d
          where d.user_id = a.user_id and d.document_type = 'video_selfie' and d.status = 'approved'
        )
        and not exists (
          select 1 from public.host_kyc_documents d
          where d.user_id = a.user_id and d.document_type = 'video_selfie' and d.status = 'pending'
        )
    ),
    'applications_submitted', (
      select count(distinct a.user_id) from public.host_applications a
    ),
    'pending_applications', (
      select count(distinct a.user_id) from public.host_applications a
      where a.status in ('pending','under_review')
    ),
    'approved_hosts', (
      select count(distinct h.user_id)
      from public.hosts h
      join public.profiles p on p.id = h.user_id
      join public.host_applications a on a.user_id = h.user_id and a.status = 'approved'
      where h.host_status = 'active'
        and lower(trim(coalesce(p.gender,''))) = 'female'
    ),
    'rejected_applications', (
      select count(distinct a.user_id) from public.host_applications a
      where a.status = 'rejected'
    ),
    'kyc_not_started', (
      select count(distinct h.user_id)
      from public.hosts h
      join public.profiles p on p.id = h.user_id
      join public.host_applications a on a.user_id = h.user_id and a.status = 'approved'
      where h.host_status = 'active'
        and lower(trim(coalesce(p.gender,''))) = 'female'
        and not exists (
          select 1 from public.host_kyc_documents k
          where k.user_id = h.user_id and k.document_type in ('aadhaar','pan')
        )
    ),
    'kyc_pending', (
      select count(distinct h.user_id)
      from public.hosts h
      join public.profiles p on p.id = h.user_id
      join public.host_applications a on a.user_id = h.user_id and a.status = 'approved'
      where h.host_status = 'active'
        and lower(trim(coalesce(p.gender,''))) = 'female'
        and not exists (
          select 1 from public.host_kyc_documents k
          where k.user_id = h.user_id and k.document_type in ('aadhaar','pan') and k.status = 'approved'
        )
        and exists (
          select 1 from public.host_kyc_documents k
          where k.user_id = h.user_id and k.document_type in ('aadhaar','pan') and k.status = 'pending'
        )
    ),
    'kyc_verified', (
      select count(distinct h.user_id)
      from public.hosts h
      join public.profiles p on p.id = h.user_id
      join public.host_applications a on a.user_id = h.user_id and a.status = 'approved'
      where h.host_status = 'active'
        and lower(trim(coalesce(p.gender,''))) = 'female'
        and exists (
          select 1 from public.host_kyc_documents k
          where k.user_id = h.user_id and k.document_type in ('aadhaar','pan') and k.status = 'approved'
        )
    ),
    'kyc_rejected', (
      select count(distinct h.user_id)
      from public.hosts h
      join public.profiles p on p.id = h.user_id
      join public.host_applications a on a.user_id = h.user_id and a.status = 'approved'
      where h.host_status = 'active'
        and lower(trim(coalesce(p.gender,''))) = 'female'
        and not exists (
          select 1 from public.host_kyc_documents k
          where k.user_id = h.user_id and k.document_type in ('aadhaar','pan') and k.status = 'approved'
        )
        and not exists (
          select 1 from public.host_kyc_documents k
          where k.user_id = h.user_id and k.document_type in ('aadhaar','pan') and k.status = 'pending'
        )
        and exists (
          select 1 from public.host_kyc_documents k
          where k.user_id = h.user_id and k.document_type in ('aadhaar','pan') and k.status = 'rejected'
        )
    ),
    'hosts_eligible_withdrawal', (
      select count(distinct h.user_id)
      from public.hosts h
      join public.profiles p on p.id = h.user_id
      join public.host_applications a on a.user_id = h.user_id and a.status = 'approved'
      where h.host_status = 'active'
        and lower(trim(coalesce(p.gender,''))) = 'female'
        and exists (
          select 1 from public.host_kyc_documents d
          where d.user_id = h.user_id and d.document_type = 'video_selfie' and d.status = 'approved'
        )
        and exists (
          select 1 from public.host_kyc_documents k
          where k.user_id = h.user_id and k.document_type in ('aadhaar','pan') and k.status = 'approved'
        )
        and (
          select coalesce(sum(l.amount_paise),0)
          from public.hearttalk_host_cash_ledger l where l.host_id = h.user_id
        ) >= 50000
        and not exists (
          select 1 from public.hearttalk_host_payout_requests r
          where r.host_id = h.user_id and r.status in ('pending','approved')
        )
    ),
    'generated_at', now()
  ) into v_result;

  return v_result;
end;
$$;
revoke all on function public.admin_get_onboarding_funnel() from public, anon;
grant execute on function public.admin_get_onboarding_funnel() to authenticated;

-- Only active, approved female Hosts with an approved video selfie
-- may see and request Host withdrawals.
-- Keep the existing manual UPI QR amount, ledger hold, validation, and
-- single-use UTR settlement logic unchanged.

create or replace function public.hearttalk_can_request_host_withdrawal()
returns boolean
language sql
security definer
set search_path=''
as $function$
  select auth.uid() is not null and exists(
    select 1
    from public.profiles p
    join public.hosts h on h.user_id=p.id and h.host_status='active'
    join public.host_applications a on a.user_id=p.id and a.status='approved'
    join public.host_kyc_documents d on d.user_id=p.id
      and d.document_type='video_selfie' and d.status='approved'
    where p.id=auth.uid()
      and lower(trim(coalesce(p.gender,'')))='female'
  );
$function$;

revoke all on function public.hearttalk_can_request_host_withdrawal() from public, anon;
grant execute on function public.hearttalk_can_request_host_withdrawal() to authenticated;

do $hearttalk_female_host_withdrawal$
declare
  v_definition text;
begin
  select pg_catalog.pg_get_functiondef(
    'public.hearttalk_request_manual_upi_withdrawal(bigint,text,text)'::pg_catalog.regprocedure
  )
  into v_definition;

  if v_definition is null then
    raise exception 'Manual UPI withdrawal function was not found';
  end if;

  if pg_catalog.strpos(v_definition, E'  from public.hosts h\n  join public.host_applications a on a.user_id=h.user_id') = 0
     or pg_catalog.strpos(v_definition, E'  where h.user_id=v_user and h.host_status=''active'' and a.status=''approved''') = 0 then
    raise exception 'Expected Host verification check was not found; refusing to change the withdrawal function';
  end if;

  if pg_catalog.strpos(v_definition, 'p.gender') > 0 then
    raise exception 'A gender restriction already exists; refusing a duplicate change';
  end if;

  v_definition := pg_catalog.replace(v_definition,E'  from public.hosts h\n  join public.host_applications a on a.user_id=h.user_id',E'  from public.hosts h\n  join public.profiles p on p.id=h.user_id\n  join public.host_applications a on a.user_id=h.user_id');
  v_definition := pg_catalog.replace(v_definition,E'  where h.user_id=v_user and h.host_status=''active'' and a.status=''approved''',E'  where h.user_id=v_user\n    and lower(trim(coalesce(p.gender,'''')))=''female''\n    and h.host_status=''active'' and a.status=''approved''');
  execute v_definition;
end;
$hearttalk_female_host_withdrawal$;

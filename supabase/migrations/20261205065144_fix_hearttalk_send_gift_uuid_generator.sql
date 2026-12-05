-- Fix the UUID generator schema reference in HeartTalk gift sending.
-- Keep the SECURITY DEFINER function's empty search_path and preserve all
-- existing business logic, grants, wallet rules, gift pricing and Host split.

do $hearttalk_fix$
declare
  v_definition text;
begin
  select pg_catalog.pg_get_functiondef(
    'public.hearttalk_send_gift(uuid,text,uuid)'::pg_catalog.regprocedure
  )
  into v_definition;

  if v_definition is null then
    raise exception 'public.hearttalk_send_gift(uuid,text,uuid) was not found';
  end if;

  if pg_catalog.strpos(v_definition, 'public.gen_random_uuid()') = 0 then
    raise exception 'Expected public.gen_random_uuid() reference was not found; refusing to modify an unexpected function definition';
  end if;

  v_definition := pg_catalog.replace(
    v_definition,
    'public.gen_random_uuid()',
    'pg_catalog.gen_random_uuid()'
  );

  execute v_definition;
end;
$hearttalk_fix$;

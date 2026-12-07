
-- Apply Supabase's documented scalar-subquery form to RLS auth.uid() checks.
-- This preserves the policy predicate while evaluating the stable UID once per statement.
DO $optimize$
DECLARE
  p record;
  v_sql text;
  v_using text;
  v_check text;
BEGIN
  FOR p IN
    SELECT schemaname,tablename,policyname,qual,with_check
    FROM pg_policies
    WHERE schemaname='public'
      AND (
        (coalesce(qual,'') LIKE '%auth.uid()%' AND coalesce(qual,'') NOT LIKE '%(select auth.uid())%')
        OR
        (coalesce(with_check,'') LIKE '%auth.uid()%' AND coalesce(with_check,'') NOT LIKE '%(select auth.uid())%')
      )
  LOOP
    v_sql:=format('ALTER POLICY %I ON %I.%I',p.policyname,p.schemaname,p.tablename);
    IF p.qual IS NOT NULL THEN
      v_using:=replace(p.qual,'auth.uid()','(select auth.uid())');
      v_sql:=v_sql||' USING ('||v_using||')';
    END IF;
    IF p.with_check IS NOT NULL THEN
      v_check:=replace(p.with_check,'auth.uid()','(select auth.uid())');
      v_sql:=v_sql||' WITH CHECK ('||v_check||')';
    END IF;
    EXECUTE v_sql;
  END LOOP;
END;
$optimize$;

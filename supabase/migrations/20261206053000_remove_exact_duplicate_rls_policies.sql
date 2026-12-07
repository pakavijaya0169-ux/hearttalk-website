
-- Remove only policies whose role, action, USING and WITH CHECK expressions
-- are byte-for-byte identical to a retained policy on the same table.
DROP POLICY IF EXISTS "Applicants read own host KYC documents" ON public.host_kyc_documents;
DROP POLICY IF EXISTS "Users can view their messages" ON public.messages;
DROP POLICY IF EXISTS "Users can view their own reports" ON public.user_reports;

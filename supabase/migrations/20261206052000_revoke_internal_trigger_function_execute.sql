-- Trigger-only function must not be directly invokable through the Data API.
REVOKE ALL ON FUNCTION public.hearttalk_enforce_cashfree_order_eligibility() FROM PUBLIC, anon, authenticated;

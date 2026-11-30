-- These functions are attached to PostgreSQL row/event triggers only.
-- They must not be directly callable through the public Data API by browser roles.
-- Trigger execution continues through the trigger machinery; function owners retain privileges.
REVOKE EXECUTE ON FUNCTION public.guard_profile_account_status() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.handle_new_hearttalk_user() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.hearttalk_block_phone_sharing() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.hearttalk_cleanup_call_presence() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.hearttalk_initialize_call_presence() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.queue_profile_for_review() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.rls_auto_enable() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.touch_support_thread_updated_at() FROM PUBLIC, anon, authenticated;

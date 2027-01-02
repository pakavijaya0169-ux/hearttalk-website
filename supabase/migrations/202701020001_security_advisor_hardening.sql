-- HeartTalk Supabase Security Advisor hardening (2027-01-02).
-- Additive, review-only migration. Do not apply to production without owner approval.
-- Preserves tables, records, migrations, wallet, Host earnings, KYC, manual UPI
-- withdrawals, Cashfree recharge, Google Sign-In, Email OTP and LiveKit behavior.
--
-- Fixes:
-- 1. Private chat media read policy: only the owner folder or the receiver of a
--    matching message may read a chat-media object. The previous policy allowed
--    every signed-in user to read and list all private chat media.
-- 2. Direct browser EXECUTE on the two new trigger-only rate-limit functions is
--    removed. Trigger execution is unaffected.
--
-- Rollback (do not run unless owner approves):
--   drop policy if exists "Chat participants can read their own chat media" on storage.objects;
--   create policy "Signed-in users can read chat media" on storage.objects
--     for select to authenticated using (bucket_id = 'chat-media');
--   grant execute on function public.hearttalk_limit_gift_velocity() to authenticated;
--   grant execute on function public.hearttalk_limit_report_velocity() to authenticated;

-- ---------------------------------------------------------------------------
-- 1. Private chat media: restrict read/sign access to the conversation.
-- Media upload paths are "<sender_user_id>/<file>". Messages store
-- '[[MEDIA]]<kind>|<encodeURIComponent(path)>'. Only the sender (owner folder)
-- or the receiver of a message that references the object may read it.
-- ---------------------------------------------------------------------------
drop policy if exists "Chat participants can read their own chat media" on storage.objects;
drop policy if exists "Signed-in users can read chat media" on storage.objects;
create policy "Chat participants can read their own chat media"
on storage.objects for select to authenticated
using (
  bucket_id = 'chat-media'
  and (
    (storage.foldername(name))[1] = auth.uid()::text
    or exists (
      select 1
      from public.messages m
      where m.receiver_id = auth.uid()
        and m.sender_id::text = (storage.foldername(name))[1]
        and m.message like '[[MEDIA]]%'
        and right(m.message, length(replace(name, '/', '%2F')) + 1)
            = '|' || replace(name, '/', '%2F')
    )
  )
);

-- ---------------------------------------------------------------------------
-- 2. Trigger-only functions must not be directly callable through the Data API.
-- The trigger machinery still runs them; no application call is changed.
-- The existence check keeps this migration safe if the phase-2 migration has
-- not reached the target database yet.
-- ---------------------------------------------------------------------------
do $$
begin
  if to_regprocedure('public.hearttalk_limit_gift_velocity()') is not null then
    execute 'revoke all on function public.hearttalk_limit_gift_velocity() from public, anon, authenticated';
  end if;
  if to_regprocedure('public.hearttalk_limit_report_velocity()') is not null then
    execute 'revoke all on function public.hearttalk_limit_report_velocity() from public, anon, authenticated';
  end if;
end
$$;

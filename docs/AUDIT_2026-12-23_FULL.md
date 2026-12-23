# HeartTalk A-to-Z audit — 2026-12-23

Scope: repository code and migrations (static review). No live production database query, no production deploy, no secret read. This audit does not prove live Supabase state, because the applied migration state is unknown.

## 1. Pull requests inspected
| PR | Branch | State | Mergeable | Files | CI result (2026-12-23) |
|----|--------|-------|-----------|-------|------------------------|
| #48 | `fix/android-google-reauth-16` | open | mergeable, unstable | 3 | Debug APK success; signed Play AAB and signed release APK fail at signing-secret check; `android-apk.yml` on that branch requires the four signing secrets, so the unsigned debug workflow fails too |
| #50 | `fix/cashfree-recharge-idempotency` | draft | clean | 5 | Runtime validation success. **Push also ran `Deploy Cashfree Edge Functions` and deployed `cashfree-webhook`, `create-cashfree-order`, `verify-cashfree-payment` to production at 10:44:54Z** because that workflow triggers on these paths for any branch |
| #51 | `security/audit-webview-ci-2026-12-23` | draft | mergeable, unstable | 8 (+2 commits) | Runtime validation success; APK build success; signed Play AAB fails only on missing owner signing secrets |

### Critical operational risk from PR #50
PR #50 deploys function code that calls new columns (`payment_orders.client_request_id`, `provider_idempotency_key`, `payment_session_id`) and a new RPC (`consume_cashfree_verification_rate_limit`). These come from two new migration files in PR #50. If those migrations were not applied to production manually, `create-cashfree-order` (SELECT of missing columns) and `verify-cashfree-payment` (missing RPC) will fail in production. Owner action needed: either apply the PR #50 migrations through the normal reviewed production migration process, or redeploy the previous `main` versions of those functions. Both need owner approval; this audit made no deploy or migration.

## 2. Edge Functions (21 folders)
All functions use service-role only after auth checks unless noted.
- Auth: browser functions use `auth.getUser(jwt)`; admin functions check `hearttalk_user_roles`; `send-hearttalk-push` accepts the service key or `SCHEDULED_PUSH_SECRET` as scheduler, else admin JWT.
- `dispatch-scheduled-push` authenticates with the public anon JWT hardcoded in source. Anyone with the public anon key can invoke it. It only sends due `scheduled` campaigns and the sender uses an atomic status claim, so duplicate sends are blocked, but invocation spam is possible. Fixing it requires updating the pg_cron caller; not changed.
- `dispatch-scheduled-hearttalk-push` uses `SCHEDULED_PUSH_SECRET` with constant-time compare (hardened in PR #51).
- `cashfree-webhook`: verifies HMAC over `timestamp + raw body`, then re-checks order amount/currency/status and a SUCCESS payment with Cashfree. No timestamp freshness window; replay is harmless because the credit RPC is idempotent per order. CORS is not needed (server-to-server).
- `verify-cashfree-payment`: no per-user rate limit in `main`; PR #50 adds one (10/min) plus a limit of 3 pending orders. Until PR #50 is merged/applied, a signed-in user can loop 10 orders x 2 Cashfree calls per request.
- `create-cashfree-order`: no request idempotency or rate limit in `main`; PR #50 adds request idempotency. Order is inserted only after the Cashfree call succeeds in `main`, so provider timeouts leave no local order. PR #50 fixes this.
- `credit_verified_cashfree_coin_purchase` and `credit_verified_coin_purchase`: `SECURITY DEFINER`, `search_path=''`, execute revoked from public/anon/authenticated and granted to `service_role` only. Both use `FOR UPDATE` and amount/currency checks. Razorpay credit function does not filter `provider='razorpay'`, but order IDs cannot collide (`ht_...` vs Razorpay IDs).
- `cashfree-payout-webhook`, `initiate-cashfree-host-payout`, `reconcile-cashfree-host-payout`, `check-cashfree-payout-config`: disabled, return 410. Manual UPI stays the only payout path.
- `livekit-token`: checks signed-in user, room row via RLS, room live or host; publish only for host; 15m TTL. PR #52 tightens room ID to an exact UUID.
- `get-turn-credentials`: any signed-in user can fetch a Metered TURN credential; no rate limit. Cost risk. PR #52 adds 503 for missing config and strict CORS.
- `moderate-voice-message`: any signed-in user can spend OpenAI transcription; no durable rate limit. PR #52 adds a best-effort per-isolate limit only.
- `send-hearttalk-push`: sequential per-token FCM sends; a 100k-token campaign will exceed one Edge Function invocation time limit. Needs batching/queue before large campaigns. Error text from DB errors is returned to admin caller (`campaignError?.message`, `markError.message`).
- `generate-hearttalk-banner`: admin only; OpenAI model name `gpt-image-2.5-flare` could not be verified from this environment. PR #52 hides raw provider errors and caps image size.
- `check-firebase-push-config`: admin only; `enabled_user_count` counts users from at most the first 1000 fetched tokens, so it undercounts above 1000.
- CORS `*` remains in `create-cashfree-order`, `verify-cashfree-payment` (PR #50 edits these), legacy Razorpay order/verify functions, and disabled payout functions. PR #52 fixes 9 other browser-facing functions.
- Config: `config.toml` sets `verify_jwt = false` for 4 functions that do their own auth (`send-hearttalk-push`, `dispatch-scheduled-push`, `dispatch-scheduled-hearttalk-push`, `cashfree-webhook`). Functions not listed keep gateway JWT verification.

## 3. Database, RLS, indexes, SECURITY DEFINER (static from migrations)
- 91 migrations; live applied state unknown (not connected).
- `payment_orders` RLS enabled, all privileges revoked from anon/authenticated/public, service_role only. Unique index on `wallet_ledger.reference_id` for purchase entries prevents double credit.
- `credit_verified_cashfree_coin_purchase` / `credit_verified_coin_purchase` are service-role only (revoked from public/anon/authenticated).
- `hearttalk_user_roles`: own-role read + admin read policies; used by all admin checks.
- Support tables: own-thread/own-message policies; admin reply functions check admin role.
- Public/authenticated read-broad tables: `hearttalk_presence` (any signed-in user can see all users' last_seen), `hearttalk_pricing_settings`, `hearttalk_payout_settings`, `coin_packages` (also anon). Presence visibility is a privacy tradeoff for the online sort.
- Many SECURITY DEFINER functions exist (gifts, calls, billing, withdrawals, admin tools). Each must be checked on live DB for `PUBLIC` EXECUTE grants and `search_path`; the earlier read-only SQL pre-check is still not executed. This is the largest unverified DB risk area.
- Index coverage observed: `payment_orders(user_id, created_at desc)`, `support_threads(user_id, updated_at)`, `support_messages(thread_id, created_at)`, `payment_orders` unique partial indexes proposed in PR #50. Realtime/polling hot paths (`messages` sender/receiver, `call_sessions` status/participants) need live `EXPLAIN` on staging to confirm index usage.
- Missing shared DB rate-limit table for Edge Functions (voice, TURN, Cashfree order creation). PR #50 adds one only for Cashfree verification.
- Leaked-password protection and revoked Firebase service-account key rotation remain open items from earlier progress notes.

## 4. Cashfree recharge / verification / webhook / wallet credit reliability
- Signature verification and server-side order/payment re-check are correct. Amount and currency are checked before credit. Credit is idempotent per order and uses `FOR UPDATE`.
- Reliability gap in `main`: no idempotency on create, no creation rate limit, polling 20 x 3s in frontend hits 10 orders per call. PR #50 addresses create idempotency and verify rate limit (with the production deploy caveat above).
- Frontend recovery: `loadWallet()` calls `verify-cashfree-payment` with empty body and polls pending orders; this is good. It should stop retrying on 429 (PR #50 text says do not pay again).
- Do not change pricing, coin values, or wallet credit logic without owner approval.

## 5. Manual UPI Host withdrawal workflow — verified unchanged
- Frontend calls `hearttalk_request_manual_upi_withdrawal`, `hearttalk_get_manual_upi_withdrawals`, `hearttalk_can_request_host_withdrawal`; no Cashfree payout call is active. Cashfree host payout buttons are hidden/disabled no-ops.
- SQL (latest migrations): active approved female host with approved video selfie; minimum ₹500; UPI ID regex; one open request; ledger hold; single-use UTR recorded by admin; `upi_qr_consumed_at` hides QR after payment.
- Cashfree payout functions return 410; database payout tables are preserved.
- No change made in this audit.

## 6. Frontend, Admin dashboard, Android
- Frontend: `escapeHtml` used for rendered user content; chat media uses signed URLs and escapes them; support messages inserted as plain text after render; no `eval`, `new Function`, or `document.write`; no service-role/secret literals in `index.html`, `admin/index.html`, `sw.js`.
- Admin: role checked with `verifyAdmin` and every admin RPC/RLS enforces `is_hearttalk_admin`; session stored by Supabase client in browser storage (standard). Session/content security relies on RLS and function auth.
- Frontend bug: the gift picker expects `data.status === "delivered"`; latest migration returns `"delivered"`, so OK. Older helper `heartTalkStoreAction` does not check status but uses the same RPC; fine.
- Voice notes in current `index.html` intentionally skip OpenAI moderation ("Free voice delivery"), while Edge Function `moderate-voice-message` still exists and is invokable by any signed-in user (cost risk; PR #52 adds only weak throttle).
- Live chat broadcast and messages: phone-number filter in client only for live chat; server trigger `contact_safety_guard` blocks phone numbers on `messages` inserts, but Realtime broadcast live chat has no server-side filter. Broadcast payload renders with `textContent`, so no XSS.
- Android: PR #51 + follow-up commits harden navigation, bridge access, file chooser, media capture, explicit intents, backup, Safe Browsing; native Google Sign-In uses `GetGoogleIdOption` first with legacy chooser fallback; permanent Google config checklist in `android-app/README.md`. Release signing needs owner secrets and release SHA-1 in Google Cloud; not done.
- Android Gradle build verified in GitHub Actions for debug APK and unsigned AAB; signed builds blocked by missing owner secrets. No physical-device Google Sign-In test was done.

## 7. LiveKit, calls, chat, notifications, Realtime
- LiveKit token authorizes room host/member; live chat uses Realtime broadcast with no persistence; gift events use `postgres_changes`.
- Call push verifies caller and ringing age <= 60s; PR #52 caps token loop at 20.
- `send-hearttalk-push` sequential loop is the main scaling risk (see above).
- Realtime channels filter wallet ledger by `user_id`; RLS still applies.
- Scheduled push has two implementations; keep only the secret-based one for cron if the owner updates the scheduler.

## 8. Staging-only load test
See `docs/STAGING_LOAD_TEST_PLAN.md` and `scripts/load/staging-load-test.mjs`. The script refuses production hosts and defaults to a dry run. No load test was run because no staging project exists yet.

## 9. Remaining blockers requiring owner action
1. Apply or revert PR #50 production function deployment safely (see section 1).
2. PR #50 migrations review/application; PR merge decisions.
3. Add signing secrets and release OAuth SHA-1; test Google Sign-In on a device.
4. Connect read-only Supabase audit access to verify live RLS/SECURITY DEFINER grants/indexes.
5. Update pg_cron/secret for `dispatch-scheduled-push` (or remove duplicate dispatcher).
6. Create a separate staging Supabase project for load and security tests.
7. `deploy-cashfree-webhook.yml` should not deploy on arbitrary pushes; owner approval needed because editing its path triggers deployment.

# HEARTTALK — MASTER PROGRESS

Last updated: 2026-11-26
Repository: https://github.com/pakavijaya0169-ux/hearttalk-website
Live website: https://pakavijaya0169-ux.github.io/hearttalk-website/
Supabase project: `dognojmymhlaewrjqswz`
Supabase dashboard: https://supabase.com/dashboard/project/dognojmymhlaewrjqswz

> Purpose: This file is the handoff record for continuing HeartTalk work across ChatGPT conversations. Update it after every meaningful code, database, deployment, or testing change. Never store API keys, passwords, access tokens, or other secrets here.

## Working preferences
- User prefers Telugu / simple transliterated Telugu.
- Work one step at a time; be concise and avoid unnecessary explanations.
- User is a beginner and does not use a terminal.
- When possible, inspect and modify the GitHub repository directly rather than asking the user to edit code manually.
- Never claim deployment or testing succeeded unless verified.
- Never ask the user to paste secrets into chat.
- Explain exactly what the user needs to click or verify, one step at a time.

## Technology
- Frontend: HTML/CSS/JavaScript PWA hosted with GitHub Pages.
- Backend: Supabase (Postgres, Auth, Edge Functions).
- Payments: Cashfree Payment Gateway integration (do not confuse with Cashfree Payouts).
- Other planned/used services: Firebase messaging and LiveKit.

## Verified completed work

### Coin packages
The seven active coin packages and UI display were implemented. User confirmed the SQL migrations ran successfully and verified seven active rows.

| Price | Base coins | Bonus coins | Total coins |
|---:|---:|---:|---:|
| ₹20 | 20 | 5 | 25 |
| ₹40 | 40 | 10 | 50 |
| ₹100 | 100 | 20 | 120 |
| ₹150 | 150 | 20 | 170 |
| ₹200 | 200 | 25 | 225 |
| ₹500 | 500 | 30 | 530 |
| ₹1000 | 1000 | 50 | 1050 |

Related migrations:
- `supabase/migrations/202611240002_replace_coin_packages.sql`
- `supabase/migrations/202611240003_coin_packages_public_read_policy.sql`

Relevant commits:
- `0d438d18b62182ea19781c8a20835ab429823788` — initial package UI
- `42f306df218d0119a0609b055e36d4c0ec0b8bbb` — base/bonus display
- `eb790b8d886c460a7969bd7af198936fa09a9a16` — final seven-package migration
- `3a49584e6f914e8ba97af54c87e690d46bae5c5e` — public read policy migration

### Cashfree webhook deployment automation
- GitHub Actions workflow: `.github/workflows/deploy-cashfree-webhook.yml` (updated to deploy both `cashfree-webhook` and `create-cashfree-order`; supports manual `workflow_dispatch` and push changes to the workflow file).
- Repository secret `SUPABASE_ACCESS_TOKEN` was configured by the user. Do not request or expose its value.
- Workflow was corrected to use `--yes` and Supabase CLI version `2.58.5`.
- Latest workflow commits: `c800a52b9c370a157af6c11e1afe7780f4733af4` (adds `create-cashfree-order` deployment step), `2411d1235f9cbe651696e4179c9300224e88faa8` (adds workflow-file push trigger).
- Earlier verified runs: `45538444752` (`cashfree-webhook`) and `45539058729` (`cashfree-webhook` + `create-cashfree-order`).
- Latest workflow commit: `660d7d77bed95b1df51f2c44a3476e18ea17cb12`.
- Latest deployment run: `45539338698` — https://github.com/pakavijaya0169-ux/hearttalk-website/actions/runs/45539338698.
- **Verified success on 2026-11-25:** all three deployment steps succeeded in run `45539338698`: `cashfree-webhook`, `create-cashfree-order`, and `verify-cashfree-payment`. The overall `deploy` job completed with conclusion `success`.

### Cashfree webhook code/config notes
- Webhook handler was fixed so `clientSecret` is declared before use.
- Test events without a HeartTalk order ID are acknowledged with HTTP 200 after signature verification.
- Webhook secret lookup supports `CASHFREE_WEBHOOK_SECRET` with fallback to `CASHFREE_CLIENT_SECRET`.
- Recommended before production: set `CASHFREE_WEBHOOK_SECRET` to the actual webhook signing secret from Cashfree.
- `supabase/config.toml` contains:
  ```toml
  [functions.cashfree-webhook]
  verify_jwt = false
  ```
  This allows Cashfree server-to-server webhook requests.

## Current Cashfree integration state

### Code
- GitHub version of `create-cashfree-order` supports both sandbox and production API endpoints:
  - Sandbox: `https://sandbox.cashfree.com/pg/orders`
  - Production: `https://api.cashfree.com/pg/orders`
- GitHub version of `verify-cashfree-payment` also supports sandbox and production and verifies payment server-side before crediting coins.
- Frontend invokes `create-cashfree-order` and starts Cashfree checkout using the returned environment.
- The earlier sandbox-only `create-cashfree-order` deployment has been superseded by the successful deployment in run `45539338698`.
- User previously reported `CASHFREE_ENV=production`. The actual credential environment and approval status still need verification; do not assume live credentials are valid.

### Account / approval
- Cashfree Payouts product was rejected. This does not automatically mean Cashfree Payment Gateway is rejected.
- Cashfree dashboard previously showed no transactions.
- Do not initiate a real-money production payment until Cashfree Payment Gateway live approval, live API credentials, webhook signing secret, and production configuration are confirmed.
- Sandbox testing should be done first.
- Never misrepresent HeartTalk's business model to a payment provider. The app is a social communication platform with chat/audio/video and host earnings/withdrawals; disclose this accurately.

## Next work — do in this order

1. **Completed:** latest `cashfree-webhook`, `create-cashfree-order`, and `verify-cashfree-payment` deployed successfully to Supabase via GitHub Actions run `45539338698` (all three deploy steps individually verified successful).
2. **Code review completed:** frontend return URL invokes `verify-cashfree-payment` with the order ID after the signed-in session initializes; the Edge Function checks the authenticated owner, Cashfree PAID order, amount/currency, successful payment, then calls the service-role-only RPC.
3. **Verified on 2026-11-25:** user ran a read-only query in the Supabase Production SQL Editor; it returned `credit_verified_cashfree_coin_purchase` as a `FUNCTION`. A second read-only query confirmed `SECURITY DEFINER = true`, `anon EXECUTE = false`, `authenticated EXECUTE = false`, and `service_role EXECUTE = true`.
4. **Production readiness blockers:** Cashfree Payment Gateway live approval, live API credentials, correct webhook signing secret (`CASHFREE_WEBHOOK_SECRET`), `CASHFREE_ENV=production`, and remote RPC migration status must be confirmed before a real charge.
5. Do not test real money until all blockers are verified. Then perform one small controlled live payment and verify exactly-once wallet credit.

### Manual UPI QR host withdrawal implementation (2026-11-25)
- Added migration `supabase/migrations/202611250001_manual_upi_qr_host_withdrawals.sql`; it updates `hearttalk_get_manual_upi_withdrawals()` to return host UPI ID and account holder name with each request. Existing request RPC reserves earnings in `hearttalk_host_cash_ledger` at creation; rejection releases the reserve; paid requests require an approved status and unique UTR.
- Updated host withdrawal history to display a fixed-amount UPI QR for active pending/approved requests, using UPI ID, exact INR amount, account holder name, and a request-specific transaction reference.
- Updated admin withdrawal queue to display the QR only after approval; admin scans/pays manually, enters bank/UPI UTR, then marks the request paid.
- QR is a payment intent, not an automatic transfer or a technical one-time payment token. HeartTalk prevents duplicate request finalization and duplicate UTR; it cannot prevent a payer from scanning the same UPI QR repeatedly. Admin must verify actual bank debit/credit and use the correct unique UTR.
- **Deployment verified:** GitHub Pages run `45550755796` completed with `success` for commit `d977812d962d14948b38aaa67e6979b1efc5c6b4`.
- **User confirmed:** the new migration `202611250001_manual_upi_qr_host_withdrawals.sql` was run successfully in Supabase Production SQL Editor.
- **Still needs functional verification:** test a valid host withdrawal request, confirm QR amount/UPI details, approve it in admin, record a real UTR only after an actual transfer, and verify the balance/reservation lifecycle. No withdrawal has been paid or tested.

## Other product decisions / requirements to preserve
- **Current business rule (2026-11-26):** eligible User↔approved Host call and gift revenue share is Host 50%, HeartTalk 50%. This supersedes older 60/40 and 70/30 notes for new eligible earnings.
- Chat is completely free: 0 coin deductions and 0 new Host earnings. Preserve all historical chat earnings and cash-ledger rows.
- Call pricing (superseded on 2026-11-28): voice 1 coin per completed 60 seconds; video 2 coins per completed 60 seconds; partial minutes are not rounded up. The male User pays for calls in either direction; Host wallet is never charged. The `hearttalk_end_call` function uses floor-based completed-minute billing.
- New eligible call/gift revenue split: 50% Host / 50% HeartTalk. This supersedes prior 60/40 and 70/30 splits for new earnings.
- Login bonus: 10 coins for male Users only; female Hosts receive 0 login bonus. Recharge UI/packages are visible only to male Users; Hosts cannot recharge.
- Product goals include chat, audio/video calls, live streaming, wallet/coins, gifts, admin dashboard, host earnings, withdrawals, moderation and safety.
- User wants horizontal scrolling host profiles on the home screen and language-based host discovery.
- App store positioning must accurately describe social communication/friendship. Do not disguise a dating or paid-host model if that is what the actual functionality amounts to; review platform policies carefully.

## Important security rules
- Never write secrets or tokens into this file, source code, logs, screenshots, or chat.
- The GitHub Actions secret name is `SUPABASE_ACCESS_TOKEN`; its value must remain private.
- The user created a Supabase Personal Access Token with broad project access and no expiry. Recommend revoking/rotating it if it is exposed or no longer needed; do not request its value.
- Do not run production payment tests without explicit confirmation of provider approval and correct live credentials.

## Handoff instruction for the next ChatGPT conversation
Read this file first, then inspect the live GitHub repository and latest GitHub Actions runs before changing anything. All three Cashfree Edge Functions are deployed successfully (run `45539338698`). Frontend verification invocation has been inspected. The 2026-11-26 business-rules migration execution result is unconfirmed; verify the SQL Editor result and inspect production schema before further billing work. Verify Cashfree live approval/credentials/webhook signing secret before any live charge. Never expose secrets or run a production payment without those checks.


### Google sign-in implementation (2026-11-25)
- Added a **Continue with Google** button to the main HeartTalk email-auth modal in `index.html`, preserving the existing email OTP login.
- Added Supabase Auth OAuth call using provider `google` and redirect back to the current HeartTalk page. This adds the frontend flow only.
- **Required manual configuration before Google login can succeed:** enable Google provider in Supabase Authentication > Providers, add Google OAuth Client ID/Secret from Google Cloud, and allow the deployed website redirect URL in Supabase Authentication URL Configuration. Do not put OAuth client secret in frontend code.
- GitHub Pages deployment must complete after the commit; then test Google sign-in on website and APK WebView.

### Admin dashboard audit + Step 1 implementation (2026-11-26)
- Inspected the current `admin/index.html`, the admin foundation/completion migrations, support/error center, analytics SQL, rich push campaign SQL, call session schema, live-room schema, live-room membership schema, chat billing migration, and call/live-room policy migrations.
- Existing Admin modules found: User Registry, Coin Recharge, Profile Review, Host Approvals, Security & RBAC, Reports + audit history, Customer Support, App Errors, Analytics & Revenue, Host Withdrawals, Notifications, Offers, and Commerce.
- Audit gaps confirmed in current code/schema:
  - Staff role records exist, but the Admin UI itself states these roles do not yet grant scoped tool permissions.
  - Push campaigns can be saved/queued, but real delivery depends on device token registration, FCM sender configuration, and scheduled worker health.
  - Analytics reads verified payment transaction records; manual UPI revenue still requires bank reconciliation.
  - Existing admin call/commission logs are historical; there was no unified live operations view for active calls, chats, and rooms.
  - Live-room admin termination needs separate provider-side LiveKit cleanup verification; updating the database room status alone must not be described as proof that the provider room was destroyed.
- **Step 1 code added:** migration `supabase/migrations/202611260001_admin_live_operations_control.sql` adds admin-only RPCs for active call/chat/live-room monitoring and audited admin end-call/end-room actions. It is additive and does not delete or rewrite historical records.
- **Step 1 UI added:** `admin/index.html` now has a Live Operations tab showing active calls, active chat billing sessions, live/scheduled rooms, active member counts, and audited end controls.
- Git commits: SQL migration `c60c2296b09283b5ec368f1c4bc71e42821b2d6c`; Admin UI `19c985da0da6a65635a215dc33ac20be4fa22fe8`.
- **Not yet live/verified:** user must run the new migration in Supabase SQL Editor, then test the Admin Live Operations tab. Do not claim its RPCs are active until SQL execution succeeds.
- **Important limitation:** admin end-call changes `call_sessions.status`; clients poll status and should exit. Admin end-room updates `live_rooms` and member `left_at`; LiveKit provider-side teardown still needs verification.
- Next implementation after Step 1 verification: Step 2 Financial Control Center with read-only reconciliation first, then guarded adjustments/exports; do not change existing wallet, host ledger, or withdrawal history.


### Business rules implementation — free chat and 50/50 call/gift split (2026-11-26)
- Added migration `supabase/migrations/202611260004_free_chat_50_50_call_billing.sql` (commits `dda39312971514f3fe9a3f13d1c8c1ffb7b711a4`, amended `7d58961a937c599da0ef0fcbdea5ac9fd84aeb4a`).
- Chat end-billing now records elapsed time but charges 0 coins and awards 0 new chat earnings. Existing chat sessions, earnings, wallet entries, and cash ledger history are preserved. The trigger that would turn future chat earnings into withdrawable cash is removed; historical rows are not deleted.
- Eligible call billing is server-side in `hearttalk_end_call`: male User is payer regardless of who initiated; only an approved/active Host with approved live-selfie can earn. Voice = 2 coins per started minute; video = 5 coins per started minute; partial minutes round up. If User balance is insufficient at call end, the call still ends but no coins are charged or earned; billing status is marked `insufficient_coins`. This end-of-call-only check is a known billing risk; implement pre-call balance reservation/authorization before production.
- New call earnings are recorded once per call and converted into Host cash ledger at the existing ₹0.50 per Host earning coin. Gift RPC keeps the existing 3-argument idempotency key used by the frontend and applies 50/50 to new gifts.
- **Execution status:** user reported running this migration in Supabase SQL Editor, but the SQL Editor result has not yet been confirmed. Do not mark it applied until the user shares `Success. No rows returned` or the actual error output. A GitHub commit alone does not change the production database.
- **Important verification still required:** confirm exact production schema/permissions and migration result, then test both call directions (male calls Host and Host calls male), audio/video durations, insufficient balance, duplicate end-call retry, free chat, gift retry, and verify the cash ledger/withdrawal balance. Existing balances and withdrawal records must remain unchanged.
- **Migration review correction:** `public.hearttalk_gift_requests` is already created by earlier migration `202611190006_gift_duplicate_charge_protection.sql`, and `hearttalk_chat_sessions.status` explicitly allows `no_charge` in `202611190007_chat_billing_sessions.sql`. For safety, the 2026-11-26 billing migration was amended to create the idempotency table with `IF NOT EXISTS` as well. The call table status constraint does not include `busy`; the migration now maps a requested `busy` end state to the valid database status `missed`.
- **Live database limitation:** repository files confirm these definitions exist in the migration history, but do not prove the corresponding migrations were applied to the user's Supabase project. Verify live table/function state in Supabase before testing calls or gifts.
- Cashfree Payment Gateway remains the coin-recharge provider already integrated through `create-cashfree-order`, `verify-cashfree-payment`, and `cashfree-webhook`. Production readiness still depends on provider live approval, live credentials, actual webhook signing secret, and production environment. Cashfree Payouts remains restricted; do not represent payout transfers as enabled.

## 2026-11-28 — Full audit, native background calls, push path and startup race fixes

### Android background call support (code merged; Gradle build verified)
- Added native HeartTalkCallService in android-app/app/src/main/java/com/hearttalk/app/HeartTalkCallService.java.
- Native foreground service posts an ongoing HeartTalk call notification and holds a partial CPU wake lock while the call is active; it releases the lock when the call ends.
- MainActivity exposes a trusted-origin-only JavaScript bridge (HeartTalkNative.startCall/stopCall).
- Video calls enable Android Picture-in-Picture (auto-enter on Android 12+, onUserLeaveHint fallback on Android 8–11); PiP WebView layout keeps remote video and self-preview visible.
- Manifest declares foreground microphone/camera service types, WAKE_LOCK and PiP activity configuration.
- App version 1.2.0 / versionCode 3. WebRTC local media calls native bridge in APK; cleanup stops the native service. Ordinary web behavior remains unchanged.
- Verified: Android Gradle build run 46109514778 completed success; artifact 15249172204 (debug APK), extracted to /mnt/data/HeartTalk-debug.apk.
- Not yet verified: physical-device continuity switching to WhatsApp/Gallery, screen off, battery optimization, incoming calls while app closed, or PiP across Android/OEM versions. Gradle build alone does not prove device-level media continuity. APK is debug, not signed release.

### Web frontend/PWA
- Updated frontend version to hearttalk-web-2026.11.28 and Service Worker cache to hearttalk-v11.
- Added heartTalkInvokeWhenAvailable guard for races where auth callbacks/view selection call promptHostSelfieAfterLogin, loadHostVerificationStatus, or loadForumFeed before later script definitions load. All 17 inline script blocks pass syntax checks.
- Old app_error_reports for hearttalk-web-2026.11.12 included 39 web + 7 Android promise reports for promptHostSelfieAfterLogin undefined; 2 web + 4 Android runtime reports for loadHostVerificationStatus undefined; 4 web runtime reports for loadForumFeed undefined. Latest source guards the early call sites.
- Pages workflow for commit b4d8200609242aaad0b6ea69be715eda19c2d97a was pending at handoff; verify final outcome and live smoke test. Unauthenticated home and Forums previously rendered without visible errors; authenticated flows remain untested.

### Incoming call push
- The frontend invokes send-hearttalk-call-push, but this function was missing from deployed Supabase functions.
- Deployed GitHub source to Supabase as send-hearttalk-call-push ACTIVE v1, verify_jwt=true.
- Function authenticates caller, confirms caller owns a currently ringing call (maximum 60 seconds), loads enabled recipient FCM tokens, and sends an FCM HTTP v1 high-priority notification.
- Critical remaining configuration: the Firebase service-account key in the uploaded JSON was revoked in Google Cloud because it was exposed. Verify and rotate Supabase Edge secret FIREBASE_SERVICE_ACCOUNT_JSON using a new key securely (never request JSON/key in chat). Until updated, FCM delivery is not verified and push may fail.

### Supabase security audit
- Applied and verified ALTER FUNCTION public.set_profile_updated_at() SET search_path = '' in production. Matching migration added as supabase/migrations/202611280005_set_profile_updated_at_fixed_search_path.sql.
- Security Advisor no longer reports this mutable search_path warning.
- Advisor still reports 16 RLS-enabled tables without client policies (ACL checks show no anon/authenticated table grants except authenticated SELECT on hearttalk_manual_upi_recharges, still blocked by RLS with no policy); 7 anon-executable SECURITY DEFINER trigger/internal functions; 89 authenticated-executable SECURITY DEFINER RPCs; leaked-password protection disabled. Do not blanket revoke access or create broad RLS policies. Audit each function/role and enable leaked-password protection with owner approval.
- Performance Advisor reports 54 missing foreign-key indexes, 76 auth RLS initplan warnings, 15 unused indexes, and 8 multiple permissive policy warnings. Review individually before changes.
- Cashfree Payment Gateway functions/credentials were left untouched. Legacy Razorpay functions remain in place but are not used by the current frontend; do not delete without dependency confirmation.

### Next verification order
1. Confirm GitHub Pages workflow 46109652222 completed successfully and smoke-test the new release.
2. Securely rotate Supabase Edge secret FIREBASE_SERVICE_ACCOUNT_JSON with a new Firebase service-account key.
3. Install debug APK 1.2.0 and test voice call -> Home -> WhatsApp/Gallery -> return; video call -> Home -> PiP; end call from both sides; screen-off and permission behavior.
4. Test logged-in paths: Host selfie onboarding/status, chat media, voice/video calls and completed-minute billing, gift delivery and 50/50 earnings, manual UPI withdrawal flow, Cashfree sandbox purchase/webhook credit, admin moderation and notifications.
5. Continue per-function SECURITY DEFINER and RLS audit; never apply blanket changes.


## 2026-11-28 — Follow-up production audit and fixes

### Verified production fixes
- Read-only production log review identified repeated HTTP 403 responses for `GET /rest/v1/hearttalk_gift_catalog`. Root cause: RLS was enabled, but authenticated users had no SELECT grant and no active-gift read policy.
- Applied additive Supabase migration `gift_catalog_authenticated_read_access` (version `20261128053053`): grants SELECT only to `authenticated`, adds an RLS policy for `active = true`, keeps anonymous SELECT disabled, and leaves purchase RPC validation unchanged.
- Verified with SQL: authenticated SELECT is granted, anon SELECT is false, RLS is enabled, and authenticated role sees 12 active rows only.
- Matching versioned SQL sources were added under `supabase/migrations/`: `20261128053053_gift_catalog_authenticated_read_access.sql` and `20261128053058_admin_live_gift_metrics.sql`. GitHub commits: `6c207b620cb3c6279ebdd0ccc4bf8d9bf64adb6c` and `29b97cbd34a7fc4d7adcfc38a2de7add0ff9c1ff`.
- Post-deployment `app_error_reports` query (from 2026-11-28T04:56:45Z onward) returned no rows. This is not a substitute for signed-in functional testing.
- Admin User Registry mapping fix commit: `235d8cd8fd264a24833940a82cb1f00803e9d3c4`. Pages run `46112691833` succeeded for build and deploy. The public smoke test was unauthenticated; user registry Block/Unblock actions still need a real admin browser verification.

- Production Admin UI called `admin_get_live_gift_metrics`, but that RPC was absent from the live database. Restored the original aggregate admin-only function from repository migration `202611210001_admin_live_gift_metrics.sql` as additive migration `admin_live_gift_metrics` (version `20261128053058`).
- Verified RPC permissions: SECURITY DEFINER, anon EXECUTE false, authenticated EXECUTE true, with internal `is_hearttalk_admin()` check. Simulated admin-context call returned the existing aggregate of 18 Host reward coins and 2 gifts.
- Live gift ledger/constraint audit: current constraint requires `host_share_coins = coin_price` and `platform_share_coins = coin_price`, while each side's cash value is `coin_price * 50 paise`. Both existing rows satisfy the intended ₹0.50 + ₹0.50 accounting. Two historical constraint failures were observed during the transition; no additional constraint change was made.

### Admin User Registry ID/date mapping fix
- Production function `admin_list_user_registry` returns `user_id` and `registered_at`; Admin UI expected `id` and `created_at`. Live Postgres logs showed two RPC failures caused by `target_user_id = "undefined"`.
- Updated only the normalization line in `admin/index.html`: maps `user_id` to `id` and `registered_at` to `created_at`, retaining existing properties and UI behavior.
- Commit: `235d8cd8fd264a24833940a82cb1f00803e9d3c4`.
- GitHub Pages run `46112691833` completed successfully: build, deploy, and report-build-status all succeeded.
- Read-only website smoke test completed after deployment: public homepage loaded, Home → Forums → Home navigation worked, Forums sub-tabs rendered, legal links were present, and no visible uncaught JavaScript errors were encountered in the unauthenticated test. Authenticated user/host/call/purchase flows were not tested by this smoke test.

### Current audit limits / remaining verification
- The latest Supabase migration API reports 14 tracked migrations after these two additions; this is not equivalent to proving every older SQL Editor migration is absent. Verify each important production object directly rather than relying on the migration count.
- The frontend currently invokes 9 Edge Function endpoints; all 9 were found ACTIVE in Supabase at this audit.
- Security Advisor still reports 7 anon-executable SECURITY DEFINER functions, 90 authenticated-executable SECURITY DEFINER functions, and leaked-password protection disabled. Review each function's intended caller and auth check individually; do not blanket revoke.
- Performance Advisor still reports 54 unindexed foreign keys, 76 RLS initplan warnings, 14 unused indexes, and 8 multiple permissive-policy warnings. No bulk index or policy changes were made.
- Cashfree Payouts remains sandbox-only. No payout transfer was initiated; the read-only connectivity check has not yet been confirmed through the Admin UI. The initiation handler keeps requests in `processing` after ambiguous/non-OK provider responses, so implement/verify a safe reconcile-and-recovery flow before any sandbox transfer tests.
- Firebase Google Cloud service-account key list was read-only verified: two active keys remain; the two old exposed IDs are absent. Supabase secret `FIREBASE_SERVICE_ACCOUNT_JSON` still needs secure rotation with a new credential through the Dashboard. Do not put its JSON value into chat or GitHub.
- Physical Android tests remain outstanding (background call continuity, screen off, PiP, notification permission, battery optimization, incoming call when app closed). The current APK artifact is debug, not a signed release.
- No claim that the entire app is bug-free or production-ready is warranted until authenticated end-to-end tests are completed.


## 2026-11-28 — Cashfree payout reconciliation and call-balance authorization

### Cashfree payout reconciliation and failure recovery
- Live payout request table was empty at audit time; no payout rows or Host cash-ledger balances were changed.
- Added migration `20261128054932_cashfree_payout_safe_reconciliation_recovery`: stores original initiation HTTP status and last-check timestamp; adds service-role-only recovery RPC. Reserved earnings are released only when Cashfree definitively rejected initiation with a non-ambiguous 4xx and GET of the exact same stable transfer ID returns 404. Network errors, timeouts, 5xx, 408/409/425/429 and ambiguous 404 responses remain reserved for manual review. Recovery writes an auditable ledger release and admin audit event.
- Added migration `20261128055020_cashfree_payout_admin_reconciliation_visibility`: finance-protected Admin RPC returns the reconciliation fields.
- Added Edge Function `reconcile-cashfree-host-payout` ACTIVE v1, verify_jwt=true. It only GETs the existing transfer ID, validates ID/amount/INR/status, and applies the existing idempotent status RPC. It never posts a new transfer.
- Updated `initiate-cashfree-host-payout` ACTIVE v4 to persist the original Cashfree HTTP status for guarded recovery.
- Added Admin Dashboard action “Verify Sandbox Status” for processing payout requests. It invokes reconciliation only; it does not retry.
- Verification: migration columns exist; recovery RPC is SECURITY DEFINER but callable only by service_role (anon/authenticated EXECUTE false); admin list RPC includes the new metadata; simulated admin list returned an empty request list. No Cashfree transfer was initiated.
- GitHub commits: reconciliation source `d46a64f1be7dd100bb29a796e3464be6677e1926`; initiation source update `eafed00bc8a893177d1897dd8953d737044f3f86`; Admin UI final quoting fix `d1b8781a477c7cd9918ca9948568a95a8e79bf70`; migration sources `c47e7301601216587feebb7163f8b37deaca5e62` and `bd56c22e5913f335381ca368075a04b59bd00728`.

### Call balance reservation and unused coin refunds
- Added and applied production migration `20261128055434_call_minute_reservation_and_unused_coin_refunds`.
- New eligible male User ↔ approved active Host calls reserve the payer’s currently available coins when the callee accepts. Voice reserves in full one-coin-per-minute units; video reserves in full two-coin-per-minute units. In either call direction, the male User pays; the Host wallet is never charged.
- At call end, only fully completed minutes are charged. Unused reserved coins are returned through a unique refund ledger reference. Host earnings/cash credits are recorded only for charged completed minutes using the existing 50/50 accounting trigger. Calls created before the migration (reserved_coins=0) retain the legacy end-of-call billing path; historical rows were not rewritten.
- Added participant-only `hearttalk_enforce_call_reservation` to end a new call when its prepaid whole-minute window is exhausted. Frontend checks this periodically during an accepted call and displays insufficient-balance / reserved-limit messages.
- Test results, each run in a transaction and rolled back:
  - Voice call, 90 seconds: charged 1 completed minute; remaining reservation refunded.
  - Video call, 120 seconds: charged 4 coins; remaining reservation refunded.
  - Video with only 1 available coin: acceptance blocked as insufficient_coins.
  - Voice with 1 reserved coin after the next completed-minute boundary: auto-ended and settled one coin.
- Post-test production check: active calls 0; reservation/refund test ledger rows 0; existing call history remains 163 rows.

- Added exact prepaid-minute cutoff correction as migration `20261129022401_call_reservation_exact_minute_cutoff`; the call is ended when elapsed seconds reach the total reserved whole-minute window. Source: `supabase/migrations/20261129022401_call_reservation_exact_minute_cutoff.sql`, commit `c534265453dfa0b54683dccba9764502e218e18b`.
- Rollback test verified no early ending at one second before the prepaid window and successful settlement exactly at the threshold.
- Latest GitHub Pages build/deploy/report all succeeded: run `46215626161`, main commit `c534265453dfa0b54683dccba9764502e218e18b`.
- Final production audit after rollback tests: active calls 0; call reservation test ledger rows 0; 163 historical call rows retained; Cashfree payout requests 0; cutoff function active; all four Cashfree Payouts Edge Functions ACTIVE (initiate v4, reconcile v1, webhook v1, read-only config check v1).
- Remaining call-reservation resilience: `pg_cron` and `pg_net` are not installed in this Supabase project. Client-side enforcement is deployed, but no database-scheduled server-side sweep is configured to release/settle reservations if both participants close the app before the client check runs. Assess/enable a supported scheduler or add an externally scheduled worker before production launch.

- Migration source saved to GitHub: `supabase/migrations/20261128055434_call_minute_reservation_and_unused_coin_refunds.sql`, commit `922d07fda096bed6fbed8b831dbfdff7ff524adf`.
- Frontend reservation integration commit: `4660bb7a9c47d5013981967fa7837418f5febcbd`. Pages run `46114242567` completed successfully on that frontend commit.
- Pending real-device verification: test actual logged-in User↔Host voice/video calls on web and Android, network changes, app background/PiP, notification behavior and end-call settlement. Rollback SQL simulation is not a substitute for live media tests.


## 2026-11-29 — Manual UPI withdrawal QR one-request lifecycle

### Chosen payout workflow
- User explicitly selected manual UPI payout instead of Cashfree automated payout transfers.
- Manual Host withdrawal remains the active path: Host enters amount, UPI ID and account-holder name; minimum ₹500; available Host cash is reserved at request creation; Admin reviews and approves; request-specific fixed-amount UPI QR appears; Host can share it with HeartTalk Support; Support scans and pays exact amount; Admin verifies actual successful transfer, enters UTR and marks Paid.
- Cashfree Host Payout UI is now hidden on Host and Admin screens. Existing Cashfree Payouts source, Edge Functions, webhook, database tables/migrations and sandbox code are retained—not deleted. Cashfree Payment Gateway coin-recharge code was not changed.

### Production manual UPI QR hardening
- Applied production migration `20261129035226_manual_upi_payout_single_use_qr_reference`.
- Added a unique immutable 34-character `upi_transaction_reference` per withdrawal request, plus `upi_qr_issued_at` and `upi_qr_consumed_at`.
- QR reference is created once per request and has a unique index. Host/Admin read RPCs expose the stored reference, not a reference re-derived from a truncated request UUID.
- QR is issued only when Admin approves the request. Host UI no longer displays QR for pending requests; Admin QR appears only for an approved request that has not been consumed.
- Admin Mark Paid now requires the request still be approved and unconsumed, records the actual UTR, sets `upi_qr_consumed_at`, writes audit history and closes the request atomically. Existing globally unique paid-UTR index prevents the same UTR being used for another request.
- Rejection releases the reserved Host cash exactly once using a unique source reference and closes the request.
- Applied migration `20261129035400_fix_manual_upi_id_validation_regex`: fixed the prior Postgres-invalid regex quantifier `{2,256}` to a valid value consistent with the 120-character UPI column limit. Before this fix, new manual withdrawal requests failed at regex compilation even for valid UPI IDs.
- GitHub migration source files saved:
  - `supabase/migrations/20261129035226_manual_upi_payout_single_use_qr_reference.sql` commit `9ecc6cedb4ccd42185db5dcb1e878b3dae44a76b`.
  - `supabase/migrations/20261129035400_fix_manual_upi_id_validation_regex.sql` commit `8ad6415d78bc2c3010e19cc79f9706c7a073254a`.
- Host UI update commit: `f28cc4d37854f33fb56a13f2c3aa3d34630a0fbc`; Admin manual QR UI commit `e439cd501addf28cdf50df4fc1e2caa58e6c77fe`; latest Admin hide-Cashfree-payout-panel commit `ef8db7e2949b7d5fe812068ef25b03a3fd64cdd5`.
- Rollback-only production SQL lifecycle test passed:
  1. valid Host withdrawal request accepted and unique reference returned;
  2. pending request did not issue a QR;
  3. Admin approval issued the QR timestamp and Admin list exposed the same stored reference;
  4. Admin Mark Paid consumed the QR;
  5. repeat Mark Paid on the same request was blocked;
  6. a new request received a different QR reference;
  7. a previously used UTR could not settle a second request;
  8. rejection released the reserved balance.
- Test was fully rolled back. Production audit afterwards: 0 payout request rows and 0 test cash-ledger entries. No actual UPI transfer or real payout was performed.

### Important one-time QR limitation
- HeartTalk enforces one-time use at the application/request layer: the QR is shown only on an approved open request and disappears permanently after Admin records the successful payment; the request cannot be marked Paid twice and a paid UTR cannot be reused.
- A standard static UPI QR image cannot be remotely disabled inside Google Pay/PhonePe/Paytm or a bank app. Someone who saved or screenshotted it could technically initiate another UPI transfer after the request is paid. Admin must check the payer's actual bank/UPI success and reconcile any duplicate external transfer. Strict rail-level expiring one-time payment QR requires a bank/PSP dynamic QR product, not a static manual UPI intent.
- No user/Host/Admin authenticated browser transaction or real payout has been completed yet. The SQL test used rollback-only fixtures and did not touch existing production balances.

### Next manual payout functional test
- Sign in as a verified active Host with at least ₹500 available cash; submit one ₹500 test request only when a real payment is intended.
- Sign in as Admin; approve the request; check Host QR and Admin QR show the same 34-character reference and exact amount.
- HeartTalk Support must scan/pay the exact amount externally; enter the real bank/UPI UTR only after success; Admin selects Mark Paid.
- Verify the QR disappears in both Host/Admin views and UTR is saved. Do not fake a UTR or use a production Host balance for automated tests.


## 2026-11-29 — Server-side abandoned call reservation cleanup

### Production implementation
- Applied migration `20261129035932_call_presence_heartbeat_and_server_side_reservation_sweeper`.
- Installed `pg_cron` 1.6.4 and registered active job `hearttalk-call-reservation-sweeper` to run every minute.
- Added private `hearttalk_call_presence` table with one heartbeat row per participant per call. RLS is enabled and direct client table access is revoked.
- A DB trigger creates both participant heartbeat rows when a call becomes accepted and removes them when the call ends.
- Added authenticated `hearttalk_touch_call`; only the signed-in participant can update their own presence record.
- Frontend now sends a heartbeat every 15 seconds during accepted calls.
- Cron-only `hearttalk_sweep_stale_call_reservations` closes accepted calls when either participant has stopped heartbeating for 45 seconds, or when a prepaid reservation reaches its time limit. It settles using the last confirmed heartbeat timestamp (not the later cron execution time), preserving completed-minute billing and refunding unused reservations.
- Updated `hearttalk_end_call` to preserve a scheduler-supplied `ended_at`; ordinary user-initiated call ends still use the current time.
- Permissions: heartbeat RPC is authenticated-only; scheduler function EXECUTE is granted to postgres only (not anon/authenticated/service_role).
- GitHub source: `supabase/migrations/20261129035932_call_presence_heartbeat_and_server_side_reservation_sweeper.sql`, commit `822ba24dfc520e97b44301685c01f34d39c14aab`.
- Frontend heartbeat commit: `b390777214558f1f43eb75e6f5d1be47e38fd898`.
- Rollback-only SQL tests passed:
  - both participant heartbeats stale: call closed at last confirmed activity (10 seconds from start), 0 coins charged and all reserved coins refunded;
  - fresh participants but one-coin voice prepaid limit reached: call closed at exactly 60 seconds and 1 coin charged.
- Test transactions were rolled back; production call history and wallets were not modified. Cron job is scheduled and enabled. End-to-end real device heartbeat behavior still requires authenticated user/Host testing.


## 2026-11-29 — Android signed-release preparation and remaining access blockers

### Android build and signed release
- Added optional release signing configuration to `android-app/app/build.gradle`. Existing debug build path remains unchanged and does not need private release keys.
- Added protected manual workflow `.github/workflows/android-release.yml`; it validates signing secrets, decodes a temporary keystore file, checks the key alias, runs `:app:assembleRelease`, verifies the APK using `apksigner`, calculates SHA-256, removes the temporary keystore copy, and uploads only the signed APK/checksum.
- Required GitHub Actions secrets (names only; values never committed or placed in chat): `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.
- README documents secure keystore creation, private backup, GitHub secret setup, workflow execution, and real-device checklist.
- Gradle commit: `d641888b2609c13e1aa01dea2d8cde0d4480d699`; release workflow initially added `631475b80fb649b3cc2e312689b8c6be78b4df1d`, path correction `a1068fdf2fd52b9031c6f4e8e25fd7472b48eba7`, and workflow trigger validation `8ee1b753e53ce9ae14d6ae370d0d87fe08a044ce`; release setup README commit `d86f51e65e1f7ccc433c502111dbccdbf529efde`.
- Release workflow run `46223073900` recognized and executed the signing-validation step, then stopped because the four GitHub secrets have not been configured. It correctly skipped building/uploading a purported signed APK. No keystore or signing passwords were generated or committed.
- Debug APK workflow succeeded on run `46223019793`, artifact `HeartTalk-debug-apk` (artifact ID `15294622582`, 3.8 MB, expires 2027-02-27). A further debug build for README commit `d86f51e65e1f7ccc433c502111dbccdbf529efde` was started as run `46223145598`; check final result.
- Physical Android device tests (Android 13/14/15+, mic/camera permissions, background/screen-off calls, PiP, notifications, battery saver, network handoff, force-close) are still pending and cannot be inferred from a successful Gradle build.

### Firebase push and secret rotation
- Supabase Edge Function `send-hearttalk-call-push` is ACTIVE v1, verify_jwt=true.
- Supabase project actions available in this connection do not include an Edge Function secret write/update operation. The browser profile has no Supabase Dashboard sign-in saved. Do not ask the user to paste Firebase service-account JSON or secret values into chat.
- Recent 24-hour Edge Function logs contain no `send-hearttalk-call-push` requests; Firebase FCM credential validity and delivery therefore remain unverified.
- Rotate by creating a dedicated new Firebase service-account key in Google Cloud, then set `FIREBASE_SERVICE_ACCOUNT_JSON` directly in Supabase Dashboard → Edge Functions → Secrets using the JSON content securely (never GitHub/chat). Test push to an authenticated device before retiring any old key that is still needed by other services. Previously exposed key IDs `982d36…` and `6604d6…` remain absent from the Google Cloud key list; two other active service-account keys were left untouched.

### Cashfree business decision
- Host withdrawals now use the manual UPI QR + admin payment confirmation path documented above. Cashfree Payouts transfer is no longer the active withdrawal method; corresponding UI is hidden, while its source/functions/data remain retained for future reference.
- Cashfree Payment Gateway functions `create-cashfree-order` v13, `verify-cashfree-payment` v13 and `cashfree-webhook` v5 remain ACTIVE; no coin recharge or live-money transaction was performed in this audit. A genuine Cashfree sandbox coin-recharge test still requires valid sandbox credentials and authenticated test account.

### Authenticated end-to-end testing
- Public read-only smoke test passed: Home rendered, all 8 bottom navigation tabs appeared, Home → Forums → Home navigation succeeded. An email-verification/auth popup with no visible close control appeared on unauthenticated page load; inspect during signed-in test.
- Production database tests and rollback simulations passed for payout request/approval/QR consumption/UTR duplicate prevention/rejection release, call reservation/refunds/auto-end, and the scheduled stale-call sweeper. Tests were rolled back; no real host payout or real bank transaction occurred.
- Signed-in browser testing for User, Host and Admin is still outstanding. It requires secure access to valid test accounts; never request passwords or OTPs in chat. User/Host/Admin real workflows, Firebase notification delivery, and Android physical-device tests must be completed before claiming app readiness.


## 2026-11-29 — Host withdrawal decision: manual one-time UPI QR only

### User's confirmed payout workflow
- Host withdrawals use **manual UPI QR only**. This replaces Cashfree Payouts as the Host withdrawal method. Cashfree Payment Gateway coin recharge is separate and remains unchanged.
- Existing Host flow: Host enters their UPI ID, account-holder name and withdrawal amount (minimum ₹500); the request reserves available eligible Host cash earnings in the Host cash ledger.
- Admin reviews the request and approves it. Approval issues its unique UPI transaction reference (`HT` + UUID-derived value) and the same request-specific fixed-amount UPI QR is shown in Host withdrawal history and the Admin withdrawal queue.
- Host may share that QR with the customer or HeartTalk Support. Support/customer scans it and manually transfers the exact amount. Admin must verify the successful UPI/bank transaction, enter the actual UTR and select Payment Done / Mark Paid.
- The database permits payment finalization only while status is `approved` and `upi_qr_consumed_at IS NULL`. On successful Admin settlement it sets `status='paid'`, saves UTR, sets `paid_at` and `upi_qr_consumed_at`, and writes an admin audit event. Unique UPI transaction reference and unique paid UTR indexes prevent a reference/UTR from being settled twice.
- Important limitation: a standard UPI payment-intent QR cannot be remotely disabled inside an external UPI app. HeartTalk can enforce one payment completion per request and prevent duplicate UTR settlement; the actual payer must not scan/pay the same QR twice, and Support/Admin must verify the bank/UPI receipt before marking paid.
- Verified live production table: 0 manual payout requests, 0 Cashfree payout requests, no paid rows missing consumed timestamps, no missing UPI references. No existing payout/ledger rows were changed.
- Rollback-only SQL lifecycle test passed:
  - temporary test balance → ₹500 request created and amount reserved;
  - Admin approve issued a unique QR reference;
  - simulated UTR set request to paid and consumed the QR;
  - second mark-paid on the same request was rejected;
  - a second request could not reuse the earlier paid UTR;
  - entire transaction was rolled back, so no payment, request, test credit or test balance remains.
- Disabled new Cashfree Host payout requests via production migration `20261129051023_manual_qr_only_host_withdrawals`; authenticated calls now receive a clear manual-QR-only error. Existing Cashfree payout data/tables/webhooks/history were not deleted.
- Deployed `initiate-cashfree-host-payout` as ACTIVE v5 with a JWT-protected 410 response (no transfer can be initiated). Cashfree coin-recharge Edge Functions were not changed.
- Cashfree Payouts UI panels remain hidden; manual UPI QR Host and Admin panels remain the active withdrawal path. Host and Admin copy was clarified to explain QR sharing, actual payment verification, UTR entry and one-time consumption.
- GitHub commits: SQL migration source `eee5ac81b06ed266d49acaa3911ef830d7e993a9`; Cashfree payout endpoint guard `029056421edad6e5795ed9227a3cfda800881ba0`; Host instructions `33146814535532dd8b0c9940c6b61f45e68e4223`; Admin instructions `628e72e15664fdaed8308b68ee36b8720fb0ce42`.
- Still required: real bank/UPI manual payment verification must be performed by the authorised Support/Admin team; the rollback test never sent money.


## 2026-11-29 — Server-side call scheduler and Android native heartbeat

### Existing server scheduler verified
- `pg_cron` is already installed (v1.6.4); no duplicate extension or cron job was created.
- Existing active job: `hearttalk-call-reservation-sweeper`, job ID 1, schedule `* * * * *` (every minute), command `select public.hearttalk_sweep_stale_call_reservations();`.
- Recent `cron.job_run_details` entries were all `succeeded` (runs 65–74 at audit time).
- Existing database migration `20261129035932_call_presence_heartbeat_and_server_side_reservation_sweeper.sql` provides private per-participant call-presence rows, authenticated `hearttalk_touch_call` RPC, call-accepted/ended triggers, and the server sweeper.
- Rollback-only integration test passed:
  - started a test voice call and accepted it;
  - both participants refreshed presence successfully;
  - sweeper left the fresh-heartbeat call active;
  - after setting both test heartbeats stale, sweeper closed the call using the last confirmed heartbeat time;
  - charge was limited to complete minutes and unused reservation was refunded.
  - entire SQL transaction rolled back; no call, reservation, refund or wallet test credit remains.
- `pg_net` is not installed, but it is not required for this database-only SQL cron job.

### Native Android heartbeat for WebView background throttling
- Existing issue: WebView timers can be throttled when Android is backgrounded; the 45-second server presence threshold could otherwise misclassify a valid background call as abandoned.
- Updated `HeartTalkCallService.java` to post authenticated `hearttalk_touch_call` REST requests every 15 seconds on a native scheduled executor while the foreground call service is active.
- Updated `MainActivity.java` bridge to accept the active call ID, current user access token, fixed Supabase URL and public publishable key from the trusted HeartTalk WebView. The token remains in memory; it is not written to storage or logs. An in-memory refresh path updates the token while WebView JS is active.
- Updated `index.html` to pass the current signed-in session to the native service and refresh the native in-memory token alongside the existing 15-second JS heartbeat.
- GitHub commits: service heartbeat `7371083062c2da5ae5da155f09544c62c9d9e780`; bridge parameters `aef1b0de0e765ea2e55f59625f5f2a4ad7b92aa9`; service token refresh `861778e33d84300c43b9e60d603fe4bc2c491463`; bridge signature correction `9b89db30470ca1aa6ffe87d423b1c8508757851c`; web call handoff `91d0dc948088553b55163ca205b6fbf33dbe1068`.
- Android debug Gradle build and APK upload succeeded for run `46228383193`, artifact `HeartTalk-debug-apk` (artifact ID `15297221770`, approximately 3.8 MB). The artifact is debug-signed, not a public signed release.
- GitHub Pages build/deploy succeeded for run `46228394420`.
- Physical Android verification remains outstanding: screen-off, app background, notification return, PiP, OEM battery saver, Android 13/14/15+, and Wi-Fi/mobile network handoff.

### Signed release and Firebase credentials still require owner-controlled secrets
- Signed Android release workflow was run previously and stopped at `Validate private signing configuration` because `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD` are not configured in GitHub Actions. Do not use a debug APK as a release or create a keystore on behalf of the owner. Configure these four repository secrets from the owner's secure keystore backup, then rerun `.github/workflows/android-release.yml`.
- Firebase Google Cloud old exposed key IDs remain revoked. A new `FIREBASE_SERVICE_ACCOUNT_JSON` has not yet been securely installed in Supabase; rotate it via a secure Dashboard/secret-management path without pasting JSON into chat.
- Authenticated real User/Host/Admin E2E tests and actual customer-to-Host manual QR bank transfer verification remain outstanding. SQL rollback tests do not establish that real payment apps or handsets behave correctly.


## 2026-11-29 — Manual UPI QR withdrawal and Android share handoff

### Manual Host withdrawal — confirmed flow
- Host submits a manual UPI withdrawal request (minimum ₹500), with their own UPI ID and account-holder name. The database reserves the exact requested cash amount in `hearttalk_host_cash_ledger`.
- The request has its own immutable `upi_transaction_reference`. Admin approval sets `upi_qr_issued_at`; the Host and Admin screens show the exact-amount UPI QR.
- Host UI now has `Share / Download QR`. Web browsers use Web Share/download; Android WebView uses the native Android Share Sheet bridge to send the PNG file to WhatsApp/Support.
- Support scans with the authorised company/support UPI account, transfers the exact amount once, checks the successful bank/UPI entry, and gives the actual UTR to Admin.
- Admin `Payment Done` requires a real UTR and an approved, unconsumed request. It atomically marks paid, sets `upi_qr_consumed_at`, writes an admin audit record, and blocks repeated processing. A separate unique DB index blocks reusing an already-paid UTR. Rejecting a pending/approved request releases the reserved amount.
- Important platform boundary is disclosed in Host and Admin UI: a static standard UPI QR cannot be remotely disabled inside an external UPI app; a saved screenshot may still be scanned again. HeartTalk enforces one-time request settlement and duplicate-UTR blocking, but Support must ensure only one actual UPI transfer is made. Do not promise that the UPI app itself rejects a second scan.
- Rollback-only SQL workflow test passed: request creation, admin approval/QR issue, Payment Done/QR consumption, repeated Payment Done blocked, duplicate UTR blocked across requests, rejection releases reserved cash. Test transaction rolled back. Live tables after test: 0 manual payout requests, 0 Cashfree payout requests, 0 test-credit rows.
- Current eligible Host balances observed were ₹9 and ₹1, below the ₹500 minimum; no real Host payout was attempted.
- Manual-only policy is enforced: `hearttalk_request_cashfree_payout` returns the manual-QR-only rejection. The former Cashfree initiator v4 source is preserved at `supabase/archive/initiate-cashfree-host-payout-v4.ts`; active `initiate-cashfree-host-payout` is now safe v6 stub returning HTTP 410 for automatic Host payout attempts. Cashfree coin recharge is unchanged.
- GitHub commits: Host QR share/download UI `8a4283dbeaab242e87b3c28d9eeb84ca5a07639d`; one-time QR wording `541fd79e13da493a9f91a1fe69820f820d7b6b6e`; Android-native bridge web caller `b999244310fe762b692c25ddfca1b0ca0f6c265b`; Android Java Share Sheet `09e0313438d1300e4701c18e979d9705854f4217`; manifest FileProvider `531e4595670fe42dd611c220a2866e8b9bfbfd90`; QR cache path `05b7b4947614c6a98771f1190e1d3244dbe4a4ed`; Cashfree host payout disable stub `e56305d6743d853ea4b8914ae4c0c068765c3143`.

### Call reservation server-side scheduler — now verified active
- Migration `20261129035932_call_presence_heartbeat_and_server_side_reservation_sweeper` installed `pg_cron` 1.6.4, presence table and RPC, call presence triggers, and server-side sweep function.
- Active cron job `hearttalk-call-reservation-sweeper` runs every minute and invokes `public.hearttalk_sweep_stale_call_reservations()`. Last recorded cron run returned `succeeded`.
- Browser and Android call clients heartbeat every 15 seconds while connected; the server ends calls after stale presence or the prepaid whole-minute reservation limit. Settlement uses last confirmed heartbeat and refunds unused coins.
- Audit snapshot after deployment: 0 accepted calls, 0 active presence rows, one active sweeper job.

### Android QR sharing and build
- Added native `HeartTalkNative.shareWithdrawalQr` bridge in `MainActivity.java`. It accepts only trusted HeartTalk origin and PNG data URL, writes into app cache, shares via AndroidX FileProvider URI, and does not expose arbitrary file paths. Added scoped `hearttalk_share_paths.xml` resource and manifest provider.
- Android debug Gradle build run `46229665818` succeeded on commit `05b7b4947614c6a98771f1190e1d3244dbe4a4ed`. Artifact `HeartTalk-debug-apk` exists (3,806,428 bytes; artifact ID 15296709970). This is not a signed release APK.
- Android real-device test still required for QR share into WhatsApp, Android 13+ notification permissions, incoming call push, screen-off/background call continuity, PiP, OEM battery saver and network handoff.
- GitHub Actions release signing requires the user's private keystore and four repository secrets: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. No keystore or passwords have been generated, collected, or committed.

### Remaining manual / credential-dependent work
- Firebase rotation: create a new Google service-account key, update Supabase Edge Function secret `FIREBASE_SERVICE_ACCOUNT_JSON` through Supabase Dashboard, test FCM push, then revoke the two old active service-account keys. Do not send JSON/private-key values through chat or GitHub.
- Authenticated browser tests for real User, Host and Admin accounts are still outstanding. DB role simulations and rollback-only SQL tests do not replace signed-in browser/device tests.
- Latest Pages workflow for commit `05b7b4947614c6a98771f1190e1d3244dbe4a4ed` was still queued at the time of this update; inspect workflow run `46229665907` before treating the latest Host QR-share and Android bridge caller as deployed on GitHub Pages.


## 2026-11-29 — Firebase push diagnostics and latest release checks

### Firebase credential diagnostic
- Added and deployed Admin-only Edge Function `check-firebase-push-config` v1 (verify_jwt=true). It reads `FIREBASE_SERVICE_ACCOUNT_JSON`, validates required JSON fields and expected Firebase project `hearttalk0169`, then obtains a Google OAuth token using the stored key. It returns only safe status fields (configured, project match, OAuth pass/fail, registered token counts, sanitized error code). It never returns/logs the private key, signed assertion, or OAuth access token and does not send notifications.
- Added **Verify Firebase Credentials** to the Admin → Notifications page; invokes the diagnostic and displays project match, OAuth status, and enabled device-token counts.
- Function commit `19b18761c6bd971326ca11d20f2a9b762665cbb7`; Admin UI commit `781521ae0ee3077ab5717c6bb255609ea74a22d3`; Edge Function deployed ACTIVE v1.
- Live DB audit found `hearttalk_push_tokens` currently has 0 total/enabled tokens across 0 users. Therefore no actual notification delivery can be tested until a signed-in Web/Android user grants notification permission and registers a token.
- Google Cloud service-account audit from earlier session: two active keys remain; the two old exposed key IDs are absent. Do not revoke the remaining active keys until a new key is generated and the Supabase secret is updated and verified.
- Supabase Dashboard sign-in handoff has been opened for the user. After the user signs in and saves the secure session, run the Admin credential diagnostic; then create a new key in Google Cloud, update Supabase Edge Function Secret `FIREBASE_SERVICE_ACCOUNT_JSON`, run the diagnostic again, and only then revoke the old active keys. Never paste the service-account JSON into chat or GitHub.
 
### Deployment verification
- Latest manual-QR/Android-source GitHub Pages run `46229821052` succeeded on commit `7953460f78d43615497519d2db387cc4c1260861`.
- Latest Web public smoke test `e369d6a2-a561-4fb5-8f05-b2202800113e` passed: Home, Store, Forums and all 8 bottom navigation items loaded; no visible runtime errors. Store/Forums user data remained correctly login-gated because no sign-in was attempted.
- Android debug APK run `46229665818` succeeded on commit `05b7b4947614c6a98771f1190e1d3244dbe4a4ed`; artifact `HeartTalk-debug-apk` (artifact ID 15296709970, 3,806,428 bytes). Android device validation is still outstanding.
- Admin Firebase credential diagnostic UI commit `781521ae0ee3077ab5717c6bb255609ea74a22d3` Pages deploy run `46230646678` build/report steps succeeded and deploy step was still running at the time of this update.
- Signed release APK has not been built. Protected workflow requires user-owned upload keystore and four GitHub Actions secrets (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`). The keystore must be backed up by the user and never committed into the repository.


### 2026-11-29 — Supabase sign-in confirmed; Firebase key audit
- User completed the secure Supabase Dashboard sign-in handoff. Verified browser access to project `dognojmymhlaewrjqswz` and reached Edge Functions → Secrets.
- Confirmed existing secret name `FIREBASE_SERVICE_ACCOUNT_JSON` is present; metadata shows creation at 2026-11-16 04:42:29 UTC. Secret value was not exposed or inspected.
- Read-only Google Cloud audit confirmed selected Firebase project `hearttalk0169` and enabled service account `firebase-adminsdk-fbsvc@hearttalk0169.iam.gserviceaccount.com`, with two active user-managed keys, both created 2026-11-15. No key was created, downloaded, disabled, or revoked during the audit.
- Safe rotation workflow remains pending: a new JSON key must be created, the existing Supabase secret value replaced, and the Admin → Notifications **Verify Firebase Credentials** diagnostic must report OAuth pass before any old key is revoked. The private JSON must never be sent through chat or committed to GitHub. The attempted browser automation to transfer private key material was blocked by safety checks, so no rotation was made.
- Admin UI includes the diagnostic button (commit `781521ae0ee3077ab5717c6bb255609ea74a22d3`); deployed Pages run `46230646678` succeeded. The function is ACTIVE v1 and remains admin-authenticated.


### 2026-11-29 — Firebase diagnostic HTTP 403 fixed
- Admin clicked **Verify Firebase Credentials** and the Edge Function returned HTTP 403 before any Firebase credential check.
- Supabase logs confirmed the request was authenticated as HeartTalk Admin user `33db4729-feae-4828-8965-ae7b6fd44903`; the database row exists in `hearttalk_user_roles` with role `admin`.
- Read-only RLS simulation using that user identity confirmed own-role SELECT, `is_hearttalk_admin()`, and Admin SELECT access to enabled push tokens all pass.
- Root cause: v1 diagnostic performed role/token reads through a service-role Supabase client despite the user's own authenticated role row and RLS policy being the appropriate authorization path.
- Fixed function to read own admin role and token counts through the caller's verified JWT session, which is allowed by existing RLS; kept `verify_jwt=true`. Added distinct safe failure codes.
- Admin UI now extracts and displays the Edge Function response body rather than the generic "non-2xx" text.
- Edge Function deployed ACTIVE v2. Source commit `30c1445f27b682ce12736f09068454bcce858f28`; Admin UI commit `19d878cce734ce88ab2c530b59cb96cb88b59563`; Pages deployment run `46248065263` succeeded.
- Firebase secret and Google Cloud keys were not read, rotated, or changed. The next verification requires the Admin UI button to be clicked again after a hard refresh. Expected result: OAuth pass/fail and enabled device-token count, with no credential material exposed.


### 2026-11-30 — Firebase service-account secret replaced and OAuth verified
- User downloaded a new Google Cloud JSON key for the existing Firebase Admin SDK service account and manually replaced Supabase secret `FIREBASE_SERVICE_ACCOUNT_JSON` in the Supabase Dashboard.
- User confirmed save; Admin → Notifications → **Verify Firebase Credentials** then showed: Firebase key valid, Firebase service-account secret valid, project `hearttalk0169`, Google OAuth credential valid.
- OAuth verification passed. The new JSON key is working. No service-account keys were revoked/deleted as part of this verification.
- Diagnostic still reports 0 enabled device tokens across 0 users. This is now the remaining blocker for actual push-delivery testing; a signed-in Web/Android device must register its FCM token and grant notification permission.
- Do not revoke existing keys until an actual FCM test to at least one registered device succeeds. Then reconcile the active key IDs and retire unused/old keys carefully.

## 2026-12-06 — Gift eligibility hardening and remaining release checks

### Gifts
- Applied production migration `20261206035719_enforce_female_host_gift_eligibility`. Both `hearttalk_send_gift` and `hearttalk_send_live_room_gift` now require an active adult female profile, active Host record, approved Host application, and approved selfie verification before gift earnings can be credited.
- Updated the Store recipient picker in `index.html` to list active adult female Host profiles only. GitHub Pages deployment commit: `941f8f01b030aebd6b88201dfadb9d3e57a89653`; Pages build and deploy completed successfully.
- Production rollback regression test passed: a 9-coin `cool` gift returned delivered, debited 9 coins, credited ₹4.50 Host cash earnings and ₹4.50 HeartTalk share, created the gift message and notification, and returned the same result on an idempotent retry. A negative test confirmed the RPC rejects the Host when the profile gender is temporarily changed to male within the rolled-back test transaction.
- Both test transactions were rolled back. The sender's real balance remained 6 coins and no test requests or top-up rows remained. No real coin balance was consumed.
- **Still pending:** actual browser/app send from a signed-in male test account. The current male test account has 6 coins; the smallest confirmed gift used for the test costs 9 coins. No real in-app gift was sent.

### Manual UPI Host withdrawals
- Current available balances for the three active female Hosts are ₹13.50, ₹5.50, and ₹0.00. No Host currently meets the ₹500 minimum and there are no withdrawal requests.
- Prior rollback-only workflow tests cover request reservation, admin approval/QR reference, Paid/UTR, duplicate UTR rejection, and rejection/release. **A genuine ₹500 payout remains untested** until a Host naturally has at least ₹500 available and the company performs the external UPI transfer. Do not add artificial production earnings or create a fake UTR.

### Scheduled push notifications
- The every-minute `hearttalk-dispatch-scheduled-push` cron remains active and dispatcher requests return HTTP 200.
- Safe no-recipient smoke test passed: a temporary female-audience campaign was picked up; sender correctly stopped because zero enabled female-device tokens exist. No FCM notification was sent; the temporary campaign was deleted and verified absent.
- Current token inventory is one enabled Android token on a male account and zero enabled female-device tokens. **Real FCM delivery and the admin-only Firebase OAuth diagnostic remain pending** until a female Host test device registers and an authenticated admin session is available.

### Signed Google Play AAB
- Reviewed `android-app/app/build.gradle` and `.github/workflows/android-play-release.yml`: the workflow validates the upload keystore, builds `bundleRelease`, verifies the AAB signature, and uploads the AAB plus checksum.
- **Still pending:** owner-controlled GitHub Actions secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD`. Keep the keystore/passwords private; do not commit them or paste them into chat. Run the signed Play AAB workflow after configuring all four secrets.

### Gift regression follow-up — authenticated and moderation tests
- Re-ran the gift RPC under an authenticated role with a simulated male-user JWT claim. The authenticated user could see 3 active Host rows, but only 2 Host profiles were discoverable because the third profile is still pending profile review. Its profile remains hidden by the existing profile RLS policy; this policy was not weakened.
- Discovered that the backend gift RPC initially did not require profile-review approval, even though the recipient picker hides unapproved profiles. Applied production migration `20261206041241_require_profile_approval_for_host_gifts` to require `profile_review_queue.status='approved'` in both normal and live-room gift RPCs, in addition to active adult female Host, approved Host application, and approved selfie verification.
- Negative test: direct gift RPC to the pending-profile Host returned `Host is not approved`; zero gift events, request rows, or Host cash credits were created.
- Final authenticated rollback regression test passed for an approved Host: 9 coins spent; ₹4.50 Host cash credit; ₹4.50 HeartTalk share; exactly one gift event, one gift chat message, and one Host notification; same request ID returned the same result on retry. After rollback, the sender's real wallet remained 6 coins and all test top-up, request, event, and notification rows were absent.
- Repository migration source uses the exact production version filename `20261206041241_require_profile_approval_for_host_gifts.sql`. The temporary incorrectly versioned file was deleted.
- **Still pending:** a real frontend Gift send in a signed-in browser/app. Backend and authenticated RPC paths are regression-tested, but no real customer's coin balance was charged.

### Withdrawal and Supabase post-migration checks
- Ran authenticated rollback-only negative checks on the live manual UPI request RPC: an eligible female Host with ₹13.50 available was rejected with `Insufficient available earnings`; a male User was rejected with `Host verification is required before withdrawal`. No manual request, Cashfree payout request, or withdrawal ledger row was created.
- Rechecked EXECUTE privileges: anon cannot execute Gift, live-room Gift, manual UPI request, or Host payout admin RPCs. Authenticated execution is allowed only through their internal user/admin checks; admin approval/paid/reject functions require `withdrawals.manage`.
- Supabase project health/security/performance checks completed. The linter still reports project-wide warnings/info (including one public-executable SECURITY DEFINER function for active public offers, 87 authenticated-callable SECURITY DEFINER findings, 76 RLS init-plan performance warnings, leaked-password protection disabled, multiple permissive policies, RLS-without-policy tables, unindexed foreign keys, and unused indexes). These pre-existing broad findings were not mass-changed as part of the Gift/withdrawal fix.

### Final gift role guard — active male senders only
- Applied production migration `20261206041544_restrict_gift_senders_to_active_male_users`. Both direct and live-room gift RPCs now require the sender to have an active male profile; female Host accounts cannot spend User wallet coins on gifts.
- Authenticated rollback test passed: active male sender successfully delivered a 9-coin gift; a female Host account with temporary test coins received `Only active male Users can send gifts` and created zero gift requests/events.
- Both temporary funding rows and all test gift rows were absent after rollback. Original male wallet balance remained 6 coins and female Host wallet balance remained 5 coins.
- Matching migration source is committed as `supabase/migrations/20261206041544_restrict_gift_senders_to_active_male_users.sql`.

### Real Android FCM smoke test and signed Play AAB preflight — 2026-12-06

#### Android push delivery
- Created one internal, clearly labelled `male` audience test campaign for the only enabled Android token (one registered token on an active male test account).
- Triggered the production `dispatch-scheduled-push` function through the existing pg_net/cron request path. Dispatcher HTTP response: 200; campaign status: `sent`; FCM delivery_count: 1; failure_count: 0; last_error: null.
- This confirms the configured Firebase service-account credential, Google OAuth token exchange, FCM HTTP v1 send, and the existing Android registration token were accepted by FCM.
- The test campaign is retained as an audit record. No other recipients were targeted.
- **Still pending:** confirm on the physical Android handset that Android displayed the notification. Backend FCM acceptance is confirmed; OS-level display cannot be observed remotely from the backend. This test used the male test account's token and does not validate a female Host device.

#### Signed Google Play App Bundle
- Added a secret-presence preflight to `.github/workflows/android-play-release.yml`. It only checks whether values are present and prints missing secret names; it does not print secret contents.
- The workflow was triggered automatically by commit `1f713d192b1eb93c0444bd36711ead7066ce4322`. Run: https://github.com/pakavijaya0169-ux/hearttalk-website/actions/runs/47607578406
- The preflight failed because all four owner-controlled signing secrets are currently absent: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD`. Keystore validation, Android SDK install, signed AAB build, signature verification, and artifact upload were correctly skipped.
- **Still pending:** add the existing Play upload keystore (prefer the one already registered for this app) and its password, alias and key password as those four GitHub Actions repository secrets. Never commit the keystore or disclose the secrets in chat. If no registered upload key exists, create a new upload key and register/reset it through Play Console before using it for release builds.
- Browser automation for checking/editing GitHub settings was unavailable because the connected browser automation wallet had insufficient balance; GitHub workflow source and run status were handled via repository access instead.

### Code audit and non-payment security hardening — 2026-12-23
- No production database, migration, Edge Function deployment, secret, wallet, payment or withdrawal logic was changed.
- Android WebView (`MainActivity.java`): top-level navigation now allows only `https://pakavijaya0169-ux.github.io/hearttalk-website/` inside the WebView that hosts the `HeartTalkNative` JavaScript bridge. Other HTTP/HTTPS links, including `browser_fallback_url` values, open in the device browser. Safe Browsing is enabled on Android 8+. Shared trusted-URL check (`isTrustedHeartTalkUrl`) replaced loose `startsWith(appUrl)` checks used for FCM token sync.
- Android manifest: `android:allowBackup="false"` so app WebView storage and session data are not included in device backups.
- Service worker (`sw.js`): notification clicks now accept only same-origin URLs under `/hearttalk-website/`; cache version bumped to `hearttalk-v14`.
- `dispatch-scheduled-hearttalk-push`: shared-secret check now uses constant-time comparison.
- CI workflow `android-apk.yml`: added read-only token permissions (`contents: read`). The Cashfree deploy workflow was deliberately not edited because any push touching it triggers production Edge Function deployment; adding read-only permissions there needs owner approval.
- Added `tests/security-regression.test.mjs` and wired `node --test tests/*.test.mjs` into `hearttalk-web-runtime-check.yml` (runtime validation workflow only, no deployment).
- Not changed: existing RLS/function warnings, Cashfree/Razorpay/payout functions (except the non-payment scheduled push helper above), database migrations, production secrets.

### Android WebView/Google Sign-In follow-up — 2026-12-23
- `MainActivity.java`: file chooser, WebView media capture and explicit Android intents are denied unless the top page is the trusted HeartTalk URL. File-URL cross-origin access and form-data saving are disabled. Native Google Sign-In now uses `GetGoogleIdOption` first (account selection enabled, no auto-select) and falls back to the legacy Google account chooser, so the PR #48 reauth change is included here.
- `android-app/README.md`: added the permanent Google Sign-In checklist (Android OAuth client debug + release SHA-1, Web client ID, Supabase Google provider, consent screen) and the release-signing secrets still needed.
- PR #48's `android-apk.yml` change makes the debug APK workflow fail when signing secrets are absent; this branch keeps the debug build independent of release secrets.
- Not changed: release signing keystore/secrets, production database, Edge Functions deployment, Cashfree/wallet/withdrawal logic.

# HeartTalk Supabase Security Advisor audit — 2027-01-02

Repository: `pakavijaya0169-ux/hearttalk-website`  
Supabase project: `dognojmymhlaewrjqswz`  
Branch: `security/supabase-advisor-hardening-2027-01-02`

This audit is read-only against production. No production SQL, Supabase setting, secret, Edge Function deployment or key rotation was changed. The live Supabase Security Advisor page is not reachable from the repository, so the exact live list of 120 warnings and 22 suggestions cannot be independently re-read here. The root causes below are from the repository SQL/code and the earlier recorded advisor counts in `HEARTTALK_MASTER_PROGRESS.md`.

## Warning-family root causes

| Advisor finding type | Static count / evidence | Genuine vulnerability? | Decision |
|---|---|---|---|
| Authenticated-executable `SECURITY DEFINER` functions | 112 static functions granted to `authenticated` (previous live count about 87–90). Admin functions check `is_hearttalk_admin()` or `has_hearttalk_admin_permission()`; user RPCs use `auth.uid()`. | Mostly intentional. No unauthenticated admin RPC found. Two legacy admin overloads use super-admin checks only. | Keep. Do not blanket revoke. |
| Public/`anon`-executable `SECURITY DEFINER` functions | 2 intentional: `get_active_hearttalk_offers()` (public active offer banner) and `hearttalk_record_referral_visit(text)` (invite landing before signup; rate-limited 25 per 10 minutes per code). | Intentional. | Keep and document. |
| `SECURITY DEFINER` internal/trigger functions | 15 functions have no browser role EXECUTE after explicit revokes. Two newer rate-limit trigger functions still allowed direct `authenticated` EXECUTE. | No exploit route for triggers, but unnecessary grants. | Fixed in the new branch migration. |
| RLS enabled without a client policy | 21 tables: `hearttalk_admin_announcements`, `hearttalk_admin_audit_log`, `hearttalk_admin_offers`, `hearttalk_admin_payment_settings`, `hearttalk_admin_push_queue`, `hearttalk_admin_staff_roles`, `hearttalk_call_presence`, `hearttalk_cashfree_payout_webhook_events`, `hearttalk_gift_requests`, `hearttalk_host_opportunity_emails`, `hearttalk_manual_upi_recharges`, `hearttalk_referral_codes`, `hearttalk_referral_rewards`, `hearttalk_referral_visits`, `hearttalk_referrals`, `hearttalk_service_limit_settings`, `host_attendance_sessions`, `identity_blacklist`, `payment_orders`, `payment_transactions`, `profile_review_queue`. | No. These are server-only tables; RLS default-deny is the intended control and access is through checked RPCs/Edge Functions. | No broad policies added. |
| RLS disabled in public | 0 of 72 tables. | No. | Verified by static SQL scan. |
| Leaked-password protection | Disabled in the Supabase Auth dashboard (recorded earlier). | Account security risk. | Requires owner manual Supabase Dashboard action. Not changed. |
| Function search path mutable | All final `SECURITY DEFINER` functions in the audited SQL set `search_path = ''`. | No. | Keep. |
| Auth rate limits / bot signups / MFA | Not configured in repository. Frontend has 60-second client OTP cooldown only. | Real risk, but changing it must not break Google Sign-In or Email OTP. | Dashboard/frontend work; see login risks below. |
| Storage public buckets | `profile-avatars`, `forum-images` and `notification-images` are intentionally public (comments in `schema.sql` / rich push SQL). `host-verification` is private and holds selfie and KYC files. | No for these buckets, but `chat-media` select policy was too broad. | Fixed `chat-media` in the branch. |

## Findings and fixes

### High — private chat media readable by every signed-in user (fixed in branch)

`supabase/schema.sql` created the private `chat-media` bucket but the policy `Signed-in users can read chat media` was:

```sql
using (bucket_id = 'chat-media')
```

Any signed-in account could list and sign URLs for all chat photos and voice notes. The new migration drops that policy and creates `Chat participants can read their own chat media`. Access is limited to the owner folder (`<sender_user_id>/...`) or the receiver of a message whose sender matches the folder owner and whose `[[MEDIA]]` marker references the exact encoded path. `supabase/schema.sql` is updated to match so fresh installs do not restore the old policy.

### Medium / Low — scheduled push dispatcher used a public anon JWT as authorization (branch preparation)

`supabase/functions/dispatch-scheduled-push/index.ts` required the public legacy anon JWT. That is not a secret; anyone with the public client key could invoke the dispatcher. It only processes due scheduled campaigns and the sender atomically claims campaigns, so duplicate sends are blocked, but invocation spam is possible. The branch adds an optional `SCHEDULED_PUSH_SECRET` shared-secret path while preserving the existing cron path. Production cutover still needs a reviewed cron/secret migration and Edge Function deployment approval. `dispatch-scheduled-hearttalk-push` already uses `SCHEDULED_PUSH_SECRET`.

### Low — trigger-only rate-limit functions had direct EXECUTE for signed-in users (fixed in branch)

`hearttalk_limit_gift_velocity()` and `hearttalk_limit_report_velocity()` are trigger functions. The new migration revokes direct EXECUTE from `public`, `anon` and `authenticated`; trigger execution is unchanged. The migration checks `to_regprocedure()` first so it is safe if the phase-2 migration has not been applied.

### Low — `hearttalk_is_host_account(uuid)` accepts any user UUID (accepted, not changed)

Authenticated callers can learn whether an arbitrary UUID is a Host account. The function is used by the recharge guard, account flags and referral reward logic (including a referrer UUID that is not the caller), so adding a self-only guard would break referral claims. UUIDs are not enumerable. Keep and document.

### Low — legacy surface kept for compatibility (no change)

- Legacy Razorpay Edge Functions remain but the current frontend uses Cashfree; they require Razorpay secrets and verify signatures/server capture. Keep until owner approves retirement.
- Legacy admin payout overloads (`admin_list_host_payout_requests()`, `admin_mark_host_payout_paid(uuid,text)`, `admin_review_host_payout_request`, `admin_set_host_payout_requests_enabled`) still require Super Admin and operate the legacy `host_payout_requests` table. The legacy Host request path is disabled (`hearttalk_payout_settings.requests_enabled = false`). No bypass found for the manual-UPI flow.
- Cashfree Payouts functions return HTTP 410. Host withdrawals remain manual UPI.

### Medium — Edge Function abuse controls and Cashfree verification rate limit (not changed)

`verify-cashfree-payment` and `create-cashfree-order` have no per-user rate limit on `main`. A draft branch `fix/cashfree-recharge-idempotency` already contains rate-limit/idempotency work and migrations, but it is not merged. `moderate-voice-message` is callable by any signed-in user and spends OpenAI credit; the current frontend does not call it for voice notes. `get-turn-credentials` is authenticated-only and currently has no rate limit. Do not change Cashfree recharge behavior in this security branch without explicit owner approval.

### Cashfree webhook security (verified good, no change)

`cashfree-webhook` verifies HMAC-SHA256 over timestamp plus raw body with constant-time compare, then independently re-checks the order and a successful payment with Cashfree, including amount and currency. No freshness window is checked on the timestamp, but replay is harmless because credit is idempotent per order and paid orders return `already_credited`. CORS is not needed server-to-server.

## Storage, KYC, wallet and withdrawal checks

- `host-verification` is private with 10 MB limit and allowed video/image/PDF types. Selfie and KYC RPCs verify path ownership and uploaded object existence. Admin KYC path lookup checks admin access. Admin signed-URL review continues to work through the existing admin read policy.
- Withdrawal flow preserves ₹500 minimum, UPI validation, one open request, ledger hold, approved-only paid transition, unique paid UTR and one-time QR reference. KYC is required only at first withdrawal; approved KYC is reused. Manual UPI only.
- Gift/call earning RPCs use server pricing, active male sender checks, block checks, approved female Host checks and request idempotency. Cashfree recharge remains separate and checks Host restriction.

## Admin dashboard and RBAC

`admin/index.html` uses Supabase password sign-in and then requires `hearttalk_user_roles.role = 'admin'`. Admin RPCs enforce `is_hearttalk_admin()` or a specific `has_hearttalk_admin_permission(...)`. Rendered support/user content uses `esc()`; no service-role or `sb_secret_` literals are in frontend files. Existing legacy female selfie queue functions remain in Admin UI but are unused by the new Host onboarding path.

## Login compatibility risks before auth setting changes

- Do not enforce global MFA yet. Google Sign-In and Email OTP users have no MFA enrollment flow; Admin password login has no MFA UI.
- Do not enable CAPTCHA/Attack Protection before adding frontend CAPTCHA tokens to `signInWithOtp` and Google OAuth start. It would break login.
- Keep Email OTP at 6 digits. Frontend validates `^[0-9]{6}$` and inputs `maxlength="6"`.
- Keep the Google provider and current redirect URL config; Android uses native `signInWithIdToken`, Web uses OAuth redirect.
- Enabling leaked-password protection only affects password sign-up/change; Admin uses password login and users use Google/Email OTP. It is safe to enable after owner approval but cannot be verified from GitHub.

## Branch changes (not applied to production)

1. `supabase/migrations/202701020001_security_advisor_hardening.sql` — chat-media policy fix and trigger EXECUTE revokes. Does not drop tables/rows or touch wallet/withdrawal/Cashfree/Google/OTP logic.
2. `supabase/schema.sql` — aligns fresh-install chat-media policy with the migration.
3. `supabase/functions/dispatch-scheduled-push/index.ts` — optional private secret path, legacy path preserved.
4. `tests/security-advisor-hardening.test.mjs` — static regression checks.

## Tests performed

- Baseline before changes: `node --test tests/*.test.mjs` passed 34/34.
- After changes: `node --test tests/*.test.mjs` passed 38/38 (including 4 new tests).
- `git diff --check` clean.
- No SQL was executed against production. No Edge Function was deployed. No live RLS/grant/advisor or authenticated browser test was run.

## Production change proposal (approval required)

- **Apply SQL:** add `202701020001_security_advisor_hardening.sql` to the owner-approved migration process. It depends on existing `storage.objects`, `messages`, and optionally `202612290002` for the two trigger functions. Risk is limited to chat-media reads if a message does not match the expected `[[MEDIA]]` format; rollback is the commented policy/grant statements at the top of the migration.
- **Deploy Edge Function:** deploy the updated `dispatch-scheduled-push` only after adding the same `SCHEDULED_PUSH_SECRET` to Edge Function secrets and Vault/cron, or keep the legacy path. No deploy was done.
- **Dashboard-only items:** enable leaked-password protection; review Auth rate limits; add CAPTCHA tokens before enabling CAPTCHA; add MFA for Admin accounts after UI work; set/verify `CASHFREE_WEBHOOK_SECRET`, `RESEND_API_KEY` and `FIREBASE_SERVICE_ACCOUNT_JSON` without printing values.
- **Remaining unverified:** live RLS/function grants, deployed Edge Function versions, Supabase Auth settings, bucket policies, Security Advisor item list and secret values. These require owner-approved read-only dashboard access.

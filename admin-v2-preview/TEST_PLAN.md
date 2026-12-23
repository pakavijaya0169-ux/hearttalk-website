# Admin Control Center v2 — Verification Plan

## Implemented in the isolated branch
- Secure sign-in using Supabase Auth.
- Admin / staff role lookup.
- Dashboard snapshot RPC for verified counts: total, male, female, other/unknown profiles; new profiles in 24 hours and 7 days; pending host applications; pending female selfie verifications; open support threads; open reports; active calls; live rooms.
- Server-filtered All / Male / Female support inbox.
- Customer reply, close/reopen, internal staff notes, and agent assignment RPCs.
- New v2 staff-role table and role assignment RPC; existing staff-role table and its CHECK constraint remain unchanged.
- Ads metrics explicitly unavailable until an ad provider or in-app ad event source is connected.

## Before applying the SQL migration to any Supabase environment
- [ ] Review migration against the exact current schema.
- [ ] Apply only to a disposable/development Supabase branch first.
- [ ] Confirm all new functions compile.
- [ ] Confirm unauthenticated RPC calls fail.
- [ ] Confirm male_support cannot read female queue or All queue.
- [ ] Confirm female_support cannot read male queue or All queue.
- [ ] Confirm Super Admin can read all queues.
- [ ] Confirm agent assignment rejects an agent from the wrong gender queue.
- [ ] Confirm customer replies appear in the original support thread.
- [ ] Confirm internal notes never appear in customer-facing message output.
- [ ] Confirm support status changes and staff-role changes create audit entries.
- [ ] Confirm no existing records or functions changed.

## UI / regression checks
- [ ] Test sign-in, sign-out, expired session, and non-admin rejection.
- [ ] Test desktop and mobile layout.
- [ ] Test empty, large, and failed support responses.
- [ ] Test long messages, HTML-like text escaping, and status filtering.
- [ ] Test concurrent staff replies and stale queue refresh.
- [ ] Confirm old Admin Control Center still works unchanged.

## Not implemented / not verified yet
- External ad-provider campaign metrics and attribution.
- Full host KYC/selfie review actions in v2.
- Full finance, recharge, wallet, earnings and manual UPI views in v2.
- Full user search/moderation, call controls, gift ledger, notification composer, crash monitoring, and legal/Play Console integration.
- Android WebView and signed AAB validation.

## Production gate
Do not merge this PR, apply the migration to production, or deploy the preview as the production admin until the above checks pass and the owner explicitly approves the production release.

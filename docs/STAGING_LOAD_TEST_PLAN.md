# HeartTalk staging-only load test plan (100,000 registered users)

**Never run against production.** Production hosts: `*.supabase.co` project `dognojmymhlaewrjqswz` and `https://pakavijaya0169-ux.github.io/hearttalk-website/`. The script blocks these hosts.

## Prerequisites (owner)
1. Create a separate Supabase **staging** project with the same migrations and dummy seed data. Never copy production personal data.
2. Seed synthetic users on staging (e.g. 100,000 auth users/profiles via a staging-only admin script) and 20,000 push tokens.
3. Set staging Edge Function secrets (test Cashfree sandbox keys, test FCM or a stub, test LiveKit project).
4. Set environment:
   - `STAGING_SUPABASE_URL` (non-production host)
   - `STAGING_SUPABASE_ANON_KEY`
   - `STAGING_CONFIRM=staging-only`

## Scenarios
| # | Scenario | Target load | Checks |
|---|----------|-------------|--------|
| 1 | Browse/read: profiles, coin packages, offers, presence | 1,000 concurrent sessions, 5 min | p95 < 800 ms, error < 1% |
| 2 | Auth + session refresh | 100 logins/s for 2 min | token success > 99.5% |
| 3 | Chat send + Realtime | 2,000 concurrent chats, 10 msg/min each | insert p95 < 1 s, broadcast fan-out |
| 4 | Push campaign to 20,000 tokens | 1 campaign | completes within Edge Function time limit; failure rate |
| 5 | Cashfree sandbox create/verify/webhook | 200 orders/min | idempotency: same request ID -> one order |
| 6 | Calls: call_sessions + LiveKit token | 500 calls/min | token success, ringing push latency |
| 7 | Manual UPI withdrawal request | 200 requests/min from eligible synthetic hosts | ledger holds consistent, one open request |
| 8 | Wallet ledger reads | 1,000 concurrent users | p95 < 600 ms |
| 9 | Voice moderation (optional stub) | 50 requests/min | rate limit works, no OpenAI spend (use stub) |
| 10 | 100k user directory listing | admin dashboard | p95, pagination limit |

## Method
- Use the staging-only Node script. Default with no arguments is a **dry run** that sends nothing:
  `node scripts/load/staging-load-test.mjs`
- Real staging run:
  `STAGING_SUPABASE_URL=... STAGING_SUPABASE_ANON_KEY=... STAGING_CONFIRM=staging-only node scripts/load/staging-load-test.mjs --scenario read --concurrency 50 --duration 60`
- For large concurrency use a dedicated load generator (k6 or a cloud runner), not a laptop.
- Watch staging Supabase dashboard (DB CPU, connections, Edge invocations, Realtime peak, egress) and stop if errors > 5% or p95 > 3 s.

## Exit criteria
- Error rate < 1% on read/auth scenarios, < 2% on write scenarios with idempotency.
- No duplicate wallet credits, no duplicate payment orders, no lost ledger holds.
- Edge Function p95 within time limit; push campaign throughput documented.
- Results recorded before any production capacity decision.

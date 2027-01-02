import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const root = new URL("../", import.meta.url);
const read = (path) => readFileSync(new URL(path, root), "utf8");

const migrationSource = read("supabase/migrations/202701020001_security_advisor_hardening.sql");
const stripSqlComments = (sql) => sql.replace(/--[^\n]*/g, "");
const migration = stripSqlComments(migrationSource);

test("Security Advisor hardening migration is additive and does not touch money or auth flows", () => {
  assert.doesNotMatch(migration, /drop\s+table/i);
  assert.doesNotMatch(migration, /delete\s+from/i);
  assert.doesNotMatch(migration, /truncate/i);
  assert.doesNotMatch(migration, /cashfree/i);
  assert.doesNotMatch(migration, /razorpay/i);
  assert.doesNotMatch(migration, /hearttalk_host_payout_requests/i);
  assert.doesNotMatch(migration, /host_kyc_documents/i);
  assert.doesNotMatch(migration, /auth\.users/i);
  assert.doesNotMatch(migration, /alter\s+table/i);
});

test("Private chat media read policy no longer allows every signed-in user", () => {
  assert.match(migration, /drop policy if exists "Signed-in users can read chat media" on storage\.objects;/);
  assert.match(migration, /create policy "Chat participants can read their own chat media"/);
  assert.match(migration, /bucket_id = 'chat-media'/);
  assert.match(migration, /\(storage\.foldername\(name\)\)\[1\] = auth\.uid\(\)::text/);
  assert.match(migration, /m\.receiver_id = auth\.uid\(\)/);
  assert.match(migration, /m\.sender_id::text = \(storage\.foldername\(name\)\)\[1\]/);
  assert.match(migration, /right\(m\.message, length\(replace\(name, '\/', '%2F'\)\) \+ 1\)/);
  assert.doesNotMatch(migration, /using\s*\(\s*bucket_id = 'chat-media'\s*\)/i);
  const schema = stripSqlComments(read("supabase/schema.sql"));
  assert.match(schema, /create policy "Chat participants can read their own chat media"/);
  assert.doesNotMatch(schema, /create policy "Signed-in users can read chat media"/);
});

test("Trigger-only rate-limit functions are not directly executable by signed-in users", () => {
  assert.match(migration, /revoke all on function public\.hearttalk_limit_gift_velocity\(\) from public, anon, authenticated/);
  assert.match(migration, /revoke all on function public\.hearttalk_limit_report_velocity\(\) from public, anon, authenticated/);
  const rateLimits = read("supabase/migrations/202612290002_notifications_and_rate_limits.sql");
  assert.match(rateLimits, /create trigger hearttalk_gift_velocity_limit/);
  assert.match(rateLimits, /create trigger hearttalk_report_velocity_limit/);
});

test("Scheduled push dispatcher keeps the legacy cron path and adds the private secret path", () => {
  const source = read("supabase/functions/dispatch-scheduled-push/index.ts");
  assert.match(source, /const schedulerSecret=Deno\.env\.get\("SCHEDULED_PUSH_SECRET"\)\|\|""/);
  assert.match(source, /const hasLegacyJwt=constantTimeEqual\(apikey,schedulerAnonJwt\)&&constantTimeEqual\(bearer,schedulerAnonJwt\)/);
  assert.match(source, /const hasSharedSecret=!!schedulerSecret&&constantTimeEqual\(bearer,schedulerSecret\)/);
  assert.match(source, /if\(!hasLegacyJwt&&!hasSharedSecret\)/);
  assert.doesNotMatch(source, /sb_secret_/);
});

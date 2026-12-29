import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const root = new URL("../", import.meta.url);
const read = (path) => readFileSync(new URL(path, root), "utf8");

test("Notification inbox uses owner-only RPCs and a live unread badge", () => {
  const html = read("index.html");
  const migration = read("supabase/migrations/202612290002_notifications_and_rate_limits.sql");
  assert.match(html, /id="notificationsView"/);
  assert.match(html, /hearttalk_get_notifications/);
  assert.match(html, /hearttalk_mark_notifications_read/);
  assert.match(html, /hearttalk_get_unread_notification_count/);
  assert.match(html, /table:"notifications",filter:"user_id=eq\."\+currentUser\.id/);
  assert.match(migration, /where n\.user_id = auth\.uid\(\)/);
  assert.match(migration, /where user_id = v_user/);
  assert.match(migration, /not exists \([\s\S]{0,250}tablename = 'notifications'/);
});

test("Server-side rate limits guard gifts, reports and support messages", () => {
  const migration = read("supabase/migrations/202612290002_notifications_and_rate_limits.sql");
  assert.match(migration, /hearttalk_gift_velocity_limit/);
  assert.match(migration, /Too many gifts sent/);
  assert.match(migration, /hearttalk_report_velocity_limit/);
  assert.match(migration, /Too many reports submitted/);
  assert.match(migration, /Too many support messages/);
  assert.match(migration, /hearttalk_send_support_message/);
});

test("Deployment workflow includes phase 1 and phase 2 migrations in order", () => {
  const workflow = read(".github/workflows/deploy-supabase-migrations.yml");
  assert.match(workflow, /202612290001_product_audit_phase1\.sql/);
  assert.match(workflow, /202612290002_notifications_and_rate_limits\.sql/);
  assert.ok(workflow.indexOf("202612290001_product_audit_phase1.sql") < workflow.indexOf("202612290002_notifications_and_rate_limits.sql"));
});

test("Cashfree order creation has no legacy Host fallback", () => {
  const edge = read("supabase/functions/create-cashfree-order/index.ts");
  assert.doesNotMatch(edge, /guardMissing/);
  assert.doesNotMatch(edge, /legacy recharge flow/i);
  assert.match(edge, /Host recharge guard lookup failed/);
  assert.match(edge, /Host accounts cannot recharge coins/);
});

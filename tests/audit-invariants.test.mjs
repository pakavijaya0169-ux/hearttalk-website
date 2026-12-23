import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync, existsSync } from "node:fs";

const root = new URL("../", import.meta.url);
const read = (path) => readFileSync(new URL(path, root), "utf8");

test("Cashfree host payout and payout webhook functions stay disabled", () => {
  for (const name of ["cashfree-payout-webhook", "initiate-cashfree-host-payout", "reconcile-cashfree-host-payout", "check-cashfree-payout-config"]) {
    const source = read(`supabase/functions/${name}/index.ts`);
    assert.match(source, /payout_method: "manual_upi_qr"/, `${name} must keep manual UPI response`);
    assert.doesNotMatch(source, /api\.cashfree\.com\/payouts/i, `${name} must not call Cashfree payouts`);
  }
});

test("Manual UPI host withdrawal frontend entry points are intact", () => {
  const html = read("index.html");
  assert.match(html, /hearttalk_request_manual_upi_withdrawal/);
  assert.match(html, /hearttalk_get_manual_upi_withdrawals/);
  assert.match(html, /hearttalk_can_request_host_withdrawal/);
  assert.match(html, /Manual UPI QR payouts only/);
  assert.match(html, /function requestCashfreeHostPayout\(\)[\s\S]{0,300}disabled/);
});

test("Latest manual UPI withdrawal SQL keeps female-host verification and ledger hold", () => {
  const sql = read("supabase/migrations/20261205123656_keep_manual_upi_withdrawal_independent_of_cashfree_payouts.sql");
  assert.match(sql, /document_type='video_selfie' and d\.status='approved'/);
  assert.match(sql, /lower\(trim\(coalesce\(p\.gender,''\)\)\)='female'/);
  assert.match(sql, /'withdrawal_hold'/);
  assert.match(sql, /status in \('pending','approved'\)/);
});

test("Staging load script blocks production hosts and defaults to dry run", () => {
  const script = read("scripts/load/staging-load-test.mjs");
  assert.match(script, /dognojmymhlaewrjqswz\.supabase\.co/);
  assert.match(script, /pakavijaya0169-ux\.github\.io/);
  assert.match(script, /Refusing to run: target looks like production/);
  assert.match(script, /confirm !== "staging-only"/);
});

test("Audit and staging load plan documents exist", () => {
  assert.equal(existsSync(new URL("docs/AUDIT_2026-12-23_FULL.md", root)), true);
  assert.equal(existsSync(new URL("docs/STAGING_LOAD_TEST_PLAN.md", root)), true);
  const audit = read("docs/AUDIT_2026-12-23_FULL.md");
  assert.match(audit, /Manual UPI Host withdrawal workflow/);
  assert.match(audit, /do not change pricing/i);
});

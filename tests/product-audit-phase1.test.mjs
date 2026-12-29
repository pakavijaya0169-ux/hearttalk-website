import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const root = new URL("../", import.meta.url);
const read = (path) => readFileSync(new URL(path, root), "utf8");

test("Discover uses one server-side RPC feed without a duplicate override", () => {
  const html = read("index.html");
  const migration = read("supabase/migrations/202612290001_product_audit_phase1.sql");
  assert.match(html, /hearttalk_get_discover_feed/);
  assert.doesNotMatch(html, /const heartTalkOriginalLoadDiscover=loadDiscover/);
  assert.doesNotMatch(html, /renderDiscover=function\(\)/);
  assert.match(html, /onclick="reportMember\(/);
  assert.match(html, /onclick="blockMember\(/);
  assert.match(html, /is_verified_host/);
  assert.match(migration, /create or replace function public\.hearttalk_get_discover_feed\(/);
  assert.match(migration, /not exists \([\s\S]{0,200}public\.blocked_users/);
});

test("Login bonus is server-gated to eligible normal Users and returns JSON", () => {
  const html = read("index.html");
  const migration = read("supabase/migrations/202612290001_product_audit_phase1.sql");
  assert.match(html, /data\?\.credited===true/);
  assert.match(html, /data\?\.bonus_coins/);
  assert.match(html, /heartTalkInvokeWhenAvailable\("claimHeartTalkLoginBonus"\)/);
  assert.match(migration, /drop function if exists public\.hearttalk_claim_login_bonus\(\);/);
  assert.match(migration, /returns jsonb/);
  assert.match(migration, /hearttalk_is_host_account\(v_user\)/);
  assert.match(migration, /'eligible_normal_users_only'/);
});

test("Referral hardening and Host referral earnings stay in the deployment workflow", () => {
  const migration = read("supabase/migrations/202612290001_product_audit_phase1.sql");
  const workflow = read(".github/workflows/deploy-supabase-migrations.yml");
  assert.match(migration, /Too many referral visits/);
  assert.match(migration, /Verify your email or phone before claiming this referral/);
  assert.match(migration, /'referral_earned_coins'/);
  assert.match(migration, /Referral reward \(20 Host reward coins\)/);
  assert.match(workflow, /supabase\/migrations\/202612290001_product_audit_phase1\.sql/);
  assert.match(workflow, /for file in \\[\s\S]*202612290001_product_audit_phase1\.sql/);
});

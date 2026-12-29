import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const root = new URL("../", import.meta.url);
const read = (path) => readFileSync(new URL(path, root), "utf8");

test("Female Users keep normal access and selfie starts only after Apply as Host", () => {
  const html = read("index.html");
  const onboardingStart = html.indexOf("async function enforceHeartTalkOnboarding()");
  const onboardingEnd = html.indexOf("async function acceptHeartTalkTerms()", onboardingStart);
  const onboarding = html.slice(onboardingStart, onboardingEnd);
  assert.doesNotMatch(onboarding, /female_user_verifications/);
  assert.doesNotMatch(onboarding, /hostVerificationApplyPanel.*display="flex"/);
  assert.match(onboarding, /window\.heartTalkOnboardingComplete=true/);
  assert.match(html, /id="hostApplyCard"/);
  assert.match(html, /Apply as Host &amp; Earn/);
  assert.match(html, /hearttalk_submit_host_selfie/);
  assert.match(html, /heartTalkInvokeWhenAvailable\("refreshHostApplyEntry"\)/);
  assert.doesNotMatch(html, /heartTalkInvokeWhenAvailable\("promptHostSelfieAfterLogin"\)/);
  // Selfie verification must start from the Apply panel button.
  assert.match(html, /onclick="startHostApplicationAndSelfie\(\)"/);
  // Apply entry is hidden for non-eligible users.
  assert.match(html, /if\(!s\|\|!s\.eligible_female\|\|s\.is_active_host\)\{heartTalkHideApplyCard\(\)/);
});

test("Host application uses existing host_applications and host_kyc_documents", () => {
  const html = read("index.html");
  const migration = read("supabase/migrations/202612290003_host_onboarding_flow.sql");
  assert.match(html, /supabaseClient\.rpc\("submit_host_application"/);
  assert.match(html, /hearttalk_get_host_onboarding_status/);
  assert.match(html, /hearttalk_notify_host_opportunity/);
  assert.match(migration, /create or replace function public\.hearttalk_submit_host_selfie/);
  assert.match(migration, /Submit your Host application before recording the selfie/);
  assert.match(migration, /Selfie verification is already approved/);
  assert.match(migration, /Selfie verification is already pending Admin review/);
  assert.doesNotMatch(migration, /create table if not exists public\.host_applications/);
  assert.doesNotMatch(migration, /create table if not exists public\.host_kyc_documents/);
});

test("Host opportunity notice and email are Female-only and one-time", () => {
  const migration = read("supabase/migrations/202612290003_host_onboarding_flow.sql");
  const edge = read("supabase/functions/send-host-opportunity-email/index.ts");
  assert.match(migration, /create table if not exists public\.hearttalk_host_opportunity_emails/);
  assert.match(migration, /user_id uuid primary key references auth\.users/);
  assert.match(migration, /hearttalk_notify_host_opportunity/);
  assert.match(migration, /if not found or v_gender <> 'female'/);
  assert.match(migration, /already_applied/);
  assert.match(migration, /n\.kind = 'host_opportunity'/);
  assert.match(migration, /on conflict \(user_id\) do nothing/);
  assert.match(edge, /String\(profile\?\.gender \|\| ""\)\.toLowerCase\(\) === "female"/);
  assert.match(edge, /already_applied/);
  assert.match(edge, /queueRow\.status === "sent"/);
  assert.match(edge, /RESEND_API_KEY/);
  assert.doesNotMatch(edge, /console\.log\([^)]*resendKey/);
});

test("Withdrawal KYC is required only at first withdrawal and verified KYC is reused", () => {
  const html = read("index.html");
  const migration = read("supabase/migrations/202612290003_host_onboarding_flow.sql");
  assert.match(html, /Complete withdrawal KYC before your first withdrawal/);
  assert.match(html, /hearttalk_submit_host_kyc/);
  assert.match(html, /id="hostWithdrawalKycBox"/);
  assert.match(migration, /Complete withdrawal KYC before your first withdrawal/);
  assert.match(migration, /Your withdrawal KYC is pending Admin verification/);
  assert.match(migration, /Your withdrawal KYC was rejected/);
  assert.match(migration, /withdrawal KYC verified.*reused|reuses verified KYC|reused for later withdrawals/i);
  assert.match(migration, /document_type in \('aadhaar','pan'\) and k\.status='approved'/);
  // Existing manual withdrawal rules remain.
  assert.match(migration, /Minimum withdrawal is ₹500/);
  assert.match(migration, /hearttalk_host_payout_requests/);
  assert.match(migration, /withdrawal_hold/);
  // KYC is not part of application or selfie submission.
  const applyStart = migration.indexOf("hearttalk_submit_host_selfie");
  const kycStart = migration.indexOf("hearttalk_submit_host_kyc");
  assert.ok(applyStart > 0 && kycStart > applyStart);
});

test("Admin dashboard shows all 12 onboarding metrics from database RPC", () => {
  const admin = read("admin/index.html");
  const migration = read("supabase/migrations/202612290003_host_onboarding_flow.sql");
  for (const id of ["fTotalFemale", "fFemaleNotApplied", "fFemaleIncomplete", "fApplications", "fPendingApps", "fApprovedHosts", "fRejectedApps", "fKycNotStarted", "fKycPending", "fKycVerified", "fKycRejected", "fEligible"]) {
    assert.match(admin, new RegExp(`id="${id}"`), `missing ${id}`);
  }
  assert.match(admin, /admin_get_onboarding_funnel/);
  assert.match(admin, /Host Onboarding Funnel/);
  assert.match(admin, /admin_list_host_withdrawal_kyc_queue/);
  for (const key of ["total_female_logged_in", "female_not_applied", "female_verification_incomplete", "applications_submitted", "pending_applications", "approved_hosts", "rejected_applications", "kyc_not_started", "kyc_pending", "kyc_verified", "kyc_rejected", "hosts_eligible_withdrawal"]) {
    assert.match(migration, new RegExp(`'${key}'`), `missing metric ${key}`);
  }
  assert.match(migration, /count\(distinct/);
});

test("Migration workflow is main-only and includes the new migration and function", () => {
  const workflow = read(".github/workflows/deploy-supabase-migrations.yml");
  assert.match(workflow, /push:\n\s+branches:\n\s+- main/);
  assert.match(workflow, /202612290003_host_onboarding_flow\.sql/);
  assert.match(workflow, /send-host-opportunity-email/);
  assert.ok(workflow.indexOf("202612290002_notifications_and_rate_limits.sql") < workflow.indexOf("202612290003_host_onboarding_flow.sql"));
});

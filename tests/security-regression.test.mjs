import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const root = new URL("../", import.meta.url);
const read = (path) => readFileSync(new URL(path, root), "utf8");

test("Android WebView keeps untrusted pages away from the JavaScript bridge", () => {
  const source = read("android-app/app/src/main/java/com/hearttalk/app/MainActivity.java");
  assert.match(source, /private boolean isTrustedHeartTalkUrl\(String url\)/);
  assert.match(source, /shouldOverrideUrlLoading\(WebView view, WebResourceRequest request\) \{\s*return handleNavigationRequest\(request\.getUrl\(\)\.toString\(\)\);/);
  assert.match(source, /shouldOverrideUrlLoading\(WebView view, String url\) \{\s*return handleNavigationRequest\(url\);/);
  assert.match(source, /if \(isTrustedHeartTalkUrl\(url\)\) return false;\s*openExternalUrl\(uri\);/);
  assert.doesNotMatch(source, /pageUrl\.startsWith\(appUrl\)/);
  assert.doesNotMatch(source, /webView\.loadUrl\(fallback\)/);
  assert.match(source, /settings\.setSafeBrowsingEnabled\(true\)/);
});

test("Android manifest disables app data backup", () => {
  const manifest = read("android-app/app/src/main/AndroidManifest.xml");
  assert.match(manifest, /android:allowBackup="false"/);
});

test("Service worker notification clicks stay on the HeartTalk origin and path", () => {
  const worker = read("sw.js");
  assert.match(worker, /requested\.origin === self\.location\.origin/);
  assert.match(worker, /requested\.pathname\.startsWith\("\/hearttalk-website\/"\)/);
  assert.match(worker, /const CACHE_NAME = "hearttalk-v18"/);
});

test("Non-deploying workflows keep read-only token permissions", () => {
  const files = [
    "hearttalk-web-runtime-check.yml",
    "android-apk.yml",
    "admin-service-usage-validate.yml",
    "android-release.yml",
    "android-play-release.yml",
  ];
  for (const file of files) {
    const workflow = read(`.github/workflows/${file}`);
    assert.match(workflow, /permissions:\s*\n\s+contents:\s*read/, `${file} must declare contents: read`);
  }
});

test("Scheduled push dispatcher compares its shared secret in constant time", () => {
  const source = read("supabase/functions/dispatch-scheduled-hearttalk-push/index.ts");
  assert.match(source, /function constantTimeEqual\(/);
  assert.match(source, /constantTimeEqual\(auth,"Bearer "\+secret\)/);
});

test("Frontend files do not contain a service-role or secret key literal", () => {
  for (const file of ["index.html", "admin/index.html", "sw.js"]) {
    const source = read(file);
    assert.doesNotMatch(source, /service_role/i, `${file} must not carry a service_role key`);
    assert.doesNotMatch(source, /sb_secret_/, `${file} must not carry a secret key`);
  }
});

test("WebView denies file chooser, media capture and explicit intents outside trusted pages", () => {
  const source = read("android-app/app/src/main/java/com/hearttalk/app/MainActivity.java");
  assert.match(source, /onShowFileChooser[\s\S]{0,400}if \(!isTrustedHeartTalkPage\(\)\)/);
  assert.match(source, /handleWebMediaPermission\(PermissionRequest request\) \{[\s\S]{0,200}if \(!isTrustedHeartTalkPage\(\)/);
  assert.match(source, /settings\.setAllowFileAccessFromFileURLs\(false\)/);
  assert.match(source, /settings\.setAllowUniversalAccessFromFileURLs\(false\)/);
  assert.match(source, /intent\.getComponent\(\) != null \|\| intent\.getSelector\(\) != null/);
});

test("Android Google Sign-In uses the standard ID-token option first with account selection", () => {
  const source = read("android-app/app/src/main/java/com/hearttalk/app/MainActivity.java");
  assert.match(source, /GetGoogleIdOption googleOption =\s*new GetGoogleIdOption\.Builder\(\)\s*\.setServerClientId\(GOOGLE_WEB_CLIENT_ID\)\s*\.setFilterByAuthorizedAccounts\(false\)\s*\.setAutoSelectEnabled\(false\)/);
  assert.match(source, /requestGoogleCredential\(request\)/);
  assert.match(source, /startLegacyGoogleSignIn\(\)/);
  assert.match(source, /GetCredentialCancellationException/);
  assert.match(source, /googleIdTokenValidationError\(String idToken\)/);
  assert.match(source, /logSigningFingerprintOnce\(\)/);
  assert.match(source, /signing SHA-1=/);
  // Diagnostic logs must never include the raw Google ID token.
  assert.doesNotMatch(source, /android\.util\.Log\.[a-z]\([^;]*idToken\)/);
});

test("Native Google ID token handler reports missing session and logs without the token", () => {
  const html = read("index.html");
  assert.match(html, /if\(!data\?\.session\)throw new Error\("Google sign-in did not create a session/);
  assert.match(html, /console\.warn\("Native Google sign-in failed:"/);
  assert.match(html, /window\.heartTalkHandleNativeGoogleIdToken=async function\(idToken\)/);
});

test("Android debug APK workflow supports a stable Google Sign-In debug signing key", () => {
  const workflow = read(".github/workflows/android-apk.yml");
  assert.match(workflow, /ANDROID_DEBUG_KEYSTORE_BASE64:\s*\$\{\{\s*secrets\.ANDROID_DEBUG_KEYSTORE_BASE64\s*\}\}/);
  assert.match(workflow, /base64 -d/);
  assert.match(workflow, /ANDROID_DEBUG_KEYSTORE_PATH=\$KEYSTORE/);
  assert.match(workflow, /\$\{ANDROID_DEBUG_KEYSTORE_PATH:-\$HOME\/\.android\/debug\.keystore\}/);
  assert.doesNotMatch(workflow, /echo[^\n]*\$\{?ANDROID_DEBUG_KEYSTORE_BASE64/);
  const gradle = read("android-app/app/build.gradle");
  assert.match(gradle, /System\.getenv\('ANDROID_DEBUG_KEYSTORE_PATH'\)/);
  assert.match(gradle, /signingConfig signingConfigs\.debug/);
  const readme = read("android-app/README.md");
  assert.match(readme, /ANDROID_DEBUG_KEYSTORE_BASE64/);
});

test("Android Google Sign-In configuration checklist is documented", () => {
  const readme = read("android-app/README.md");
  assert.match(readme, /Permanent Google Sign-In configuration/);
  assert.match(readme, /com\.hearttalk\.app/);
  assert.match(readme, /signInWithIdToken/);
  assert.match(readme, /release upload key SHA-1/);
  assert.match(readme, /ANDROID_KEYSTORE_BASE64/);
});

test("Hosts cannot see or create coin recharge orders", () => {
  const html = read("index.html");
  assert.match(html, /id="heartTalkRechargePanel"/);
  assert.match(html, /hearttalk_get_my_account_flags/);
  assert.match(html, /Host accounts cannot recharge coins/);
  assert.match(html, /setHeartTalkRechargeVisibility/);
  const edge = read("supabase/functions/create-cashfree-order/index.ts");
  assert.match(edge, /admin\.rpc\("hearttalk_is_host_account",\{p_user_id:auth\.user\.id\}\)/);
  assert.match(edge, /Host accounts cannot recharge coins/);
  const migration = read("supabase/migrations/202612260001_host_recharge_guard_and_referrals.sql");
  assert.match(migration, /create or replace function public\.hearttalk_submit_manual_upi_recharge_request/);
  assert.match(migration, /public\.hearttalk_is_host_account\(v_user\)/);
});

test("Referral rewards are server-side, idempotent and wallet-separated", () => {
  const html = read("index.html");
  assert.match(html, /Share HeartTalk on WhatsApp/);
  assert.match(html, /get 20 coins when they join/);
  assert.doesNotMatch(html, /I can earn 100 coins when you join/);
  assert.match(html, /hearttalk_get_or_create_referral_code/);
  assert.match(html, /hearttalk_record_referral_visit/);
  assert.match(html, /hearttalk_claim_referral/);
  const migration = read("supabase/migrations/202612260001_host_recharge_guard_and_referrals.sql");
  assert.match(migration, /create table if not exists public\.hearttalk_referral_codes/);
  assert.match(migration, /create table if not exists public\.hearttalk_referral_visits/);
  assert.match(migration, /create table if not exists public\.hearttalk_referrals/);
  assert.match(migration, /create table if not exists public\.hearttalk_referral_rewards/);
  assert.match(migration, /insert into public\.wallet_ledger\(user_id, amount, entry_type, reference_id\)\s*values \(v_visit\.referrer_id, 20, 'referral_reward'/);
  assert.match(migration, /insert into public\.hearttalk_host_cash_ledger\([\s\S]{0,180}v_visit\.referrer_id, 1000, 'referral_reward'/);
  assert.match(migration, /invitee_id uuid not null unique/);
  assert.match(migration, /You cannot use your own referral link/);
  assert.match(migration, /only for new HeartTalk accounts/);
});

test("Android shares through WhatsApp and supports the invite landing handoff", () => {
  const java = read("android-app/app/src/main/java/com/hearttalk/app/MainActivity.java");
  assert.match(java, /shareOnWhatsApp\(String message\)/);
  assert.match(java, /whatsapp:\/\/send\?text=/);
  assert.match(java, /com\.whatsapp\.w4b/);
  assert.match(java, /https:\/\/wa\.me\/\?text=/);
  assert.match(java, /inviteUrlFromIntent\(Intent intent\)/);
  const manifest = read("android-app/app/src/main/AndroidManifest.xml");
  assert.match(manifest, /android:scheme="hearttalk"/);
  assert.match(manifest, /android:host="invite"/);
});

test("Support chat is subject-free, keeps history and uses Realtime read markers", () => {
  const html = read("index.html");
  assert.doesNotMatch(html, /id="htSupportSubject"/);
  assert.match(html, /hearttalk_send_support_message/);
  assert.match(html, /hearttalk_mark_support_read/);
  assert.match(html, /table:"support_messages"/);
  assert.match(html, /✓✓ Read/);
  const migration = read("supabase/migrations/202612260002_support_chat_upgrade.sql");
  assert.match(migration, /add column if not exists user_read_at timestamptz/);
  assert.match(migration, /add column if not exists admin_read_at timestamptz/);
  assert.match(migration, /'Support chat'/);
  const admin = read("admin/index.html");
  assert.match(admin, /admin_mark_support_read/);
  assert.match(admin, /hearttalk-admin-support/);
  assert.match(migration, /Support staff can read support messages/);
  assert.doesNotMatch(admin, /supportSubject/);
});

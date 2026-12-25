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
  assert.match(worker, /const CACHE_NAME = "hearttalk-v14"/);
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

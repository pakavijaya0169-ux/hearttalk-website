# HeartTalk Android wrapper

This Android Studio project wraps the published HeartTalk website in a WebView.

## Build
1. Install Android Studio (with Android SDK 35).
2. Open the `android-app` folder in Android Studio (not the repository root).
3. Allow Gradle sync and install any requested Android SDK components.
4. Connect an Android phone with USB debugging enabled, or create an emulator.
5. Press Run to install the app.

## Screenshot / recording protection
`MainActivity` polls the visible HeartTalk UI and applies Android `WindowManager.LayoutParams.FLAG_SECURE` only while `chatView`, `activeAudioCall`, or `activeVideoCall` is visible. Android then blocks OS screenshots and screen recording for those protected screens. This does not prevent filming the display with another device.

Camera and microphone permissions are requested by the WebView when a call needs them. This wrapper is a starter build and must be tested on real Android devices before public release.


Build refresh: 2026-11-11 — rebuild APK with latest website JavaScript fix.

Chat screen layout refresh: 2026-11-11.

APK refresh: include profile session and null-element fixes.


Store UI build refresh: 2026-11-11. Android WebView loads the latest HeartTalk GitHub Pages website, including the Gifts, Frames and Wallpapers Store screen.


Coin packages wallet UI updated; rebuild Android wrapper against the latest HeartTalk website.


Trigger APK rebuild for updated HeartTalk coin package list.


Rebuild Android APK after updating HeartTalk coin package pricing.


Trigger Android APK build for latest starter coin package updates.


Store catalogue refresh: 2026-11-13 — rebuild the Android WebView APK with the latest Gifts, Profile Frames and Wallpapers Store UI. Frames and wallpapers are preview-only; no purchase/apply flow is enabled.


Store blank-grid fix: 2026-11-13 — rebuild Android APK with static fallback gift cards and auth-state refresh.


## Ongoing call support (2026-11-28)
- The Android wrapper starts a native foreground service while a HeartTalk voice/video call is active. An ongoing notification lets users return after switching apps.
- Video calls enable Android Picture-in-Picture when users leave HeartTalk, where supported.
- Android 14+ requires microphone/camera permission grants before calls start; the service is started while HeartTalk is visible.
- Validate voice background continuity and video PiP on physical Android devices (Android 13, 14, and 15+) before public release. A successful Gradle build alone does not prove device-level call continuity.

- The native call foreground service also holds a partial CPU wake lock for the duration of a call so screen-off/background transitions do not immediately suspend the WebView media process; it releases the lock when the call ends.


## Signed release APK (GitHub Actions)

The repository includes a separate protected workflow at `.github/workflows/android-release.yml`. It does not create or store a signing key. Before running it, configure these **GitHub Actions repository secrets**:

- `ANDROID_KEYSTORE_BASE64`: base64-encoded upload/release keystore file.
- `ANDROID_KEYSTORE_PASSWORD`: keystore password.
- `ANDROID_KEY_ALIAS`: alias inside the keystore.
- `ANDROID_KEY_PASSWORD`: private-key password.

Create and back up your own keystore on a trusted computer using Android's `keytool`. Do not commit the keystore, put it in the repository, or paste it into ChatGPT. On Linux, base64-encode it with `base64 -w 0 your-upload-key.jks`, then save the output directly as the GitHub Actions secret `ANDROID_KEYSTORE_BASE64`. Keep the original keystore and passwords in a secure backup; losing them may prevent future app updates signed with the same identity.

After all four secrets are configured:
1. Open GitHub → Actions → **Build signed HeartTalk Android release APK**.
2. Choose **Run workflow** on `main`.
3. Confirm the job's signature-verification step succeeds.
4. Download the `HeartTalk-signed-release-apk` artifact.

The workflow validates the keystore before building, verifies the produced APK with `apksigner`, and deletes its temporary keystore copy before the job completes. Never install a release APK over an existing debug-signed installation as an update; Android signatures differ. Back up any app data, uninstall the debug build if required, then install the signed release APK.

### Physical-device release checklist
- Install on a real Android device and test signup/login, notifications, incoming/outgoing voice calls, video calls, speaker/mute/camera, screen-off call continuity, switching to WhatsApp/Gallery, PiP, app force-close, battery saver, Wi‑Fi↔mobile-network handoff, and end-call refund/Host earnings.
- Test Android 13, 14 and 15+ where available. A successful Gradle build or browser smoke test does not verify hardware microphone/camera permissions, FCM delivery, foreground-service policy or OEM battery behavior.
- Do not publish until authenticated User, Host and Admin flows and real-device call lifecycle tests pass.


## Native background call-presence heartbeat (2026-11-29)

- While a call foreground service is active, the native service sends an authenticated `hearttalk_touch_call` request every 15 seconds. This gives the server-side abandoned-call sweeper a heartbeat even when WebView JavaScript timers are throttled in the background.
- The initial call ID and current Supabase access token are passed from the trusted HeartTalk WebView into the native service in memory only. The token is not written to SharedPreferences, files, or logs.
- When the WebView is active, it refreshes the native service's in-memory access token from the current Supabase session. The native service clears its token and call ID when stopped.
- The database sweeper runs every minute and closes a call when either participant's last heartbeat is older than 45 seconds, or when the prepaid whole-minute reservation window is exhausted. Settlement uses the last confirmed presence time and refunds unused coins.
- The Android GitHub Actions debug build succeeded on 2026-11-29 (workflow run `46228383193`; artifact `HeartTalk-debug-apk`). A debug APK is not a signed release.
- Still required: test screen-off, background, OEM battery-saver and Wi-Fi/mobile handoff on physical devices. Background service heartbeats have been compiled but not yet verified on a real Android handset.


## Google Play release preparation (2026-12-05)

- Android Gradle Plugin upgraded to 8.9.1 with Gradle 8.11.1.
- App compiles and targets Android 16 (API 36), with minSdk 23.
- App version currently configured as versionCode 4 / versionName 1.2.1.
- The existing debug workflow builds the debug APK and an **unsigned validation-only** release AAB. The unsigned AAB is for CI compilation checks only and must never be uploaded to Play Console.
- The protected workflow `.github/workflows/android-play-release.yml` produces the signed `HeartTalk-Play-Release-AAB` artifact after the owner configures the four existing private signing secrets: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD`.
- Keep the original upload keystore and passwords in a secure backup. Never commit them or paste them into chat.
- Account deletion request entry points are published at `/delete-account.html` and Profile → Profile settings → Request account deletion. The request is submitted to support for identity verification; historical financial/audit data requires a separate retention-safe deletion process.
- Public Child Safety Standards are at `/child-safety.html`.

## Permanent Google Sign-In configuration (2026-12-23)
The Android app signs in with Google Credential Manager, then sends the Google ID token to the website. The website exchanges it with Supabase `signInWithIdToken` (`provider: "google"`). No client secret is stored in the app.

Required external settings (owner action, not in code):
1. **Android OAuth client** for package `com.hearttalk.app` in Google Cloud project `hearttalk0169` (Firebase). The debug SHA-1 certificate hash is already in `google-services.json` (`fc0706b1fed189d48a9137a05457689442e35f89`). Add the **release upload key SHA-1** too (get it from the Play Console upload key or from the owner keystore with `keytool -list -v`). Never commit the keystore or passwords.
2. **Web OAuth client** `125077497164-3m8d2vknkgl0nvf16lif6s7f0rcl2dah.apps.googleusercontent.com` is the server client ID used by `MainActivity` (`GOOGLE_WEB_CLIENT_ID`). Keep it as the Web client type.
3. **Supabase Auth → Providers → Google**: enable Google, add the Web client ID and its client secret in the Supabase dashboard. Add `https://pakavijaya0169-ux.github.io/hearttalk-website/` to Redirect URLs / authorized origins if the browser OAuth flow is used.
4. **Google Cloud OAuth consent screen**: publish the app (or add test users) so all users can choose an account.

Build verification:
- `Build HeartTalk Android APK` runs on pushes touching `android-app/**`; it builds the debug APK and an unsigned validation AAB without needing release secrets.
- Signed release builds need the four repository secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`; the signed Play AAB workflow fails until the owner adds them.
- Device check after installing a debug build: tap **Continue with Google**, choose an account, confirm the app signs in, and check the Play Console / Firebase logs if Google returns an error code.

### Stable CI debug APK signing (required for APK Google Sign-In)
GitHub-hosted runners create a **new random debug keystore on every build** unless a persistent keystore is provided. Every new SHA-1 needs to be registered separately with the Android OAuth client. If it is not registered, the APK shows Google error **10 (DEVELOPER_ERROR)** while the website keeps working. This is the usual cause of "Google login works on the website but not in the APK".

Fix the CI APK SHA-1 once:
1. Create or find a debug keystore. This was done in a GitHub Codespace bash terminal (no Windows PowerShell needed):
   ```bash
   mkdir -p ~/.android
   keytool -genkeypair -v -keystore ~/.android/debug.keystore -storepass android -keypass android -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Android Debug,O=Android,C=US"
   keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android -keypass android | grep SHA1
   base64 -w0 ~/.android/debug.keystore; echo
   ```
2. Register the printed `SHA1:` value in Firebase Console → Project settings → Your apps → HeartTalk Android app → **Add fingerprint**. The CI keystore created on 2026-12-25 has SHA-1 `AA:01:2D:D5:50:B0:BF:20:7B:0C:14:FF:FD:DB:7A:2D:E5:A8:34:26` and is registered in project `hearttalk0169`.
3. Open GitHub → repository **Settings → Secrets and variables → Actions → New repository secret**. Name it `ANDROID_DEBUG_KEYSTORE_BASE64` and paste the base64 output. Do not save it in the repository or send it in chat.
4. The keystore above uses alias `androiddebugkey` and passwords `android`, which are the workflow defaults. No extra secret is needed. If another keystore is used, add optional secrets `ANDROID_DEBUG_KEY_ALIAS`, `ANDROID_DEBUG_KEYSTORE_PASSWORD`, and `ANDROID_DEBUG_KEY_PASSWORD`.
5. Re-run **Build HeartTalk Android APK**. Open the `HeartTalk-debug-signing-sha1` artifact and confirm it shows the registered SHA-1 (`AA:01:2D:...:34:26`). Install that APK and test **Continue with Google** again.

The workflow uses `ANDROID_DEBUG_KEYSTORE_BASE64` only when it exists. Without this secret, each CI build still gets a fresh debug SHA-1 and will fail Google Sign-In unless that exact SHA-1 is registered.

## Manual physical-device Google Sign-In test (2026-12-23)
The Google Sign-In code builds in CI, but physical-device authentication is **not yet verified**.

### 1. Install the correct APK
- Open GitHub → Actions → **Build HeartTalk Android APK** → the latest run on branch `security/audit-webview-ci-2026-12-23`.
- Download the `HeartTalk-debug-apk` artifact and install `app-debug.apk` on a real Android phone with Google Play services.
- Also download `HeartTalk-debug-signing-sha1` from the same run. It contains the exact SHA-1 of this debug APK.
- Alternative: build and run the `android-app` project from Android Studio. That uses your local `~/.android/debug.keystore`.

### 2. Register the exact SHA-1
- The package name must be `com.hearttalk.app`.
- Open Firebase Console → project `hearttalk0169` → Project settings → Your apps → HeartTalk Android app → **Add fingerprint**.
- Add the SHA-1 from `HeartTalk-debug-signing-sha1` (or from your local debug keystore with `keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android -keypass android`).
- The existing hash in `google-services.json` is `fc0706b1fed189d48a9137a05457689442e35f89` (owner debug keystore). A CI-built APK uses a different debug key each run, so register the owner debug keystore with `ANDROID_DEBUG_KEYSTORE_BASE64` as described above; otherwise each CI APK needs its own SHA-1 registered.
- Add the **release upload key SHA-1** and the Play App Signing key SHA-1 before Play release. Get them from Play Console → App integrity, or from the owner keystore with `keytool`.
- After adding a new SHA-1, download the updated `google-services.json` from Firebase. It is safe to commit (it contains no secrets).
- Google Cloud Console → APIs & Services → Credentials → OAuth 2.0 Client IDs: confirm these clients exist in project `hearttalk0169` for package `com.hearttalk.app` and each SHA-1, and that the Web client `125077497164-3m8d2vknkgl0nvf16lif6s7f0rcl2dah.apps.googleusercontent.com` exists. If the OAuth consent screen is in Testing mode, add test users or publish the app.

### 3. Confirm Supabase and website settings
- Supabase Dashboard → Authentication → Providers → Google is enabled (public auth settings show `google: true`).
- The Google provider Client ID must be the Web client ID `125077497164-3m8d2vknkgl0nvf16lif6s7f0rcl2dah.apps.googleusercontent.com`. The Client Secret is the matching Web client secret from Google Cloud Console (owner only; never commit it).
- If Supabase shows an "Authorized Client IDs" field, add the Android client ID `125077497164-gjvjik2g5ea41q33l3p4khv8b60s62it.apps.googleusercontent.com` too. The Android app requests tokens with audience = Web client ID.
- Keep `https://pakavijaya0169-ux.github.io/hearttalk-website/` in Supabase Redirect URLs for browser Google login. The website callback already accepts the Android ID token through `signInWithIdToken({provider:"google"})`.

### 4. Test steps
1. Open HeartTalk on the phone and tap **Login / Sign Up**.
2. Tap **Continue with Google**. A Google account picker must open.
3. Choose an account. The modal must close and the top button must show **Log out**.
4. Log out. Tap **Continue with Google** again and pick another account. It must sign in to that account without an old-session loop.
5. Confirm OTP email login still works and website Google login still works in a normal browser.
6. Close and reopen the app, confirm the session is still signed in.

### 5. If it fails, send this information
- Phone model, Android version, and whether Google Play services is updated.
- The APK source: CI workflow run link or local Android Studio build.
- The exact message shown in the app.
- The `HeartTalk` log lines from `adb logcat -s HeartTalk`. Useful lines include `Google sign-in package=... signing SHA-1=...`, `Credential Manager Google sign-in failed: ...`, `Google sign-in ApiException status=...`, `Google ID token rejected: ...`.
- Browser console output from the WebView if available (Chrome remote debugging), especially `Native Google sign-in failed: ...`.
- **Do not send the Google ID token, any Supabase access token, the OAuth client secret, or the keystore password.**

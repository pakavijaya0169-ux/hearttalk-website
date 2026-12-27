package com.hearttalk.app;

import android.Manifest;
import android.app.Activity;
import android.app.PictureInPictureParams;
import android.content.Intent;
import android.content.ActivityNotFoundException;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.content.res.Configuration;
import android.os.Bundle;
import android.os.CancellationSignal;
import java.util.concurrent.Executor;
import androidx.credentials.Credential;
import androidx.credentials.CredentialManager;
import androidx.credentials.CredentialManagerCallback;
import androidx.credentials.CustomCredential;
import androidx.credentials.GetCredentialRequest;
import androidx.credentials.GetCredentialResponse;
import androidx.credentials.exceptions.GetCredentialCancellationException;
import androidx.credentials.exceptions.GetCredentialException;
import com.google.android.libraries.identity.googleid.GetGoogleIdOption;
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential;
import com.google.android.gms.auth.api.signin.GoogleSignIn;
import com.google.android.gms.auth.api.signin.GoogleSignInAccount;
import com.google.android.gms.auth.api.signin.GoogleSignInClient;
import com.google.android.gms.auth.api.signin.GoogleSignInOptions;
import com.google.android.gms.common.api.ApiException;
import android.util.Rational;
import android.util.Base64;
import android.os.Build;
import android.net.Uri;
import android.view.WindowManager;
import android.webkit.CookieManager;
import android.webkit.JavascriptInterface;
import android.webkit.PermissionRequest;
import android.webkit.WebChromeClient;
import android.webkit.ValueCallback;
import android.webkit.WebSettings;
import android.webkit.WebView;
import androidx.core.content.FileProvider;
import java.io.File;
import java.io.FileOutputStream;
import android.webkit.WebViewClient;
import android.webkit.WebResourceRequest;
import org.json.JSONObject;
import java.security.MessageDigest;
import java.util.Locale;

import com.google.firebase.messaging.FirebaseMessaging;

public class MainActivity extends Activity {
    private WebView webView;
    private volatile boolean videoCallActive = false;
    private PermissionRequest pendingPermissionRequest;
    private ValueCallback<Uri[]> fileChooserCallback;
    private static final int FILE_CHOOSER_REQUEST = 73;
    private static final int MEDIA_PERMISSION_REQUEST = 71;
    private static final int NOTIFICATION_PERMISSION_REQUEST = 72;
    private static final int GOOGLE_SIGN_IN_REQUEST = 74;
    private static final String GOOGLE_WEB_CLIENT_ID = "125077497164-3m8d2vknkgl0nvf16lif6s7f0rcl2dah.apps.googleusercontent.com";
    private CredentialManager credentialManager;
    private boolean googleSignInInProgress = false;
    private boolean signingFingerprintLogged = false;
    private final String appUrl = "https://pakavijaya0169-ux.github.io/hearttalk-website/";

    @Override public void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        credentialManager = CredentialManager.create(this);
        webView = new WebView(this);
        setContentView(webView);
        webView.addJavascriptInterface(new HeartTalkNativeBridge(), "HeartTalkNative");
        requestNotificationPermissionIfNeeded();

        CookieManager.getInstance().setAcceptCookie(true);
        CookieManager.getInstance().setAcceptThirdPartyCookies(webView, true);

        // Always load the latest hosted HeartTalk website instead of stale WebView cache.
        webView.clearCache(true);
        WebSettings settings = webView.getSettings();
        settings.setCacheMode(WebSettings.LOAD_NO_CACHE);
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setDatabaseEnabled(true);
        settings.setMediaPlaybackRequiresUserGesture(false);
        settings.setJavaScriptCanOpenWindowsAutomatically(true);
        settings.setSupportMultipleWindows(false);
        settings.setAllowFileAccess(false);
        settings.setAllowContentAccess(false);
        settings.setAllowFileAccessFromFileURLs(false);
        settings.setAllowUniversalAccessFromFileURLs(false);
        settings.setSaveFormData(false);
        settings.setMixedContentMode(WebSettings.MIXED_CONTENT_NEVER_ALLOW);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            settings.setSafeBrowsingEnabled(true);
        }

        webView.setWebViewClient(new WebViewClient() {
            @Override public void onPageFinished(WebView view, String url) {
                super.onPageFinished(view, url);
                if (isTrustedHeartTalkUrl(url)) syncFcmTokenToWebsite();
            }
            @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                return handleNavigationRequest(request.getUrl().toString());
            }

            @SuppressWarnings("deprecation")
            @Override public boolean shouldOverrideUrlLoading(WebView view, String url) {
                return handleNavigationRequest(url);
            }
        });
        webView.setWebChromeClient(new WebChromeClient() {
            @Override public void onPermissionRequest(PermissionRequest request) {
                runOnUiThread(() -> handleWebMediaPermission(request));
            }

            @Override public boolean onShowFileChooser(
                    WebView view,
                    ValueCallback<Uri[]> filePathCallback,
                    FileChooserParams fileChooserParams) {
                if (!isTrustedHeartTalkPage()) {
                    filePathCallback.onReceiveValue(null);
                    return false;
                }
                if (fileChooserCallback != null) {
                    fileChooserCallback.onReceiveValue(null);
                    fileChooserCallback = null;
                }
                fileChooserCallback = filePathCallback;
                try {
                    Intent chooserIntent = fileChooserParams.createIntent();
                    startActivityForResult(chooserIntent, FILE_CHOOSER_REQUEST);
                    return true;
                } catch (ActivityNotFoundException e) {
                    fileChooserCallback = null;
                    filePathCallback.onReceiveValue(null);
                    return false;
                }
            }

            @Override public void onPermissionRequestCanceled(PermissionRequest request) {
                if (pendingPermissionRequest == request) pendingPermissionRequest = null;
            }
        });
        String inviteUrl = inviteUrlFromIntent(getIntent());
        webView.loadUrl(inviteUrl != null ? inviteUrl : appUrl);
        webView.postDelayed(securityCheck, 500);
    }

    private String inviteUrlFromIntent(Intent intent) {
        if (intent == null || intent.getData() == null) return null;
        Uri data = intent.getData();
        if (!"hearttalk".equalsIgnoreCase(data.getScheme())
                || !"invite".equalsIgnoreCase(data.getHost())) return null;
        String visit = data.getQueryParameter("visit");
        if (visit == null
                || !visit.matches("(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")) return null;
        return appUrl + "?referral_visit=" + Uri.encode(visit);
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        String inviteUrl = inviteUrlFromIntent(intent);
        if (inviteUrl != null && webView != null && isTrustedHeartTalkPage()) {
            webView.loadUrl(inviteUrl);
        }
    }


    private boolean isTrustedHeartTalkPage() {
        if (webView == null || webView.getUrl() == null) return false;
        return isTrustedHeartTalkUrl(webView.getUrl());
    }

    private boolean isTrustedHeartTalkUrl(String url) {
        if (url == null) return false;
        Uri uri = Uri.parse(url);
        String path = uri.getPath() == null ? "" : uri.getPath();
        return "https".equalsIgnoreCase(uri.getScheme())
                && "pakavijaya0169-ux.github.io".equalsIgnoreCase(uri.getHost())
                && (path.equals("/hearttalk-website") || path.startsWith("/hearttalk-website/"));
    }

    private void openExternalUrl(Uri uri) {
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, uri));
        } catch (ActivityNotFoundException error) {
            android.util.Log.w("HeartTalk", "No app can open this external link.");
        }
    }

    // Keep HeartTalk pages inside the WebView that hosts the trusted JavaScript bridge.
    // All other links open in the device browser, so untrusted pages never receive the bridge.
    private boolean handleNavigationRequest(String url) {
        if (url == null) return true;
        Uri uri = Uri.parse(url);
        String scheme = uri.getScheme() == null ? "" : uri.getScheme().toLowerCase();
        if ("http".equals(scheme) || "https".equals(scheme)) {
            if (isTrustedHeartTalkUrl(url)) return false;
            openExternalUrl(uri);
            return true;
        }
        return handleExternalPaymentUrl(url);
    }

    private void updateVideoPipParams(boolean enabled) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return;
        try {
            PictureInPictureParams.Builder builder =
                    new PictureInPictureParams.Builder().setAspectRatio(new Rational(16, 9));
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) builder.setAutoEnterEnabled(enabled);
            setPictureInPictureParams(builder.build());
        } catch (IllegalArgumentException | IllegalStateException e) {
            android.util.Log.w("HeartTalk", "Could not update PiP parameters", e);
        }
    }

    private void updatePipWebLayout(boolean pip) {
        if (webView == null) return;
        String js = pip
                ? "(function(){document.documentElement.classList.add('hearttalk-native-pip');"
                  + "var s=document.getElementById('hearttalk-native-pip-style');if(!s){s=document.createElement('style');s.id='hearttalk-native-pip-style';"
                  + "s.textContent='html,body{width:100vw!important;height:100vh!important;margin:0!important;overflow:hidden!important;background:#000!important;}"
                  + "html.hearttalk-native-pip body>:not(#activeVideoCall){display:none!important;}"
                  + "#activeVideoCall{display:flex!important;position:fixed!important;inset:0!important;width:100vw!important;height:100vh!important;margin:0!important;padding:0!important;border-radius:0!important;overflow:hidden!important;background:#000!important;z-index:2147483647!important;}"
                  + "#activeVideoCall .active-call-top,#activeVideoCall .active-video-controls{display:none!important;}"
                  + "#activeVideoCall .active-video-stage{display:flex!important;position:relative!important;flex:1!important;width:100%!important;height:100%!important;min-height:0!important;aspect-ratio:auto!important;overflow:hidden!important;}"
                  + "#activeVideoCall #remoteCallVideoFull{display:block!important;width:100%!important;height:100%!important;object-fit:cover!important;background:#000!important;}"
                  + "#activeVideoCall #localCallVideoFull{display:block!important;position:absolute!important;right:7px!important;bottom:7px!important;width:28%!important;height:28%!important;object-fit:cover!important;border:1px solid #fff!important;border-radius:8px!important;z-index:2!important;}';"
                  + "document.head.appendChild(s);}})()"
                : "(function(){document.documentElement.classList.remove('hearttalk-native-pip');"
                  + "var s=document.getElementById('hearttalk-native-pip-style');if(s)s.remove();})()";
        webView.evaluateJavascript(js, null);
    }

    private void startNativeGoogleSignIn() {
        if (!isTrustedHeartTalkPage()) {
            android.util.Log.w("HeartTalk", "Google sign-in ignored: page is not trusted.");
            return;
        }
        if (googleSignInInProgress) {
            android.util.Log.i("HeartTalk", "Google sign-in already in progress.");
            return;
        }
        googleSignInInProgress = true;
        logSigningFingerprintOnce();
        android.util.Log.i("HeartTalk", "Google sign-in started with Credential Manager ID-token flow.");
        // Use the standard Google ID-token option first. The explicit
        // GetSignInWithGoogleOption can fail with "[16] Account reauth failed"
        // on some Credential Manager / Play services versions. Always allow
        // account selection, including accounts not yet authorized for the app.
        GetGoogleIdOption googleOption =
                new GetGoogleIdOption.Builder()
                        .setServerClientId(GOOGLE_WEB_CLIENT_ID)
                        .setFilterByAuthorizedAccounts(false)
                        .setAutoSelectEnabled(false)
                        .build();
        GetCredentialRequest request = new GetCredentialRequest.Builder()
                .addCredentialOption(googleOption)
                .build();
        // If Credential Manager fails, fall back to the legacy Google account
        // chooser and pass its ID token to the same Supabase handler.
        requestGoogleCredential(request);
    }

    private void requestGoogleCredential(GetCredentialRequest request) {
        CancellationSignal cancellationSignal = new CancellationSignal();
        Executor executor = androidx.core.content.ContextCompat.getMainExecutor(this);
        credentialManager.getCredentialAsync(
                this, request, cancellationSignal, executor,
                new CredentialManagerCallback<GetCredentialResponse, GetCredentialException>() {
                    @Override public void onResult(GetCredentialResponse response) {
                        try {
                            Credential credential = response.getCredential();
                            if (!(credential instanceof CustomCredential)
                                    || !GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL.equals(
                                            ((CustomCredential) credential).getType())) {
                                googleSignInInProgress = false;
                                android.util.Log.e("HeartTalk", "Google sign-in returned an unsupported credential type.");
                                deliverGoogleSignInError("Unsupported Google credential returned.");
                                return;
                            }
                            GoogleIdTokenCredential googleCredential =
                                    GoogleIdTokenCredential.createFrom(((CustomCredential) credential).getData());
                            deliverGoogleIdToken(googleCredential.getIdToken());
                        } catch (Exception error) {
                            googleSignInInProgress = false;
                            android.util.Log.e("HeartTalk", "Could not read Google sign-in response: "
                                    + error.getClass().getSimpleName());
                            deliverGoogleSignInError("Could not read Google sign-in response.");
                        }
                    }
                    @Override public void onError(GetCredentialException error) {
                        android.util.Log.w("HeartTalk", "Credential Manager Google sign-in failed: "
                                + error.getClass().getSimpleName() + ": " + error.getMessage());
                        if (error instanceof GetCredentialCancellationException) {
                            googleSignInInProgress = false;
                            android.util.Log.i("HeartTalk", "Google sign-in cancelled by user.");
                            deliverGoogleSignInError("Google sign-in was cancelled.");
                            return;
                        }
                        // Fall back to the legacy Google account chooser for devices
                        // where Credential Manager has no usable provider or account.
                        android.util.Log.i("HeartTalk", "Starting legacy Google account chooser fallback.");
                        startLegacyGoogleSignIn();
                    }
                });
    }

    private void startLegacyGoogleSignIn() {
        try {
            GoogleSignInOptions options = new GoogleSignInOptions.Builder(GoogleSignInOptions.DEFAULT_SIGN_IN)
                    .requestEmail()
                    .requestIdToken(GOOGLE_WEB_CLIENT_ID)
                    .build();
            GoogleSignInClient client = GoogleSignIn.getClient(this, options);
            googleSignInInProgress = true;
            startActivityForResult(client.getSignInIntent(), GOOGLE_SIGN_IN_REQUEST);
        } catch (Exception error) {
            googleSignInInProgress = false;
            android.util.Log.e("HeartTalk", "Could not launch legacy Google account chooser: "
                    + error.getClass().getSimpleName());
            deliverGoogleSignInError("Google account chooser could not open. Check Google Play services and try again.");
        }
    }

    // Decode the public JWT claims and check the expected audience before sending
    // the ID token to Supabase. Supabase still verifies the token signature.
    private String googleIdTokenValidationError(String idToken) {
        if (idToken == null || idToken.length() < 100) return "malformed";
        String[] parts = idToken.split("\\.");
        if (parts.length != 3) return "malformed";
        try {
            byte[] decoded = Base64.decode(parts[1], Base64.URL_SAFE | Base64.NO_WRAP | Base64.NO_PADDING);
            JSONObject payload = new JSONObject(new String(decoded, "UTF-8"));
            String issuer = payload.optString("iss", "");
            if (!"accounts.google.com".equals(issuer) && !"https://accounts.google.com".equals(issuer)) {
                return "issuer_mismatch";
            }
            boolean audienceMatches = false;
            Object audience = payload.opt("aud");
            if (audience instanceof String) {
                audienceMatches = GOOGLE_WEB_CLIENT_ID.equals(audience);
            } else if (audience instanceof org.json.JSONArray) {
                org.json.JSONArray audienceList = (org.json.JSONArray) audience;
                for (int i = 0; i < audienceList.length(); i++) {
                    if (GOOGLE_WEB_CLIENT_ID.equals(audienceList.optString(i))) {
                        audienceMatches = true;
                        break;
                    }
                }
            }
            if (!audienceMatches) return "audience_mismatch";
            long expiresAt = payload.optLong("exp", 0);
            if (expiresAt <= (System.currentTimeMillis() / 1000L) - 30L) return "expired";
            return null;
        } catch (Exception error) {
            return "malformed";
        }
    }

    private void deliverGoogleIdToken(String idToken) {
        googleSignInInProgress = false;
        if (!isTrustedHeartTalkPage()) {
            android.util.Log.w("HeartTalk", "Google ID token dropped: page is not trusted.");
            return;
        }
        String validationError = googleIdTokenValidationError(idToken);
        if (validationError != null) {
            android.util.Log.e("HeartTalk", "Google ID token rejected: " + validationError);
            deliverGoogleSignInError("Google returned a token this app cannot use (" + validationError
                    + "). Check the Web OAuth Client ID and SHA-1 fingerprint.");
            return;
        }
        String script = "(function(){if(typeof window.heartTalkHandleNativeGoogleIdToken!=='function')return 'missing';"
                + "window.heartTalkHandleNativeGoogleIdToken(" + JSONObject.quote(idToken) + ");return 'handled';})();";
        webView.evaluateJavascript(script, result -> {
            if (result != null && result.contains("missing")) {
                android.util.Log.e("HeartTalk", "Google ID token handler missing on the HeartTalk page.");
                deliverGoogleSignInError("HeartTalk page is not ready for Google sign-in. Refresh and try again.");
            } else {
                android.util.Log.i("HeartTalk", "Google ID token delivered to trusted HeartTalk page.");
            }
        });
    }

    private void deliverGoogleSignInError(String message) {
        googleSignInInProgress = false;
        if (!isTrustedHeartTalkPage()) return;
        String script = "(function(){var b=document.getElementById('googleLoginBtn');if(b){b.disabled=false;b.textContent='Continue with Google';}"
                + "if(window.notify)window.notify(" + JSONObject.quote(message) + ");})();";
        webView.evaluateJavascript(script, null);
    }

    private void logSigningFingerprintOnce() {
        if (signingFingerprintLogged) return;
        signingFingerprintLogged = true;
        try {
            Signature[] signatures;
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                android.content.pm.SigningInfo signingInfo = getPackageManager()
                        .getPackageInfo(getPackageName(), PackageManager.GET_SIGNING_CERTIFICATES).signingInfo;
                signatures = signingInfo == null ? null : signingInfo.getApkContentsSigners();
            } else {
                @SuppressWarnings("deprecation")
                Signature[] legacySignatures = getPackageManager()
                        .getPackageInfo(getPackageName(), PackageManager.GET_SIGNATURES).signatures;
                signatures = legacySignatures;
            }
            if (signatures == null || signatures.length == 0) {
                android.util.Log.w("HeartTalk", "Google sign-in signing certificate unavailable.");
                return;
            }
            MessageDigest digest = MessageDigest.getInstance("SHA-1");
            byte[] hash = digest.digest(signatures[0].toByteArray());
            StringBuilder fingerprint = new StringBuilder();
            for (int i = 0; i < hash.length; i++) {
                if (i > 0) fingerprint.append(':');
                fingerprint.append(String.format(Locale.US, "%02X", hash[i]));
            }
            android.util.Log.i("HeartTalk", "Google sign-in package=" + getPackageName()
                    + " signing SHA-1=" + fingerprint);
        } catch (Exception error) {
            android.util.Log.w("HeartTalk", "Could not read signing certificate fingerprint: "
                    + error.getClass().getSimpleName());
        }
    }

    public final class HeartTalkNativeBridge {
        @JavascriptInterface
        public void signInWithGoogle() {
            runOnUiThread(() -> startNativeGoogleSignIn());
        }

        @JavascriptInterface
        public void startCall(
                String callType,
                String callId,
                String accessToken,
                String supabaseUrl,
                String publishableKey) {
            final boolean video = "video".equalsIgnoreCase(callType);
            runOnUiThread(() -> {
                if (!isTrustedHeartTalkPage()) return;
                boolean micGranted = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED;
                boolean cameraGranted = !video || checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED;
                if (!micGranted || !cameraGranted) {
                    android.util.Log.w("HeartTalk", "Call foreground service not started: media permission missing");
                    return;
                }
                if (callId == null || !callId.matches("(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
                        || accessToken == null || accessToken.length() < 100 || accessToken.length() > 8192
                        || !"https://dognojmymhlaewrjqswz.supabase.co".equals(supabaseUrl)
                        || publishableKey == null || !publishableKey.startsWith("sb_publishable_")) {
                    android.util.Log.w("HeartTalk", "Call foreground service not started: invalid call session context");
                    return;
                }
                videoCallActive = video;
                if (video) updateVideoPipParams(true);
                try {
                    HeartTalkCallService.start(
                            MainActivity.this, video, callId, accessToken, supabaseUrl, publishableKey
                    );
                } catch (RuntimeException e) {
                    android.util.Log.e("HeartTalk", "Could not start call foreground service", e);
                }
            });
        }

        @JavascriptInterface
        public void updateCallAuth(String accessToken) {
            runOnUiThread(() -> {
                if (!isTrustedHeartTalkPage()
                        || accessToken == null
                        || accessToken.length() < 100
                        || accessToken.length() > 8192) return;
                try {
                    HeartTalkCallService.updateAuth(accessToken);
                } catch (RuntimeException e) {
                    android.util.Log.w("HeartTalk", "Could not refresh native call session.");
                }
            });
        }

        @JavascriptInterface
        public void shareWithdrawalQr(String dataUrl, String fileName, String message) {
            runOnUiThread(() -> {
                if (!isTrustedHeartTalkPage()) return;
                final String prefix = "data:image/png;base64,";
                if (dataUrl == null || !dataUrl.startsWith(prefix) || dataUrl.length() > 4_000_000) {
                    android.util.Log.w("HeartTalk", "Withdrawal QR share rejected: invalid image data.");
                    return;
                }
                try {
                    byte[] imageBytes = Base64.decode(dataUrl.substring(prefix.length()), Base64.DEFAULT);
                    if (imageBytes.length == 0 || imageBytes.length > 2_000_000) {
                        android.util.Log.w("HeartTalk", "Withdrawal QR share rejected: invalid image size.");
                        return;
                    }

                    File shareDirectory = new File(getCacheDir(), "hearttalk-share");
                    if (!shareDirectory.exists() && !shareDirectory.mkdirs()) {
                        android.util.Log.w("HeartTalk", "Could not create temporary QR share directory.");
                        return;
                    }

                    String safeName = fileName == null
                            ? "HeartTalk-withdrawal.png"
                            : fileName.replaceAll("[^A-Za-z0-9._-]", "_");
                    if (!safeName.toLowerCase().endsWith(".png")) safeName += ".png";
                    File imageFile = new File(shareDirectory, safeName);
                    try (FileOutputStream output = new FileOutputStream(imageFile)) {
                        output.write(imageBytes);
                        output.flush();
                    }

                    Uri contentUri = FileProvider.getUriForFile(
                            MainActivity.this,
                            getPackageName() + ".fileprovider",
                            imageFile
                    );
                    Intent shareIntent = new Intent(Intent.ACTION_SEND);
                    shareIntent.setType("image/png");
                    shareIntent.putExtra(Intent.EXTRA_STREAM, contentUri);
                    if (message != null) {
                        shareIntent.putExtra(Intent.EXTRA_TEXT, message.substring(0, Math.min(message.length(), 500)));
                    }
                    shareIntent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
                    startActivity(Intent.createChooser(shareIntent, "Share HeartTalk withdrawal QR"));
                } catch (Exception error) {
                    android.util.Log.w("HeartTalk", "Withdrawal QR sharing failed (" + error.getClass().getSimpleName() + ").");
                }
            });
        }

        @JavascriptInterface
        public void shareOnWhatsApp(String message) {
            if (message == null || message.trim().isEmpty() || message.length() > 4000) return;
            runOnUiThread(() -> {
                if (!isTrustedHeartTalkPage()) return;
                String encoded = Uri.encode(message);
                String[] packages = new String[]{"com.whatsapp", "com.whatsapp.w4b"};
                for (String pkg : packages) {
                    try {
                        Intent wa = new Intent(Intent.ACTION_VIEW, Uri.parse("whatsapp://send?text=" + encoded));
                        wa.setPackage(pkg);
                        startActivity(wa);
                        return;
                    } catch (ActivityNotFoundException ignored) {
                        // Try the next WhatsApp package or the web fallback.
                    }
                }
                try {
                    startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse("https://wa.me/?text=" + encoded)));
                } catch (ActivityNotFoundException e) {
                    android.util.Log.w("HeartTalk", "WhatsApp sharing is unavailable on this device.");
                }
            });
        }

        @JavascriptInterface
        public void stopCall() {
            runOnUiThread(() -> {
                if (!isTrustedHeartTalkPage()) return;
                videoCallActive = false;
                updateVideoPipParams(false);
                stopService(new Intent(MainActivity.this, HeartTalkCallService.class));
            });
        }
    }

    // Allow Razorpay/UPI payment apps to open from the hosted checkout page.
    // Normal HTTPS website navigation remains inside the HeartTalk WebView.
    private boolean handleExternalPaymentUrl(String url) {
        if (url == null) return true;
        Uri uri = Uri.parse(url);
        String scheme = uri.getScheme() == null ? "" : uri.getScheme().toLowerCase();
        if ("http".equals(scheme) || "https".equals(scheme)) {
            if (isTrustedHeartTalkUrl(url)) return false;
            openExternalUrl(uri);
            return true;
        }

        try {
            if ("mailto".equals(scheme)) {
            try {
                startActivity(new Intent(Intent.ACTION_SENDTO, uri));
            } catch (ActivityNotFoundException missingEmailApp) {
                android.util.Log.w("HeartTalk", "No email app is available for this request.", missingEmailApp);
            }
            return true;
        }

        if ("intent".equals(scheme)) {
                Intent intent = Intent.parseUri(url, Intent.URI_INTENT_SCHEME);
                // Never allow web content to launch an explicit Android component.
                if (intent.getComponent() != null || intent.getSelector() != null) return true;
                try {
                    startActivity(intent);
                } catch (ActivityNotFoundException missingApp) {
                    String fallback = intent.getStringExtra("browser_fallback_url");
                    if (fallback != null && fallback.startsWith("https://")) openExternalUrl(Uri.parse(fallback));
                }
                return true;
            }

            if ("upi".equals(scheme) || "tez".equals(scheme) || "phonepe".equals(scheme)
                    || "paytmmp".equals(scheme) || "gpay".equals(scheme) || "bhim".equals(scheme)) {
                startActivity(new Intent(Intent.ACTION_VIEW, uri));
                return true;
            }
        } catch (Exception ignored) {
            // Keep unsupported payment schemes from breaking the HeartTalk screen.
            return true;
        }
        return true;
    }

    private void handleWebMediaPermission(PermissionRequest request) {
        Uri origin = request.getOrigin();
        if (!isTrustedHeartTalkPage()
                || origin == null
                || !"https".equalsIgnoreCase(origin.getScheme())
                || !"pakavijaya0169-ux.github.io".equalsIgnoreCase(origin.getHost())) {
            request.deny();
            return;
        }

        java.util.ArrayList<String> requestedResources = new java.util.ArrayList<>();
        boolean needsAudio = false;
        boolean needsCamera = false;
        for (String resource : request.getResources()) {
            if (PermissionRequest.RESOURCE_AUDIO_CAPTURE.equals(resource)) {
                needsAudio = true;
                requestedResources.add(resource);
            } else if (PermissionRequest.RESOURCE_VIDEO_CAPTURE.equals(resource)) {
                needsCamera = true;
                requestedResources.add(resource);
            }
        }
        if (requestedResources.isEmpty()) {
            request.deny();
            return;
        }

        boolean audioGranted = !needsAudio
                || checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED;
        boolean cameraGranted = !needsCamera
                || checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED;
        if (audioGranted && cameraGranted) {
            request.grant(requestedResources.toArray(new String[0]));
            return;
        }

        pendingPermissionRequest = request;
        java.util.ArrayList<String> permissions = new java.util.ArrayList<>();
        if (needsAudio && !audioGranted) permissions.add(Manifest.permission.RECORD_AUDIO);
        if (needsCamera && !cameraGranted) permissions.add(Manifest.permission.CAMERA);
        requestPermissions(permissions.toArray(new String[0]), MEDIA_PERMISSION_REQUEST);
    }

    private final Runnable securityCheck = new Runnable() {
        @Override public void run() {
            if (webView == null) return;
            String js = "(function(){const visible=id=>{const e=document.getElementById(id);if(!e)return false;const s=getComputedStyle(e);return s.display!=='none'&&s.visibility!=='hidden'&&e.getBoundingClientRect().width>0&&e.getBoundingClientRect().height>0};return !!(visible('chatView')&&document.getElementById('chatView').classList.contains('active') || visible('activeAudioCall') || visible('activeVideoCall'));})()";
            webView.evaluateJavascript(js, value -> {
                boolean protect = "true".equals(value);
                if (protect) getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
                else getWindow().clearFlags(WindowManager.LayoutParams.FLAG_SECURE);
            });
            webView.postDelayed(this, 500);
        }
    };

    private void syncFcmTokenToWebsite() {
        if (webView == null) return;
        FirebaseMessaging.getInstance().getToken().addOnCompleteListener(task -> {
            if (!task.isSuccessful()) return;
            String token = task.getResult();
            if (token == null || token.trim().isEmpty()) return;

            getSharedPreferences("hearttalk_push", MODE_PRIVATE)
                    .edit().putString("fcm_token", token).apply();

            WebView currentWebView = webView;
            if (currentWebView == null) return;
            currentWebView.post(() -> {
                String pageUrl = currentWebView.getUrl();
                if (!isTrustedHeartTalkUrl(pageUrl)) return;
                String script = "(function(){if(window.heartTalkRegisterNativeFcmToken){window.heartTalkRegisterNativeFcmToken("
                        + JSONObject.quote(token) + ");}})();";
                currentWebView.evaluateJavascript(script, null);
            });
        });
    }

    @Override protected void onResume() {
        super.onResume();
        if (webView != null) syncFcmTokenToWebsite();
    }

    private void requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT >= 33 &&
                checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, NOTIFICATION_PERMISSION_REQUEST);
        }
    }

    @Override public void onRequestPermissionsResult(int requestCode, String[] permissions, int[] grantResults) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults);
        if (requestCode == MEDIA_PERMISSION_REQUEST && pendingPermissionRequest != null) {
            boolean granted = grantResults.length > 0;
            for (int result : grantResults) granted &= result == PackageManager.PERMISSION_GRANTED;
            if (granted) {
                java.util.ArrayList<String> allowedResources = new java.util.ArrayList<>();
                for (String resource : pendingPermissionRequest.getResources()) {
                    if (PermissionRequest.RESOURCE_AUDIO_CAPTURE.equals(resource)
                            && checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                        allowedResources.add(resource);
                    }
                    if (PermissionRequest.RESOURCE_VIDEO_CAPTURE.equals(resource)
                            && checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
                        allowedResources.add(resource);
                    }
                }
                if (!allowedResources.isEmpty()) pendingPermissionRequest.grant(allowedResources.toArray(new String[0]));
                else pendingPermissionRequest.deny();
            } else pendingPermissionRequest.deny();
            pendingPermissionRequest = null;
        }
    }

    @Override protected void onActivityResult(int requestCode, int resultCode, Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode == GOOGLE_SIGN_IN_REQUEST) {
            googleSignInInProgress = false;
            android.util.Log.i("HeartTalk", "Google sign-in activity resultCode=" + resultCode
                    + ", dataPresent=" + (data != null));
            if (data != null) {
                try {
                    // Google Play services can return RESULT_CANCELED while still
                    // including the real ApiException status in the result Intent.
                    // Always inspect the Intent before classifying the action as cancelled.
                    GoogleSignInAccount account = GoogleSignIn.getSignedInAccountFromIntent(data)
                            .getResult(ApiException.class);
                    if (account != null && account.getIdToken() != null) {
                        deliverGoogleIdToken(account.getIdToken());
                    } else {
                        android.util.Log.e("HeartTalk", "Google sign-in returned no ID token; resultCode="
                                + resultCode);
                        deliverGoogleSignInError("Google sign-in returned no ID token. Verify the Web OAuth Client ID and SHA-1 fingerprint.");
                    }
                } catch (ApiException error) {
                    int status = error.getStatusCode();
                    android.util.Log.e("HeartTalk", "Google sign-in ApiException status="
                            + status + ", resultCode=" + resultCode
                            + ", message=" + error.getMessage(), error);
                    if (status == 12501) {
                        deliverGoogleSignInError("Google sign-in was cancelled.");
                    } else if (status == 10) {
                        deliverGoogleSignInError("Google sign-in configuration error (10). Check the Android package, SHA-1 fingerprint and Web OAuth Client ID.");
                    } else if (status == 12500) {
                        deliverGoogleSignInError("Google sign-in failed (12500). Check Google Play services and try again.");
                    } else {
                        deliverGoogleSignInError("Google sign-in error code " + status + ". Please share this code.");
                    }
                } catch (Exception error) {
                    android.util.Log.e("HeartTalk", "Could not parse Google sign-in result; resultCode="
                            + resultCode, error);
                    deliverGoogleSignInError("Could not read Google sign-in result. Please try again.");
                }
            } else {
                android.util.Log.e("HeartTalk", "Google sign-in returned no result Intent; resultCode="
                        + resultCode);
                deliverGoogleSignInError(resultCode == RESULT_CANCELED
                        ? "Google sign-in was cancelled before a result was returned."
                        : "Google sign-in failed without a result. Please try again.");
            }
            return;
        }
        if (requestCode == FILE_CHOOSER_REQUEST) {
            if (fileChooserCallback != null) {
                Uri[] results = WebChromeClient.FileChooserParams.parseResult(resultCode, data);
                fileChooserCallback.onReceiveValue(results);
                fileChooserCallback = null;
            }
        }
    }


    @Override public void onUserLeaveHint() {
        super.onUserLeaveHint();
        if (videoCallActive && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                && Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            try {
                enterPictureInPictureMode(new PictureInPictureParams.Builder()
                        .setAspectRatio(new Rational(16, 9)).build());
            } catch (IllegalStateException | IllegalArgumentException e) {
                android.util.Log.w("HeartTalk", "Could not enter video PiP", e);
            }
        }
    }

    @Override public void onPictureInPictureModeChanged(boolean isInPictureInPictureMode,
                                                         Configuration newConfig) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig);
        updatePipWebLayout(isInPictureInPictureMode);
    }

    @Override public void onBackPressed() {
        if (webView != null && webView.canGoBack()) webView.goBack(); else super.onBackPressed();
    }

    @Override protected void onDestroy() {
        if (fileChooserCallback != null) { fileChooserCallback.onReceiveValue(null); fileChooserCallback = null; }
        if (webView != null) { webView.removeCallbacks(securityCheck); webView.destroy(); webView = null; }
        super.onDestroy();
    }
}
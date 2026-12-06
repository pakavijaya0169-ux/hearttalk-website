package com.hearttalk.app;

import android.app.Activity;
import android.util.Log;
import android.webkit.WebView;

import androidx.annotation.NonNull;

import com.android.billingclient.api.BillingClient;
import com.android.billingclient.api.BillingClientStateListener;
import com.android.billingclient.api.BillingFlowParams;
import com.android.billingclient.api.BillingResult;
import com.android.billingclient.api.ConsumeParams;
import com.android.billingclient.api.PendingPurchasesParams;
import com.android.billingclient.api.ProductDetails;
import com.android.billingclient.api.ProductDetailsResponseListener;
import com.android.billingclient.api.Purchase;
import com.android.billingclient.api.PurchasesUpdatedListener;
import com.android.billingclient.api.QueryProductDetailsParams;
import com.android.billingclient.api.QueryProductDetailsResult;
import com.android.billingclient.api.QueryPurchasesParams;

import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class HeartTalkPlayBilling implements PurchasesUpdatedListener {
    private static final String TAG = "HeartTalkPlayBilling";
    private static final String SUPABASE_URL = "https://dognojmymhlaewrjqswz.supabase.co";
    private static final String SUPABASE_PUBLISHABLE_KEY =
            "sb_publishable_e9ugpv_1hT1kSOCHpLWk2w_lB-ccMJk";
    private static final String VERIFY_ENDPOINT =
            SUPABASE_URL + "/functions/v1/verify-google-play-purchase";
    private static final Set<String> ALLOWED_PRODUCTS = Collections.unmodifiableSet(
            new HashSet<>(Arrays.asList(
                    "hearttalk_coins_trial",
                    "hearttalk_coins_mini",
                    "hearttalk_coins_basic",
                    "hearttalk_coins_value",
                    "hearttalk_coins_plus",
                    "hearttalk_coins_pro",
                    "hearttalk_coins_ultra"
            ))
    );

    private final Activity activity;
    private final WebView webView;
    private final BillingClient billingClient;
    private final ExecutorService networkExecutor = Executors.newSingleThreadExecutor();
    private volatile String currentUserId = "";
    private volatile String currentAccessToken = "";
    private boolean connectionInProgress = false;
    private final List<Runnable> connectionCallbacks = new ArrayList<>();

    public HeartTalkPlayBilling(Activity activity, WebView webView) {
        this.activity = activity;
        this.webView = webView;
        billingClient = BillingClient.newBuilder(activity)
                .setListener(this)
                .enablePendingPurchases(
                        PendingPurchasesParams.newBuilder().enableOneTimeProducts().build()
                )
                .enableAutoServiceReconnection()
                .build();
    }

    public void updateAuth(String userId, String accessToken) {
        if (!isValidUserId(userId) || !isValidToken(accessToken)) return;
        currentUserId = userId;
        currentAccessToken = accessToken;
        reconcilePendingPurchases();
    }

    public void startCoinPurchase(String productId, String userId, String accessToken) {
        if (!ALLOWED_PRODUCTS.contains(productId)) {
            notifyWeb(false, "This HeartTalk coin product is not supported in this app.", 0);
            return;
        }
        if (!isValidUserId(userId) || !isValidToken(accessToken)) {
            notifyWeb(false, "Your login session expired. Please sign in again.", 0);
            return;
        }

        currentUserId = userId;
        currentAccessToken = accessToken;
        ensureConnected(() -> queryAndLaunch(productId));
    }

    public void reconcilePendingPurchases() {
        if (currentUserId.isEmpty() || currentAccessToken.isEmpty()) return;
        ensureConnected(() -> {
            QueryPurchasesParams params = QueryPurchasesParams.newBuilder()
                    .setProductType(BillingClient.ProductType.INAPP)
                    .build();
            billingClient.queryPurchasesAsync(params, (result, purchases) -> {
                if (result.getResponseCode() != BillingClient.BillingResponseCode.OK || purchases == null) {
                    Log.w(TAG, "Could not query pending Play purchases: " + result.getResponseCode());
                    return;
                }
                for (Purchase purchase : purchases) processPurchase(purchase);
            });
        });
    }

    private void ensureConnected(Runnable action) {
        activity.runOnUiThread(() -> {
            if (billingClient.isReady()) {
                action.run();
                return;
            }
            synchronized (connectionCallbacks) {
                connectionCallbacks.add(action);
                if (connectionInProgress) return;
                connectionInProgress = true;
            }
            billingClient.startConnection(new BillingClientStateListener() {
                @Override
                public void onBillingSetupFinished(@NonNull BillingResult result) {
                    List<Runnable> callbacks;
                    synchronized (connectionCallbacks) {
                        connectionInProgress = false;
                        callbacks = new ArrayList<>(connectionCallbacks);
                        connectionCallbacks.clear();
                    }
                    if (result.getResponseCode() != BillingClient.BillingResponseCode.OK) {
                        Log.w(TAG, "Google Play Billing connection failed: " + result.getResponseCode());
                        notifyWeb(false, "Google Play billing is unavailable. Please update Play Store and try again.", 0);
                        return;
                    }
                    for (Runnable callback : callbacks) callback.run();
                }

                @Override
                public void onBillingServiceDisconnected() {
                    Log.w(TAG, "Google Play Billing service disconnected.");
                }
            });
        });
    }

    private void queryAndLaunch(String productId) {
        QueryProductDetailsParams.Product product = QueryProductDetailsParams.Product.newBuilder()
                .setProductId(productId)
                .setProductType(BillingClient.ProductType.INAPP)
                .build();
        QueryProductDetailsParams params = QueryProductDetailsParams.newBuilder()
                .setProductList(Collections.singletonList(product))
                .build();

        billingClient.queryProductDetailsAsync(params, new ProductDetailsResponseListener() {
            @Override
            public void onProductDetailsResponse(
                    @NonNull BillingResult result,
                    @NonNull QueryProductDetailsResult queryResult
            ) {
                if (result.getResponseCode() != BillingClient.BillingResponseCode.OK) {
                    notifyWeb(false, "Google Play could not load this coin package.", 0);
                    return;
                }
                ProductDetails details = null;
                for (ProductDetails candidate : queryResult.getProductDetailsList()) {
                    if (productId.equals(candidate.getProductId())) {
                        details = candidate;
                        break;
                    }
                }
                if (details == null) {
                    notifyWeb(false, "This coin pack is not active in Google Play Console yet.", 0);
                    return;
                }

                String offerToken = null;
                List<ProductDetails.OneTimePurchaseOfferDetails> offers =
                        details.getOneTimePurchaseOfferDetailsList();
                if (offers != null && !offers.isEmpty()) {
                    offerToken = offers.get(0).getOfferToken();
                } else {
                    ProductDetails.OneTimePurchaseOfferDetails defaultOffer =
                            details.getOneTimePurchaseOfferDetails();
                    if (defaultOffer != null) offerToken = defaultOffer.getOfferToken();
                }

                BillingFlowParams.ProductDetailsParams.Builder productParams =
                        BillingFlowParams.ProductDetailsParams.newBuilder()
                                .setProductDetails(details);
                if (offerToken != null && !offerToken.isEmpty()) {
                    productParams.setOfferToken(offerToken);
                }

                try {
                    BillingFlowParams flowParams = BillingFlowParams.newBuilder()
                            .setObfuscatedAccountId(sha256Hex(currentUserId))
                            .setProductDetailsParamsList(Collections.singletonList(productParams.build()))
                            .build();
                    BillingResult launchResult = billingClient.launchBillingFlow(activity, flowParams);
                    if (launchResult.getResponseCode() != BillingClient.BillingResponseCode.OK) {
                        notifyWeb(false, "Google Play could not open checkout. Please try again.", 0);
                    }
                } catch (Exception error) {
                    Log.e(TAG, "Could not launch Google Play checkout.", error);
                    notifyWeb(false, "Google Play checkout could not be started.", 0);
                }
            }
        });
    }

    @Override
    public void onPurchasesUpdated(
            @NonNull BillingResult billingResult,
            List<Purchase> purchases
    ) {
        if (billingResult.getResponseCode() == BillingClient.BillingResponseCode.OK && purchases != null) {
            for (Purchase purchase : purchases) processPurchase(purchase);
        } else if (billingResult.getResponseCode() == BillingClient.BillingResponseCode.USER_CANCELED) {
            notifyWeb(false, "Purchase cancelled.", 0);
        } else {
            Log.w(TAG, "Google Play purchase update error: " + billingResult.getResponseCode());
            notifyWeb(false, "Google Play could not complete the purchase. No coins were added.", 0);
        }
    }

    private void processPurchase(Purchase purchase) {
        if (purchase == null || purchase.getPurchaseState() != Purchase.PurchaseState.PURCHASED) {
            // Pending cash payments are not credited until Google changes the state to PURCHASED.
            return;
        }
        if (currentUserId.isEmpty() || currentAccessToken.isEmpty()) {
            notifyWeb(false, "Sign in to HeartTalk to finish delivering your verified Play purchase.", 0);
            return;
        }
        List<String> products = purchase.getProducts();
        if (products == null || products.size() != 1 || !ALLOWED_PRODUCTS.contains(products.get(0))) {
            notifyWeb(false, "The purchased Google Play product is not recognized by HeartTalk.", 0);
            return;
        }
        final String productId = products.get(0);
        final String token = purchase.getPurchaseToken();
        final String userId = currentUserId;
        final String bearer = currentAccessToken;

        networkExecutor.execute(() -> {
            HttpURLConnection connection = null;
            try {
                URL url = new URL(VERIFY_ENDPOINT);
                connection = (HttpURLConnection) url.openConnection();
                connection.setRequestMethod("POST");
                connection.setConnectTimeout(15000);
                connection.setReadTimeout(20000);
                connection.setDoOutput(true);
                connection.setRequestProperty("Content-Type", "application/json");
                connection.setRequestProperty("apikey", SUPABASE_PUBLISHABLE_KEY);
                connection.setRequestProperty("Authorization", "Bearer " + bearer);

                JSONObject request = new JSONObject();
                request.put("product_id", productId);
                request.put("purchase_token", token);
                byte[] body = request.toString().getBytes(StandardCharsets.UTF_8);
                try (OutputStream output = connection.getOutputStream()) {
                    output.write(body);
                }

                int status = connection.getResponseCode();
                InputStream stream = status >= 200 && status < 300
                        ? connection.getInputStream()
                        : connection.getErrorStream();
                String responseBody = readAll(stream);
                JSONObject response = new JSONObject(responseBody);
                boolean success = status >= 200 && status < 300 && response.optBoolean("success", false);
                if (!success) {
                    String message = response.optString("error", "Google Play purchase verification is still pending.");
                    notifyWeb(false, message, 0);
                    return;
                }

                int coins = response.optInt("coins", 0);
                notifyWeb(true, "Google Play purchase verified. " + coins + " coins added to your wallet.", coins);
            } catch (Exception error) {
                Log.e(TAG, "Google Play purchase verification request failed.", error);
                notifyWeb(false, "Payment was received by Google Play, but HeartTalk has not confirmed coin delivery yet. Open Wallet again to retry.", 0);
            } finally {
                if (connection != null) connection.disconnect();
            }
        });
    }

    private static String readAll(InputStream stream) throws Exception {
        if (stream == null) return "";
        StringBuilder value = new StringBuilder();
        try (BufferedReader reader = new BufferedReader(new InputStreamReader(stream, StandardCharsets.UTF_8))) {
            String line;
            while ((line = reader.readLine()) != null) value.append(line);
        }
        return value.toString();
    }

    private static String sha256Hex(String value) throws Exception {
        byte[] digest = MessageDigest.getInstance("SHA-256")
                .digest(value.getBytes(StandardCharsets.UTF_8));
        StringBuilder result = new StringBuilder();
        for (byte b : digest) result.append(String.format("%02x", b & 0xff));
        return result.toString();
    }

    private static boolean isValidUserId(String value) {
        return value != null && value.matches("(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$");
    }

    private static boolean isValidToken(String value) {
        return value != null && value.length() >= 100 && value.length() <= 8192;
    }

    private void notifyWeb(boolean success, String message, int coins) {
        activity.runOnUiThread(() -> {
            if (webView == null) return;
            try {
                JSONObject result = new JSONObject();
                result.put("success", success);
                result.put("message", message);
                result.put("coins", coins);
                String payload = result.toString();
                webView.evaluateJavascript(
                        "(function(){if(window.heartTalkNativePurchaseResult){window.heartTalkNativePurchaseResult(" +
                                JSONObject.quote(payload) + ");}})();",
                        null
                );
            } catch (Exception error) {
                Log.w(TAG, "Could not update the HeartTalk WebView about Play Billing result.");
            }
        });
    }

    public void close() {
        try {
            billingClient.endConnection();
        } catch (Exception ignored) {
        }
        networkExecutor.shutdown();
    }
}

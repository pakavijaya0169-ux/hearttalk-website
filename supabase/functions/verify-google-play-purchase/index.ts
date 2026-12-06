import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, x-client-info, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" },
  });

type ServiceAccount = {
  client_email: string;
  private_key: string;
  token_uri?: string;
};

function base64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function utf8Base64Url(value: string): string {
  return base64Url(new TextEncoder().encode(value));
}

function pemToDer(pem: string): Uint8Array {
  const cleaned = pem.replace(/-----BEGIN PRIVATE KEY-----/g, "")
    .replace(/-----END PRIVATE KEY-----/g, "")
    .replace(/\s+/g, "");
  const binary = atob(cleaned);
  return Uint8Array.from(binary, (char) => char.charCodeAt(0));
}

async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

async function getGoogleAccessToken(serviceAccount: ServiceAccount): Promise<string> {
  if (!serviceAccount.client_email || !serviceAccount.private_key) {
    throw new Error("Google Play service account JSON is incomplete");
  }
  const tokenUri = serviceAccount.token_uri || "https://oauth2.googleapis.com/token";
  const now = Math.floor(Date.now() / 1000);
  const header = utf8Base64Url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const payload = utf8Base64Url(JSON.stringify({
    iss: serviceAccount.client_email,
    scope: "https://www.googleapis.com/auth/androidpublisher",
    aud: tokenUri,
    iat: now,
    exp: now + 3600,
  }));
  const signingInput = header + "." + payload;
  const privateKey = await crypto.subtle.importKey(
    "pkcs8",
    pemToDer(serviceAccount.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = new Uint8Array(await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    privateKey,
    new TextEncoder().encode(signingInput),
  ));
  const assertion = signingInput + "." + base64Url(signature);

  const response = await fetch(tokenUri, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  const result = await response.json().catch(() => ({}));
  if (!response.ok || typeof result.access_token !== "string") {
    console.error("Google OAuth token request failed", response.status);
    throw new Error("Google Play verification credentials could not be authorized");
  }
  return result.access_token;
}

async function googleGet(url: string, accessToken: string): Promise<Record<string, any>> {
  const response = await fetch(url, {
    headers: { Authorization: "Bearer " + accessToken },
  });
  const result = await response.json().catch(() => ({}));
  if (!response.ok) {
    console.error("Google Play API request failed", response.status);
    throw new Error("Google Play could not confirm this purchase");
  }
  return result;
}

function priceToPaise(money: Record<string, any>): bigint {
  if (!money || money.currencyCode !== "INR") {
    throw new Error("Google Play product price is not in INR");
  }
  const units = BigInt(String(money.units ?? "0"));
  const nanos = Number(money.nanos ?? 0);
  if (!Number.isInteger(nanos) || nanos < 0 || nanos >= 1_000_000_000 || nanos % 10_000_000 !== 0) {
    throw new Error("Google Play product price has unsupported precision");
  }
  return units * 100n + BigInt(nanos / 10_000_000);
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return json({ error: "Method not allowed" }, 405);

  try {
    const authorization = request.headers.get("Authorization") || "";
    const accessToken = authorization.replace(/^Bearer\s+/i, "").trim();
    if (!accessToken) return json({ error: "Please sign in first." }, 401);

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const serviceAccountJson = Deno.env.get("GOOGLE_PLAY_SERVICE_ACCOUNT_JSON");
    const packageName = Deno.env.get("GOOGLE_PLAY_PACKAGE_NAME") || "com.hearttalk.app";

    if (!supabaseUrl || !anonKey || !serviceRoleKey) {
      return json({ error: "Purchase verification is not configured." }, 503);
    }
    if (!serviceAccountJson) {
      return json({ error: "Google Play purchase verification is awaiting secure service-account setup." }, 503);
    }

    const authClient = createClient(supabaseUrl, anonKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: authData, error: authError } = await authClient.auth.getUser(accessToken);
    if (authError || !authData.user) return json({ error: "Your session expired. Please sign in again." }, 401);
    const userId = authData.user.id;

    const body = await request.json().catch(() => ({}));
    const productId = typeof body.product_id === "string" ? body.product_id.trim() : "";
    const purchaseToken = typeof body.purchase_token === "string" ? body.purchase_token.trim() : "";
    if (!/^[a-zA-Z0-9._-]{3,100}$/.test(productId)
        || purchaseToken.length < 20 || purchaseToken.length > 2048) {
      return json({ error: "Google Play purchase details are invalid." }, 400);
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    const { data: eligible, error: eligibilityError } = await admin.rpc(
      "hearttalk_is_eligible_regular_user",
      { p_user_id: userId },
    );
    if (eligibilityError) {
      console.error("Google Play eligibility check failed", eligibilityError.message);
      return json({ error: "Account eligibility could not be verified." }, 503);
    }
    if (eligible !== true) {
      return json({ error: "Coin purchases are available only to active adult regular Users." }, 403);
    }

    const { data: packageRow, error: packageError } = await admin
      .from("coin_packages")
      .select("package_code,coins,base_coins,paid_coins,bonus_coins,amount_paise,google_play_product_id,active")
      .eq("google_play_product_id", productId)
      .eq("active", true)
      .maybeSingle();
    if (packageError || !packageRow) return json({ error: "This Google Play coin product is unavailable." }, 404);

    const serviceAccount = JSON.parse(serviceAccountJson) as ServiceAccount;
    const googleAccessToken = await getGoogleAccessToken(serviceAccount);
    const purchaseUrl =
      "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/" + encodeURIComponent(packageName) +
      "/purchases/productsv2/tokens/" + encodeURIComponent(purchaseToken);
    const purchase = await googleGet(purchaseUrl, googleAccessToken);

    if (purchase.purchaseStateContext?.purchaseState !== "PURCHASED") {
      return json({ error: "Google Play has not completed this purchase yet." }, 409);
    }
    if (purchase.obfuscatedExternalAccountId !== await sha256Hex(userId)) {
      return json({ error: "This Google Play purchase belongs to a different HeartTalk account." }, 403);
    }
    const purchaseLines = Array.isArray(purchase.productLineItem) ? purchase.productLineItem : [];
    if (purchaseLines.length !== 1 || purchaseLines[0]?.productId !== productId) {
      return json({ error: "Google Play product details do not match the selected coin package." }, 409);
    }
    const purchaseQuantity = Number(purchaseLines[0]?.productOfferDetails?.quantity ?? 1);
    if (purchaseQuantity !== 1) return json({ error: "Only single-quantity coin purchases are supported." }, 409);
    const googleOrderId = typeof purchase.orderId === "string" ? purchase.orderId : "";
    if (!googleOrderId) return json({ error: "Google Play did not return a valid order reference." }, 409);
    if (purchase.regionCode && purchase.regionCode !== "IN") {
      return json({ error: "This HeartTalk coin package is configured for India purchases only." }, 403);
    }

    const orderUrl =
      "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/" + encodeURIComponent(packageName) +
      "/orders/" + encodeURIComponent(googleOrderId);
    const order = await googleGet(orderUrl, googleAccessToken);
    if (order.orderId !== googleOrderId || order.purchaseToken !== purchaseToken || order.state !== "PROCESSED") {
      return json({ error: "Google Play order is not in a completed, payable state." }, 409);
    }
    const orderLines = Array.isArray(order.lineItems) ? order.lineItems : [];
    if (orderLines.length !== 1) return json({ error: "Google Play order must contain exactly one product." }, 409);
    const line = orderLines[0];
    const orderedQuantity = Number(line?.oneTimePurchaseDetails?.quantity ?? 1);
    if (line?.productId !== productId || orderedQuantity !== 1) {
      return json({ error: "Google Play order product or quantity does not match." }, 409);
    }
    const cataloguePricePaise = priceToPaise(line.listingPrice);
    if (cataloguePricePaise !== BigInt(packageRow.amount_paise)) {
      console.error("Google Play listing price does not match HeartTalk catalogue", {
        productId,
        googlePricePaise: cataloguePricePaise.toString(),
        expectedPaise: String(packageRow.amount_paise),
      });
      return json({ error: "Google Play price does not match the active HeartTalk package price." }, 409);
    }

    const { data: creditResult, error: creditError } = await admin.rpc(
      "hearttalk_credit_verified_google_play_purchase",
      {
        p_user_id: userId,
        p_product_id: productId,
        p_purchase_token: purchaseToken,
        p_google_order_id: googleOrderId,
        p_amount_paise: Number(packageRow.amount_paise),
        p_currency: "INR",
      },
    );
    if (creditError) {
      console.error("Google Play wallet credit failed", creditError.message);
      return json({ error: "The verified Google Play purchase could not be applied to the HeartTalk wallet." }, 503);
    }

    let consumed = purchase.productLineItem?.[0]?.productOfferDetails?.consumptionState === "CONSUMPTION_STATE_CONSUMED";
    if (!consumed) {
      const consumeUrl =
        "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/" + encodeURIComponent(packageName) +
        "/purchases/products/" + encodeURIComponent(productId) +
        "/tokens/" + encodeURIComponent(purchaseToken) + ":consume";
      const consumeResponse = await fetch(consumeUrl, {
        method: "POST",
        headers: { Authorization: "Bearer " + googleAccessToken },
      });
      consumed = consumeResponse.ok;
      if (!consumed) {
        console.error("Google Play coin purchase consumption is pending", consumeResponse.status);
      }
    }

    return json({
      success: true,
      status: creditResult?.status || "credited",
      coins: Number(packageRow.coins),
      base_coins: Number(packageRow.base_coins ?? packageRow.paid_coins ?? Number(packageRow.coins) - Number(packageRow.bonus_coins)),
      bonus_coins: Number(packageRow.bonus_coins || 0),
      consumption_pending: !consumed,
    });
  } catch (error) {
    console.error("verify-google-play-purchase:", error instanceof Error ? error.message : "unknown error");
    return json({
      error: error instanceof Error ? error.message : "Google Play purchase verification failed.",
    }, 500);
  }
});

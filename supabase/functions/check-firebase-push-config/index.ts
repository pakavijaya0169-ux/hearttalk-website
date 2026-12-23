// Secret-safe Firebase FCM configuration diagnostic.
// Admin-only. Verifies the service-account key by obtaining a Google OAuth token.
// Does not return or log the private key, JWT assertion, or OAuth access token.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "https://pakavijaya0169-ux.github.io",
  "Access-Control-Allow-Headers": "authorization, apikey, x-client-info, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS"
};
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status,
  headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" }
});

function b64url(value: Uint8Array | string): string {
  const bytes = typeof value === "string" ? new TextEncoder().encode(value) : value;
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}
function pemBytes(pem: string): Uint8Array {
  const base64 = pem
    .replace(/-----BEGIN PRIVATE KEY-----/g, "")
    .replace(/-----END PRIVATE KEY-----/g, "")
    .replace(/\s/g, "");
  const raw = atob(base64);
  return Uint8Array.from(raw, c => c.charCodeAt(0));
}
async function verifyGoogleOAuth(sa: Record<string, unknown>): Promise<{ok:boolean; code?:string}> {
  try {
    const email = String(sa.client_email || "");
    const privateKey = String(sa.private_key || "");
    if (!email || !privateKey.includes("BEGIN PRIVATE KEY")) return { ok:false, code:"invalid_service_account_fields" };
    const now = Math.floor(Date.now() / 1000);
    const unsigned = b64url(JSON.stringify({ alg:"RS256", typ:"JWT" })) + "." +
      b64url(JSON.stringify({
        iss: email,
        scope: "https://www.googleapis.com/auth/firebase.messaging",
        aud: "https://oauth2.googleapis.com/token",
        iat: now,
        exp: now + 300
      }));
    const key = await crypto.subtle.importKey(
      "pkcs8", pemBytes(privateKey),
      { name:"RSASSA-PKCS1-v1_5", hash:"SHA-256" }, false, ["sign"]
    );
    const signature = new Uint8Array(await crypto.subtle.sign(
      "RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned)
    ));
    const assertion = unsigned + "." + b64url(signature);
    const response = await fetch("https://oauth2.googleapis.com/token", {
      method:"POST",
      headers: { "Content-Type":"application/x-www-form-urlencoded" },
      body: new URLSearchParams({
        grant_type:"urn:ietf:params:oauth:grant-type:jwt-bearer",
        assertion
      })
    });
    const payload = await response.json().catch(() => ({}));
    if (!response.ok || !payload.access_token) {
      const rawCode = String(payload.error || "google_oauth_failed");
      const safeCode = /^[a-z0-9_]{1,60}$/i.test(rawCode) ? rawCode : "google_oauth_failed";
      return { ok:false, code:safeCode };
    }
    // Never return or log payload.access_token.
    return { ok:true };
  } catch {
    return { ok:false, code:"key_parse_or_signature_failed" };
  }
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers:cors });
  if (req.method !== "POST") return reply({ error:"POST required" },405);

  const authorization = req.headers.get("Authorization") || "";
  if (!authorization.startsWith("Bearer ")) return reply({ error:"Admin sign-in required" },401);
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceKey) return reply({ error:"Supabase server configuration missing" },503);

  const userClient = createClient(supabaseUrl, anonKey || serviceKey, {
    global:{ headers:{ Authorization:authorization } },
    auth:{ persistSession:false, autoRefreshToken:false }
  });
  const { data:userData, error:userError } = await userClient.auth.getUser();
  if (userError || !userData.user) return reply({ error:"Invalid admin session" },401);

  // Read the caller's own role using their verified session. The table explicitly
  // allows members to read their own role; this avoids relying on service-role
  // key configuration for an authorization-only diagnostic.
  const { data:role, error:roleError } = await userClient.from("hearttalk_user_roles")
    .select("user_id").eq("user_id",userData.user.id).eq("role","admin").maybeSingle();
  if (roleError) return reply({ error:"Admin role verification failed", code:"admin_role_lookup_failed" },403);
  if (!role) return reply({ error:"This account does not have the HeartTalk admin role", code:"admin_role_required" },403);

  const raw = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON") || "";
  const registered = await userClient.from("hearttalk_push_tokens").select("id,user_id",{count:"exact"}).eq("enabled",true).limit(1000);
  if (registered.error) return reply({ error:"Could not inspect registered device-token count", code:"push_token_read_failed" },500);
  const enabledTokenCount = registered.count ?? (registered.data || []).length;
  const enabledUserCount = new Set((registered.data || []).map(x => x.user_id)).size;

  if (!raw) {
    return reply({
      ok:false, configured:false, oauth_verified:false,
      expected_project_id:"hearttalk0169",
      enabled_token_count:enabledTokenCount,
      enabled_user_count:enabledUserCount,
      error_code:"firebase_service_account_secret_missing",
      message:"FIREBASE_SERVICE_ACCOUNT_JSON is not configured."
    });
  }

  let sa: Record<string, unknown>;
  try { sa = JSON.parse(raw); }
  catch {
    return reply({
      ok:false, configured:true, oauth_verified:false,
      expected_project_id:"hearttalk0169",
      enabled_token_count:enabledTokenCount,
      enabled_user_count:enabledUserCount,
      error_code:"invalid_json",
      message:"Firebase service-account secret is not valid JSON."
    });
  }

  const projectId = String(sa.project_id || "");
  const fieldsPresent = !!(sa.client_email && sa.private_key && projectId);
  if (!fieldsPresent) {
    return reply({
      ok:false, configured:true, oauth_verified:false,
      firebase_project_id:projectId || null,
      project_matches:projectId==="hearttalk0169",
      enabled_token_count:enabledTokenCount,
      enabled_user_count:enabledUserCount,
      error_code:"missing_required_fields",
      message:"Firebase JSON is missing project_id, client_email or private_key."
    });
  }

  const projectMatches = projectId === "hearttalk0169";
  if (!projectMatches) {
    return reply({
      ok:false, configured:true, oauth_verified:false,
      firebase_project_id:projectId,
      project_matches:false,
      enabled_token_count:enabledTokenCount,
      enabled_user_count:enabledUserCount,
      error_code:"firebase_project_mismatch",
      message:"Firebase service account project does not match HeartTalk Android project."
    });
  }

  const oauth = await verifyGoogleOAuth(sa);
  return reply({
    ok:oauth.ok,
    configured:true,
    oauth_verified:oauth.ok,
    firebase_project_id:projectId,
    project_matches:true,
    enabled_token_count:enabledTokenCount,
    enabled_user_count:enabledUserCount,
    error_code:oauth.ok?null:oauth.code,
    message:oauth.ok
      ? (enabledTokenCount>0 ? "Firebase OAuth credential is valid. Registered device tokens are available." : "Firebase OAuth credential is valid, but no device tokens are registered yet.")
      : "Firebase credential did not obtain a Google OAuth token. Rotate the service-account key and update the Supabase secret."
  });
});
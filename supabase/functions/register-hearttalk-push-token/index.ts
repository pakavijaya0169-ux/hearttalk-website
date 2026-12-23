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

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ ok: false, error: "Method not allowed" }, 405);

  const authorization = req.headers.get("Authorization") || "";
  const match = authorization.match(/^Bearer\s+(.+)$/i);
  if (!match) return reply({ ok: false, error: "Authentication required" }, 401);

  const url = Deno.env.get("SUPABASE_URL") || "";
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  if (!url || !serviceKey) return reply({ ok: false, error: "Server configuration missing" }, 503);

  const admin = createClient(url, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false }
  });

  const { data: authData, error: authError } = await admin.auth.getUser(match[1]);
  if (authError || !authData.user) return reply({ ok: false, error: "Invalid or expired session" }, 401);

  let body: unknown;
  try {
    body = await req.json();
  } catch {
    return reply({ ok: false, error: "Invalid JSON body" }, 400);
  }

  const input = body as { fcm_token?: unknown; platform?: unknown };
  const token = typeof input.fcm_token === "string" ? input.fcm_token.trim() : "";
  const platform = typeof input.platform === "string" ? input.platform : "";

  if (!token || !/^[A-Za-z0-9:_-]{20,4096}$/.test(token)) return reply({ ok: false, error: "A valid FCM token is required" }, 400);
  if (!["web", "android", "ios"].includes(platform)) return reply({ ok: false, error: "Unsupported platform" }, 400);

  // FCM tokens are unique per app installation. When a signed-in user changes
  // accounts on the same device, transfer ownership of that token to the
  // currently authenticated account instead of failing the RLS upsert.
  const { error } = await admin.from("hearttalk_push_tokens").upsert({
    user_id: authData.user.id,
    fcm_token: token,
    platform,
    enabled: true,
    updated_at: new Date().toISOString()
  }, { onConflict: "fcm_token" });

  if (error) {
    return reply({ ok: false, error: "Could not register this device for notifications" }, 500);
  }

  return reply({ ok: true });
});

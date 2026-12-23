import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "https://pakavijaya0169-ux.github.io",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" },
  });

async function meterUsage() {
  const key = Deno.env.get("METERED_TURN_API_KEY");
  if (!key) return { status: "not_configured", message: "METERED_TURN_API_KEY is not configured." };
  try {
    const endpoint = "https://hearttalkcalls.metered.live/api/v1/turn/current_usage?secretKey=" + encodeURIComponent(key);
    const response = await fetch(endpoint, { signal: AbortSignal.timeout(9000) });
    const data = await response.json().catch(() => ({}));
    if (!response.ok) {
      return { status: "provider_error", http_status: response.status, message: String(data?.message || "Metered usage API could not return usage.") };
    }
    const quota = Number(data.quotaInGB);
    const usage = Number(data.usageInGB);
    const overage = Number(data.overageInGB);
    if (![quota, usage, overage].every(Number.isFinite)) {
      return { status: "invalid_response", message: "Metered returned an unexpected usage response." };
    }
    return { status: "connected", quota_gb: quota, usage_gb: usage, overage_gb: overage, source: "Metered current billing-cycle usage API" };
  } catch {
    return { status: "provider_error", message: "Metered usage request failed or timed out." };
  }
}

async function openAiUsage() {
  const key = Deno.env.get("OPENAI_ADMIN_API_KEY");
  if (!key) return { status: "not_configured", message: "OPENAI_ADMIN_API_KEY is not configured. A standard project API key is not sufficient for organization cost reporting." };
  try {
    const now = new Date();
    const monthStart = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), 1) / 1000;
    const end = Math.floor(now.getTime() / 1000);
    const params = new URLSearchParams({
      start_time: String(monthStart),
      end_time: String(end),
      bucket_width: "1d",
      limit: "180",
    });
    let total = 0;
    let page: string | null = null;
    let pages = 0;
    do {
      if (page) params.set("page", page);
      const response = await fetch("https://api.openai.com/v1/organization/costs?" + params.toString(), {
        headers: { Authorization: "Bearer " + key, "Content-Type": "application/json" },
        signal: AbortSignal.timeout(9000),
      });
      const data = await response.json().catch(() => ({}));
      if (!response.ok) {
        return { status: "provider_error", http_status: response.status, message: "OpenAI organization cost API could not return usage. Check Admin API key permissions." };
      }
      for (const bucket of data?.data || []) {
        for (const result of bucket?.results || []) {
          const value = Number(result?.amount?.value);
          if (Number.isFinite(value)) total += value;
        }
      }
      page = data?.has_more ? (data?.next_page || null) : null;
      pages += 1;
    } while (page && pages < 3);
    return { status: page ? "partial" : "connected", month_to_date_usd: Number(total.toFixed(6)), currency: "USD", source: "OpenAI organization costs API", truncated: !!page };
  } catch {
    return { status: "provider_error", message: "OpenAI cost request failed or timed out." };
  }
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (request.method !== "POST") return reply({ error: "POST required" }, 405);

  const authorization = request.headers.get("Authorization") || "";
  const jwt = authorization.replace(/^Bearer\s+/i, "").trim();
  if (!jwt) return reply({ error: "Admin sign-in required." }, 401);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  if (!supabaseUrl || !anonKey) return reply({ error: "Supabase function configuration is missing." }, 500);

  try {
    const client = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: "Bearer " + jwt } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: authData, error: authError } = await client.auth.getUser(jwt);
    if (authError || !authData?.user) return reply({ error: "Your sign-in session is invalid." }, 401);

    const { data: role, error: roleError } = await client
      .from("hearttalk_user_roles")
      .select("role")
      .eq("user_id", authData.user.id)
      .maybeSingle();
    if (roleError || role?.role !== "admin") return reply({ error: "Admin access required." }, 403);

    const { data: snapshot, error: snapshotError } = await client.rpc("hearttalk_admin_service_usage_snapshot");
    if (snapshotError) {
      console.error("Admin usage snapshot failed:", snapshotError.message);
      return reply({ error: "The service usage database snapshot could not be loaded." }, 500);
    }

    const [metered, openai] = await Promise.all([meterUsage(), openAiUsage()]);
    return reply({
      measured_at: snapshot?.measured_at || new Date().toISOString(),
      snapshot,
      external: { metered, openai },
    });
  } catch (error) {
    console.error("admin-service-usage error:", error instanceof Error ? error.name : "unknown");
    return reply({ error: "Could not load the provider usage snapshot." }, 500);
  }
});

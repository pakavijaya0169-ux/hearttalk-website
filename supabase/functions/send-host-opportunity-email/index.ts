// HeartTalk: send the one-time Female-only Host opportunity email.
// The database outbox row is created only by hearttalk_notify_host_opportunity()
// for an eligible adult female User with no Host application. This function
// re-checks eligibility, sends at most once, and never sends to Male Users.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, x-client-info, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" },
  });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);

  try {
    const jwt = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    const url = Deno.env.get("SUPABASE_URL");
    const anon = Deno.env.get("SUPABASE_ANON_KEY");
    const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!jwt) return reply({ error: "Please sign in first." }, 401);
    if (!url || !anon || !service) return reply({ error: "Email function is not configured." }, 503);

    const authClient = createClient(url, anon, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: auth, error: authError } = await authClient.auth.getUser(jwt);
    if (authError || !auth.user) return reply({ error: "Your session expired. Please sign in again." }, 401);

    const admin = createClient(url, service, { auth: { persistSession: false, autoRefreshToken: false } });

    const { data: profile } = await admin
      .from("profiles")
      .select("gender,age,account_status")
      .eq("id", auth.user.id)
      .maybeSingle();
    const eligible =
      String(profile?.gender || "").toLowerCase() === "female" &&
      Number(profile?.age || 0) >= 18 &&
      profile?.account_status === "active";
    if (!eligible) return reply({ status: "skipped", reason: "not_eligible_female_user" });

    const { data: application } = await admin
      .from("host_applications")
      .select("id")
      .eq("user_id", auth.user.id)
      .maybeSingle();
    if (application) return reply({ status: "skipped", reason: "already_applied" });

    const { data: queueRow, error: queueError } = await admin
      .from("hearttalk_host_opportunity_emails")
      .select("user_id,email,status,attempts")
      .eq("user_id", auth.user.id)
      .maybeSingle();
    if (queueError) return reply({ error: "Email queue lookup failed." }, 500);
    if (!queueRow) return reply({ status: "none", reason: "not_queued" });
    if (queueRow.status === "sent") return reply({ status: "already_sent" });

    const email = String(queueRow.email || auth.user.email || "").trim().toLowerCase();
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
      await admin.from("hearttalk_host_opportunity_emails")
        .update({ status: "skipped", last_error: "No email address on account" })
        .eq("user_id", auth.user.id);
      return reply({ status: "skipped", reason: "no_email" });
    }

    const resendKey = Deno.env.get("RESEND_API_KEY");
    if (!resendKey) {
      await admin.from("hearttalk_host_opportunity_emails")
        .update({ attempts: Number(queueRow.attempts || 0) + 1, last_error: "RESEND_API_KEY not configured" })
        .eq("user_id", auth.user.id);
      return reply({ status: "queued", reason: "email_provider_not_configured" });
    }

    const from = Deno.env.get("HOST_OPPORTUNITY_FROM_EMAIL") || "HeartTalk <onboarding@resend.dev>";
    const pageUrl = Deno.env.get("HEARTTALK_WEB_URL") || "https://pakavijaya0169-ux.github.io/hearttalk-website/";
    const subject = "HeartTalk: Apply as Host & Earn (optional)";
    const html = `
      <div style="font-family:Arial,sans-serif;line-height:1.6;color:#221a26">
        <h2 style="color:#c2187a">HeartTalk Host opportunity</h2>
        <p>Hi,</p>
        <p>Your HeartTalk account is ready to use as a normal User. You can keep using the app without applying as a Host.</p>
        <p>If you want to earn as a Host, open HeartTalk and tap <b>Apply as Host</b>. You will record one 3-second live selfie and submit your application. After admin approval, Host earnings become active.</p>
        <p>KYC is not needed now. KYC is asked only when you request your first withdrawal as an approved Host.</p>
        <p><a href="${pageUrl}" style="display:inline-block;background:#e62f83;color:#fff;padding:10px 18px;border-radius:8px;text-decoration:none">Open HeartTalk</a></p>
        <p style="color:#888;font-size:12px">You received this email because you have an eligible HeartTalk account. This is a one-time optional Host opportunity notice.</p>
      </div>`;

    const response = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { "Authorization": `Bearer ${resendKey}`, "Content-Type": "application/json" },
      body: JSON.stringify({ from, to: [email], subject, html }),
    });

    if (!response.ok) {
      const errorText = (await response.text()).slice(0, 300);
      await admin.from("hearttalk_host_opportunity_emails")
        .update({ status: "failed", attempts: Number(queueRow.attempts || 0) + 1, last_error: errorText })
        .eq("user_id", auth.user.id);
      return reply({ status: "failed", reason: "email_provider_rejected" }, 502);
    }

    await admin.from("hearttalk_host_opportunity_emails")
      .update({ status: "sent", attempts: Number(queueRow.attempts || 0) + 1, last_error: null, sent_at: new Date().toISOString() })
      .eq("user_id", auth.user.id);
    return reply({ status: "sent" });
  } catch (error) {
    console.error("Host opportunity email error:", error);
    return reply({ error: "Could not send Host opportunity email." }, 500);
  }
});

// HeartTalk host payouts are manual one-time UPI QR only.
// Cashfree Payment Gateway coin recharges are separate and remain enabled.
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, x-client-info, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS"
};
const reply = (body: unknown, status = 410) => new Response(JSON.stringify(body), {
  status,
  headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" }
});

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);
  if (!(req.headers.get("Authorization") || "").startsWith("Bearer ")) {
    return reply({ error: "Authentication required" }, 401);
  }
  return reply({
    error: "Automatic Cashfree Host payouts are disabled. Use the approved one-time Manual UPI QR withdrawal workflow.",
    payout_method: "manual_upi_qr"
  }, 410);
});
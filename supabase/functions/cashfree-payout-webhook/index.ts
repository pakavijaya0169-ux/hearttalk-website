// Cashfree Host payout webhook processing is disabled by HeartTalk policy.
// Cashfree Payment Gateway coin-recharge webhooks are handled separately.
const reply = (body: unknown, status = 410) => new Response(JSON.stringify(body), {
  status,
  headers: { "Content-Type": "application/json", "Cache-Control": "no-store" }
});
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok");
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);
  return reply({
    error: "Cashfree Host Payouts webhook processing is disabled. Host withdrawals use Manual UPI only.",
    payout_method: "manual_upi_qr"
  }, 410);
});

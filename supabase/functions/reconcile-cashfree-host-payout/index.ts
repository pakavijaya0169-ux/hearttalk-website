// HeartTalk Host payouts are Manual UPI QR only.
// Cashfree Payouts reconciliation is permanently disabled.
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
  return reply({
    error: "Cashfree Host Payouts are disabled. Host withdrawals use the approved Manual UPI QR workflow only.",
    payout_method: "manual_upi_qr"
  }, 410);
});

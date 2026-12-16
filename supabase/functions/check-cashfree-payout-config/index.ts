// Cashfree Payouts credential checks are disabled because HeartTalk does not use Cashfree Host payouts.
// Cashfree Payment Gateway coin recharge is a separate integration and remains enabled.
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
    error: "Cashfree Payouts are disabled. HeartTalk Host withdrawals use Manual UPI only.",
    payout_method: "manual_upi_qr"
  }, 410);
});

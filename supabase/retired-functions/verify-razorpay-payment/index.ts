// Retired: HeartTalk no longer verifies Razorpay coin purchases.
Deno.serve(async () => new Response(JSON.stringify({
  error: "Razorpay coin recharge is retired. No coins were credited."
}), { status: 410, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } }));

// Retired: HeartTalk no longer creates Razorpay orders.
Deno.serve(async () => new Response(JSON.stringify({
  error: "Razorpay coin recharge is retired. Use the supported recharge option."
}), { status: 410, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } }));

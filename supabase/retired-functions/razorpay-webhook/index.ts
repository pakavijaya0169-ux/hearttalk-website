// Retired webhook. Return 200 so an old Razorpay endpoint cannot retry indefinitely.
Deno.serve(async () => new Response(JSON.stringify({
  status: "ignored",
  reason: "Razorpay integration retired; no wallet credit performed."
}), { status: 200, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } }));

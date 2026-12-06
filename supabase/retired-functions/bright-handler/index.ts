// Retired duplicate of the old Razorpay order-creation endpoint.
Deno.serve(async () => new Response(JSON.stringify({
  error: "This legacy payment endpoint is retired."
}), { status: 410, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } }));

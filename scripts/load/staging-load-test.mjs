#!/usr/bin/env node
// Staging-only load test helper for HeartTalk.
// Default is a dry run. It refuses the production Supabase project and production site.
const PRODUCTION_HOSTS = ["dognojmymhlaewrjqswz.supabase.co", "pakavijaya0169-ux.github.io"];
const args = Object.fromEntries(process.argv.slice(2).map((a, i, all) => a.startsWith("--") ? [a.slice(2), all[i + 1] && !all[i + 1].startsWith("--") ? all[i + 1] : "true"] : null).filter(Boolean));
const scenario = args.scenario || "dry-run";
const concurrency = Math.max(1, Number(args.concurrency || 10));
const durationSec = Math.max(1, Number(args.duration || 10));
const url = process.env.STAGING_SUPABASE_URL || "";
const anonKey = process.env.STAGING_SUPABASE_ANON_KEY || "";
const confirm = process.env.STAGING_CONFIRM || "";

function isProduction(target) {
  try {
    const host = new URL(target).hostname.toLowerCase();
    return PRODUCTION_HOSTS.some((h) => host === h || host.endsWith("." + h));
  } catch { return true; }
}

if (scenario === "dry-run" || !url) {
  console.log(JSON.stringify({
    mode: "dry-run",
    message: "No request sent. Set STAGING_SUPABASE_URL, STAGING_SUPABASE_ANON_KEY and STAGING_CONFIRM=staging-only.",
    productionHostsBlocked: PRODUCTION_HOSTS,
    scenarios: ["read", "auth", "chat", "wallet", "call", "withdrawal"],
    requested: { scenario, concurrency, durationSec },
  }, null, 2));
  process.exit(0);
}
if (isProduction(url)) { console.error("Refusing to run: target looks like production."); process.exit(2); }
if (confirm !== "staging-only") { console.error("Refusing to run: set STAGING_CONFIRM=staging-only."); process.exit(2); }
if (!anonKey) { console.error("Missing STAGING_SUPABASE_ANON_KEY."); process.exit(2); }

const paths = {
  read: ["/rest/v1/coin_packages?select=package_code,coins,amount_paise&active=eq.true"],
  auth: ["/auth/v1/settings"],
  chat: ["/rest/v1/messages?select=id&limit=1"],
  wallet: ["/rest/v1/wallet_ledger?select=id&limit=1"],
  call: ["/rest/v1/call_sessions?select=id&limit=1"],
  withdrawal: ["/rest/v1/hearttalk_host_payout_requests?select=id&limit=1"],
};
if (!paths[scenario]) { console.error("Unknown scenario:", scenario, "Use one of:", Object.keys(paths).join(", ")); process.exit(2); }

const deadline = Date.now() + durationSec * 1000;
let sent = 0, ok = 0, failed = 0;
const latencies = [];
async function worker() {
  while (Date.now() < deadline) {
    const start = performance.now();
    try {
      const res = await fetch(url.replace(/\/$/, "") + paths[scenario][0], {
        headers: { apikey: anonKey, Authorization: "Bearer " + anonKey },
      });
      latencies.push(performance.now() - start);
      sent++; if (res.ok || res.status === 401 || res.status === 403) ok++; else failed++;
    } catch { sent++; failed++; }
  }
}
await Promise.all(Array.from({ length: concurrency }, worker));
latencies.sort((a, b) => a - b);
const pct = (p) => latencies.length ? Number(latencies[Math.min(latencies.length - 1, Math.floor(latencies.length * p))].toFixed(1)) : null;
console.log(JSON.stringify({ mode: "staging", scenario, concurrency, durationSec, sent, ok, failed, p50_ms: pct(0.5), p95_ms: pct(0.95) }, null, 2));

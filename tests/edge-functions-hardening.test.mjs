import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const read = (path) => readFileSync(new URL("../" + path, import.meta.url), "utf8");

test("Browser-facing Edge Functions do not use wildcard CORS", () => {
  const functions = [
    "admin-service-usage",
    "check-firebase-push-config",
    "generate-hearttalk-banner",
    "get-turn-credentials",
    "livekit-token",
    "moderate-voice-message",
    "register-hearttalk-push-token",
    "send-hearttalk-call-push",
    "send-hearttalk-push",
  ];
  for (const name of functions) {
    const source = read(`supabase/functions/${name}/index.ts`);
    assert.match(source, /Access-Control-Allow-Origin"?\s*:\s*"https:\/\/pakavijaya0169-ux\.github\.io"/, `${name} must allow only the HeartTalk origin`);
    assert.doesNotMatch(source, /Access-Control-Allow-Origin"?\s*:\s*"\*"/, `${name} must not use wildcard CORS`);
  }
});

test("LiveKit token accepts only a full UUID room ID", () => {
  const source = read("supabase/functions/livekit-token/index.ts");
  assert.match(source, /\[0-9a-f\]\{8\}-\[0-9a-f\]\{4\}-\[0-9a-f\]\{4\}-\[0-9a-f\]\{4\}-\[0-9a-f\]\{12\}/i);
  assert.doesNotMatch(source, /\[0-9a-f\]\{8\}-\[0-9a-f-\]\{27,\}/);
});

test("TURN credentials return 503 when configuration is missing", () => {
  const source = read("supabase/functions/get-turn-credentials/index.ts");
  assert.match(source, /if \(!supabaseUrl \|\| !anonKey \|\| !meteredKey\)/);
  assert.match(source, /status: 503/);
});

test("Banner generator hides provider error detail and caps image size", () => {
  const source = read("supabase/functions/generate-hearttalk-banner/index.ts");
  assert.doesNotMatch(source, /const detail = result\?\.error\?\.message/);
  assert.match(source, /binary\.length > 20 \* 1024 \* 1024/);
  assert.match(source, /"Cache-Control": "no-store"/);
});

test("Push token registration validates FCM token characters", () => {
  const source = read("supabase/functions/register-hearttalk-push-token/index.ts");
  assert.match(source, /\^\[A-Za-z0-9:_-\]\{20,4096\}\$/);
});

test("Call push fan-out is capped and voice moderation has a per-user throttle", () => {
  const callPush = read("supabase/functions/send-hearttalk-call-push/index.ts");
  assert.match(callPush, /\.eq\("enabled",true\)\.limit\(20\)/);
  const voice = read("supabase/functions/moderate-voice-message/index.ts");
  assert.match(voice, /function allowVoiceRequest\(userId: string\)/);
  assert.match(voice, /Too many voice safety checks/);
  assert.match(voice, /status: 429|, 429\)/);
});

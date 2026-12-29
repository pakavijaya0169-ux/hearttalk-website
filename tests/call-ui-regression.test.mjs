import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const root = new URL("../", import.meta.url);
const read = (path) => readFileSync(new URL(path, root), "utf8");
const html = read("index.html");

test("Calls landing screen keeps selection and call entry points", () => {
  assert.match(html, /class="ht-call-hero"/);
  assert.match(html, /id="callSelectedCard"/);
  assert.match(html, /id="callSelectedName"/);
  assert.match(html, /id="callSelectedAvatar"/);
  assert.match(html, /id="callTargetLabel"/);
  assert.match(html, /id="callStatus"/);
  assert.match(html, /onclick="startOutgoingCall\('voice'\)"/);
  assert.match(html, /onclick="startOutgoingCall\('video'\)"/);
  assert.match(html, /onclick="showView\('discover'\)"/);
  assert.match(html, /onclick="enableCallAlerts\(\)"/);
  assert.match(html, /onclick="showView\('recents'\)"/);
  assert.match(html, /function renderCallLandingTarget\(\)/);
  assert.match(html, /if\(name==="calls"\)renderCallLandingTarget\(\)/);
  assert.match(html, /Pick a member from Discover to start\./);
  assert.doesNotMatch(html, /class="call-start-card"/);
  assert.doesNotMatch(html, /class="call-video-card"/);
});

test("Voice and video overlays keep every native and control hook", () => {
  for (const id of [
    "activeAudioCall",
    "audioCallAvatar",
    "audioCallName",
    "audioCallStatus",
    "audioCallTimer",
    "audioMuteBtn",
    "audioSpeakerBtn",
    "activeVideoCall",
    "remoteCallVideoFull",
    "localCallVideoFull",
    "videoCallName",
    "videoCallStatus",
    "videoCallTimer",
    "videoMuteBtn",
    "videoCameraBtn",
  ]) {
    assert.match(html, new RegExp(`id="${id}"`), `missing #${id}`);
  }
  assert.match(html, /class="active-call-overlay active-call-audio"/);
  assert.match(html, /class="active-call-overlay active-call-video"/);
  assert.match(html, /class="active-call-top active-video-top"/);
  assert.match(html, /class="active-video-stage"/);
  assert.match(html, /class="active-video-controls"/);
  assert.match(html, /class="active-video-self"/);
  assert.match(html, /id="activeAudioCall"[\s\S]{0,2500}onclick="endCurrentCall\(\)"/);
  assert.match(html, /id="activeVideoCall"[\s\S]{0,2500}onclick="endCurrentCall\(\)"/);
  assert.match(html, /if\(a\)a\.classList\.toggle\("show",audio\);if\(v\)v\.classList\.toggle\("show",!audio\)/);
});

test("Call timers and control labels update safely for voice and video", () => {
  assert.match(html, /function setCallControlLabel\(id,icon,label\)/);
  assert.match(html, /\["audioCallTimer","videoCallTimer"\]\.forEach/);
  assert.match(html, /function toggleCallMute\(\)\{if\(!localCallStream\)return;callMuted=!callMuted;localCallStream\.getAudioTracks\(\)\.forEach\(t=>t\.enabled=!callMuted\)/);
  assert.match(html, /function toggleAudioSpeaker\(\)\{audioSpeakerOn=!audioSpeakerOn;setCallControlLabel\("audioSpeakerBtn"/);
  assert.match(html, /function toggleCallCamera\(\)\{if\(!localCallStream\)return;cameraDisabled=!cameraDisabled;localCallStream\.getVideoTracks\(\)\.forEach\(t=>t\.enabled=!cameraDisabled\)/);
  assert.match(html, /data-call-icon/);
  assert.match(html, /data-call-label/);
});

test("Incoming call overlay switches voice and video classes and clears them", () => {
  for (const id of ["incomingCallPanel", "incomingCallerName", "incomingCallText", "incomingCallType", "incomingCallAvatar"]) {
    assert.match(html, new RegExp(`id="${id}"`), `missing #${id}`);
  }
  assert.match(html, /onclick="acceptIncomingCall\(\)"/);
  assert.match(html, /onclick="rejectIncomingCall\(\)"/);
  assert.match(html, /incomingPanel\.classList\.toggle\("video",incomingVideo\);incomingPanel\.classList\.toggle\("voice",!incomingVideo\)/);
  assert.match(html, /document\.getElementById\("incomingCallPanel"\)\.classList\.remove\("show","voice","video"\)/);
  assert.match(html, /incomingBadge\.textContent=incomingVideo\?"Video call":"Voice call"/);
});

test("Calling UI keeps PiP hooks and does not change call, billing or LiveKit rules", () => {
  const java = read("android-app/app/src/main/java/com/hearttalk/app/MainActivity.java");
  assert.match(java, /#activeVideoCall \.active-call-top,#activeVideoCall \.active-video-controls\{display:none!important;\}/);
  assert.match(java, /#activeVideoCall \.active-video-stage\{/);
  assert.match(java, /#activeVideoCall #remoteCallVideoFull\{/);
  assert.match(java, /#activeVideoCall #localCallVideoFull\{/);

  assert.match(html, /function startOutgoingCall\(type\)/);
  assert.match(html, /hearttalk_start_call/);
  assert.match(html, /hearttalk_accept_call/);
  assert.match(html, /hearttalk_end_call/);
  assert.match(html, /hearttalk_touch_call/);
  assert.match(html, /hearttalk_enforce_call_reservation/);
  assert.match(html, /callRingDeadline=Date\.now\(\)\+60000/);
  assert.match(html, /No answer after 60 seconds\./);
  assert.match(html, /function enableCallAlerts\(\)/);
  assert.match(html, /function startRingtone\(\)/);

  const billing = read("supabase/migrations/202611280004_call_completed_minute_billing_and_refunds.sql");
  assert.match(billing, /v_completed_minutes:=floor\(v_seconds\/60\.0\)::integer/);
});

test("Service worker cache key includes the calls UI refresh", () => {
  const worker = read("sw.js");
  assert.match(worker, /const CACHE_NAME = "hearttalk-v18" \+ "-host-onboarding"/);
});

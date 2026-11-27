import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const source = await readFile(new URL("../../assets/magical_conch/assets/audio-focus.js", import.meta.url), "utf8");
const bundle = await readFile(new URL("../../assets/magical_conch/assets/index-BkleJ9Zq.js", import.meta.url), "utf8");

function events() {
  const listeners = new Map();
  return { addEventListener(type, listener) { listeners.set(type, [...(listeners.get(type) ?? []), listener]); }, dispatch(type, event = {}) { for (const listener of listeners.get(type) ?? []) listener(event); } };
}
class FakeAudio {
  static instances = [];
  constructor(src) { this.src = src; this.currentTime = 0; this.muted = false; this.volume = 1; this.pauseCalls = 0; this.playCalls = 0; this.preload = ""; this._events = events(); this._deferred = []; FakeAudio.instances.push(this); }
  addEventListener(...args) { this._events.addEventListener(...args); }
  dispatch(...args) { this._events.dispatch(...args); }
  load() { this.loaded = true; }
  play() { this.playCalls += 1; let resolve; const result = new Promise((done) => { resolve = done; }); this._deferred.push(resolve); return result; }
  resolvePlay(index = 0) { this._deferred[index](); }
  pause() { this.pauseCalls += 1; }
}

const document = { ...events(), hidden: false };
const window = { ...events(), document };
vm.runInNewContext(source, { window, document, Audio: FakeAudio, Promise });

const audio = window.__memeConchAudio;
const willow = window.__memeConchWillow;
const player = FakeAudio.instances[0];
assert.equal(FakeAudio.instances.length, 1, "local jingle preloads once at startup");
assert.equal(player.src, "/assets/audio/willow-jingle.wav");
assert.equal(player.preload, "auto");
assert.equal(player.loaded, true);
assert.equal(willow.debugState().source, "local");
player.dispatch("canplay");
assert.equal(willow.debugState().ready, true);

audio.setStopHandler(() => willow.stop());
audio.setForeground(false);
willow.play();
audio.setForeground(false);
assert.equal(willow.debugState().pending, true, "entry requested before foreground stays queued");
audio.setForeground(true);
assert.equal(player.playCalls, 1);
player.dispatch("playing");
player.currentTime = 1.25;
player.dispatch("timeupdate");
const playing = willow.debugState();
assert.equal(JSON.stringify({ ...playing, playLatencyMs: typeof playing.playLatencyMs }), JSON.stringify({ canPlay: true, currentTime: 1.25, isMuted: false, pending: false, playerState: "playing", playLatencyMs: "number", ready: true, source: "local", status: "playing", volume: 1 }));

willow.play();
assert.equal(player.currentTime, 0, "re-entry rewinds the same local track");
assert.equal(player.playCalls, 2);
audio.setForeground(false);
player.resolvePlay(1);
await Promise.resolve();
assert.equal(willow.debugState().playerState, "stopped", "a cancelled async start cannot resume playback");
assert.ok(player.pauseCalls >= 1);

audio.setForeground(true);
willow.play();
const pausesBeforeStaleStart = player.pauseCalls;
player.resolvePlay(1);
await Promise.resolve();
assert.equal(player.pauseCalls, pausesBeforeStaleStart, "a stale start cannot pause a newer playback request");
player.dispatch("playing");
assert.equal(willow.debugState().playerState, "playing");

audio.setForeground(false);
willow.play();
window.dispatch("pagehide");
assert.equal(willow.debugState().pending, false, "navigation cancels queued playback");

const open = bundle.slice(bundle.indexOf("open(){"), bundle.indexOf("}dispose(){", bundle.indexOf("open(){")));
assert.doesNotMatch(open, /isSpent\(\)/, "entry playback does not consult daily quota");
assert.match(bundle, /playCarol\(\)\{this\.muted\|\|window\.__memeConchWillow\?\.play\(\)\}/, "mute still suppresses entry playback");
assert.doesNotMatch(source, /youtube\.com|iframe|https?:\/\//i, "local playback has no remote player or network URL");
console.log("willow local entry audio checks passed");

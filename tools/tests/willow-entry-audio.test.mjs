import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import vm from "node:vm";

const source = await readFile(new URL("../../assets/magical_conch/assets/audio-focus.js", import.meta.url), "utf8");
const bundle = await readFile(new URL("../../assets/magical_conch/assets/index-BkleJ9Zq.js", import.meta.url), "utf8");

function events() {
  const listeners = new Map();
  return { addEventListener(type, listener) { listeners.set(type, [...(listeners.get(type) ?? []), listener]); }, dispatch(type, event = {}) { for (const listener of listeners.get(type) ?? []) listener(event); } };
}
function element() {
  const frame = { ...events(), contentWindow: { postMessage() {} }, src: "" };
  const button = events();
  const link = events();
  return { ...events(), hidden: false, remove() {}, set innerHTML(_) {}, querySelector(selector) { return selector === "iframe" ? frame : selector === "button" ? button : link; } };
}
const document = { ...events(), hidden: false, body: { append() {} }, createElement: element };
const window = { ...events(), document };
vm.runInNewContext(source, { window, document, JSON });

const audio = window.__memeConchAudio;
const willow = window.__memeConchWillow;
audio.setStopHandler(() => willow.stop());
audio.setForeground(false);
willow.play();
audio.setForeground(false);
assert.equal(willow.debugState().pending, true, "queued entry jingle survives focus race");
audio.setForeground(true);
assert.equal(willow.debugState().pending, false);
assert.match(willow.frame.src, /f5v2xcBNNic/);
assert.match(willow.frame.src, /autoplay=1/);
assert.match(willow.frame.src, /enablejsapi=1/);

window.dispatch("message", { origin: "https://www.youtube.com", source: willow.frame.contentWindow, data: JSON.stringify({ event: "infoDelivery", info: { currentTime: 1.25, muted: false, playerState: 1, volume: 100 } }) });
assert.equal(JSON.stringify(willow.debugState()), JSON.stringify({ canPlay: true, currentTime: 1.25, isMuted: false, pending: false, playerState: "playing", status: "playing", volume: 100 }));
audio.setForeground(false);
assert.equal(willow.frame, null, "playing jingle stops in background");
audio.setForeground(false);
willow.play();
window.dispatch("pagehide");
assert.equal(willow.debugState().pending, false, "navigation cancels a queued entry jingle");

const open = bundle.slice(bundle.indexOf("open(){"), bundle.indexOf("}dispose(){", bundle.indexOf("open(){")));
assert.doesNotMatch(open, /isSpent\(\)/, "entry music does not consult daily quota");
assert.match(bundle, /playCarol\(\)\{this\.muted\|\|window\.__memeConchWillow\?\.play\(\)\}/, "mute still prevents entry playback");
console.log("willow entry audio checks passed");

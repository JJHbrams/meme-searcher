import assert from "node:assert/strict";
import { test } from "node:test";
import { attachWillowGrips, bendWillow } from "../../assets/magical_conch/assets/willow-gestures.js";

function setup() {
  globalThis.window = new EventTarget();
  globalThis.document = new EventTarget();
  const handle = new EventTarget();
  const captured = new Set();
  handle.setPointerCapture = (id) => captured.add(id);
  handle.hasPointerCapture = (id) => captured.has(id);
  handle.releasePointerCapture = (id) => captured.delete(id);
  handle.querySelector = () => ({ getBoundingClientRect: () => ({ left: 0, width: 300 }) });
  const view = { w: { length: 520 }, el: { classList: { toggle() {} } } };
  let travel = 0;
  const breaks = [];
  const detach = attachWillowGrips(handle, {
    grab: () => { travel = 0; return true; },
    move: (_, dy, grip) => { travel = bendWillow(view, dy, 1, 150, grip); },
    release: () => { if (travel >= 40) breaks.push(view.pose); },
    cancel: () => { travel = 0; },
  });
  function pointer(type, id, x, y, device = "touch") {
    const event = Object.assign(new Event(type, { cancelable: true }), {
      pointerId: id, pointerType: device, button: 0, clientX: x, clientY: y,
    });
    handle.dispatchEvent(event);
  }
  return { pointer, breaks, view, detach };
}

test("center follows mouse and touch in both directions", () => {
  for (const device of ["touch", "mouse"]) {
    for (const dy of [-55, 55]) {
      const { pointer, breaks, detach } = setup();
      pointer("pointerdown", 1, 150, 100, device);
      pointer("pointerup", 1, 150, 100 + dy, device);
      assert.equal(breaks.length, 1);
      assert.equal(breaks[0].sag, dy);
      assert.equal(Math.sign(breaks[0].theta), Math.sign(dy));
      detach();
    }
  }
});

test("opposite ends must both move down and release a single wish", () => {
  for (const [secondX, leftDy, rightDy, expected] of [
    [280, 60, 50, 1], [280, 60, 12, 0], [280, -50, -50, 0], [50, 60, 60, 0],
  ]) {
    const { pointer, breaks, detach } = setup();
    pointer("pointerdown", 1, 20, 100);
    pointer("pointerdown", 2, secondX, 100);
    pointer("pointermove", 2, secondX, 100 + rightDy);
    pointer("pointerup", 1, 20, 100 + leftDy);
    pointer("pointerup", 2, secondX, 100 + rightDy);
    assert.equal(breaks.length, expected);
    if (expected) {
      assert.ok(breaks[0].theta < 0);
      assert.equal(breaks[0].sag, 0);
    }
    detach();
  }
});

test("waiting, cancelled and short gestures leave the next attempt usable", () => {
  const { pointer, breaks, detach } = setup();
  pointer("pointerdown", 1, 20, 100);
  pointer("pointermove", 1, 20, 155);
  pointer("pointerdown", 2, 280, 100);
  pointer("pointerup", 2, 280, 155);
  pointer("pointerup", 1, 20, 155);
  pointer("pointerdown", 3, 150, 100);
  pointer("pointermove", 3, 150, 20);
  pointer("pointercancel", 3, 150, 20);
  pointer("pointerup", 3, 150, 20);
  pointer("pointerdown", 4, 150, 100);
  pointer("pointerup", 4, 150, 110);
  assert.equal(breaks.length, 0);
  pointer("pointerdown", 5, 150, 100);
  pointer("pointerup", 5, 150, 40);
  assert.equal(breaks.length, 1);
  detach();
});

// Willow has two distinct grips. The conch cord keeps its own pointer handler.
export function attachWillowGrips(handle, actions) {
  const hit = handle.querySelector(".ring-hit");
  const fingers = new Map();
  let grip = null;
  const listeners = new AbortController();
  const listen = (target, name, fn) =>
    target.addEventListener(name, fn, { signal: listeners.signal, passive: false });

  function finish(commit) {
    const active = grip;
    const ids = [...fingers.keys()];
    grip = null;
    fingers.clear();
    for (const id of ids) {
      if (handle.hasPointerCapture(id)) handle.releasePointerCapture(id);
    }
    if (active) {
      if (commit) actions.release();
      else actions.cancel();
    }
  }

  function press(event) {
    if (grip || event.button !== 0 || fingers.has(event.pointerId)) return;
    const bounds = hit.getBoundingClientRect();
    if (!bounds.width) return;
    const x = (event.clientX - bounds.left) / bounds.width;
    const side = x < 1 / 3 ? "left" : x > 2 / 3 ? "right" : "center";
    const [first] = fingers.values();
    if (side !== "center" && event.pointerType !== "touch") return;
    if (first && (side === "center" || side === first.side)) return;
    event.preventDefault();
    try {
      handle.setPointerCapture(event.pointerId);
    } catch {
      // The OS can cancel a touch as the app loses focus.
      finish(false);
      return;
    }
    fingers.set(event.pointerId, { side, startY: event.clientY, y: event.clientY });
    if (side !== "center" && !first) return;
    if (!actions.grab()) {
      finish(false);
      return;
    }
    grip = side === "center" ? "center" : "ends";
    // Travel before the second finger arrives does not count toward a break.
    if (first) first.startY = first.y;
  }

  function move(event) {
    const finger = fingers.get(event.pointerId);
    if (!finger) return;
    event.preventDefault();
    finger.y = event.clientY;
    if (!grip) return;
    const [first, second] = fingers.values();
    const dy = first.y - first.startY;
    const travel = grip === "ends" ? Math.max(0, Math.min(dy, second.y - second.startY)) : dy;
    actions.move(0, travel, grip);
  }

  listen(handle, "pointerdown", press);
  listen(handle, "pointermove", move);
  listen(handle, "pointerup", (event) => {
    if (!fingers.has(event.pointerId)) return;
    move(event);
    finish(true);
  });
  const abortPointer = (event) => {
    if (fingers.has(event.pointerId)) finish(false);
  };
  listen(handle, "pointercancel", abortPointer);
  listen(handle, "lostpointercapture", abortPointer);
  listen(window, "blur", () => finish(false));
  listen(window, "pagehide", () => finish(false));
  listen(document, "visibilitychange", () => { if (document.hidden) finish(false); });
  listen(handle, "keydown", (event) => {
    if (event.key !== "Enter" && event.key !== " ") return;
    event.preventDefault();
    if (!event.repeat && !fingers.size) actions.keyPull();
  });
  return () => {
    listeners.abort();
    finish(false);
  };
}

export function bendWillow(view, dy, scale, maxPullPx, grip = "center") {
  if (view.spent) return 0;
  const ends = grip === "ends";
  const distance = ends ? Math.max(0, dy) : Math.abs(dy);
  const half = view.w.length / 2;
  // Bend around the middle for an end grip, around the two ends for a center grip.
  const displacement = Math.min(distance / scale, half / 2);
  const direction = ends ? -1 : Math.sign(dy);
  const theta = direction * Math.asin(displacement / half) * 180 / Math.PI;
  view.anim = null;
  view.pose = { theta, sag: ends ? 0 : direction * displacement, apart: 0, drop: 0 };
  view.el.classList.toggle("is-stressed", distance / maxPullPx > 0.2);
  return distance;
}

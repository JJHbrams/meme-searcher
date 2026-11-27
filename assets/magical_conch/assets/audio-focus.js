(() => {
  let foreground = false;
  let pageOpen = true;
  let stop = () => {};
  let willowJingle;

  const audio = {
    get canPlay() {
      return foreground && pageOpen && !document.hidden;
    },
    setForeground(value) {
      foreground = value === true;
      stopIfBackground();
      if (foreground && willowJingle?.pending) willowJingle.play();
    },
    setStopHandler(handler) {
      stop = handler;
      stopIfBackground();
    },
  };

  function stopIfBackground(cancelPending = false) {
    if (!audio.canPlay) {
      if (!cancelPending && willowJingle?.pending) return;
      stop();
    }
  }

  document.addEventListener("visibilitychange", () => {
    stopIfBackground();
    if (audio.canPlay && willowJingle?.pending) willowJingle.play();
  });
  window.addEventListener("pagehide", () => {
    pageOpen = false;
    stopIfBackground(true);
  });
  window.addEventListener("pageshow", () => {
    pageOpen = true;
  });
  window.__memeConchAudio = audio;

  // Load the selected YouTube video when Willow opens. The Conch view does
  // not contact the player until then.
  willowJingle = {
    panel: null,
    frame: null,
    pending: false,
    playerState: "idle",
    currentTime: 0,
    isMuted: null,
    volume: null,
    status: "idle",
    play() {
      this.pending = true;
      if (!audio.canPlay) return;
      this.pending = false;
      this.ensure();
      this.panel.hidden = false;
      if (!this.frame.src) {
        this.frame.src =
          "https://www.youtube.com/embed/f5v2xcBNNic?autoplay=1&playsinline=1&rel=0&enablejsapi=1&origin=https%3A%2F%2Fconch.example";
      }
    },
    stop() {
      this.pending = false;
      this.playerState = "stopped";
      this.currentTime = 0;
      this.isMuted = null;
      this.volume = null;
      this.status = "stopped";
      // Remove the document so playback stops even if navigation is blocked.
      this.panel?.remove();
      this.panel = null;
      this.frame = null;
    },
    ensure() {
      if (this.frame) return;
      const panel = document.createElement("section");
      panel.className = "willow-jingle";
      panel.hidden = true;
      panel.innerHTML = [
        '<div class="willow-jingle-heading"><p>♪ One Wish Willow Jingle</p><button type="button" aria-label="윌로우 음악 닫기">닫기</button></div>',
        '<iframe title="One Wish Willow Jingle (official YouTube player)" allow="autoplay; encrypted-media; picture-in-picture" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe>',
        '<a href="https://www.youtube.com/watch?v=f5v2xcBNNic">YouTube에서 열기</a>',
      ].join("");
      document.body.append(panel);
      this.panel = panel;
      this.frame = panel.querySelector("iframe");
      this.frame.id = "willow-jingle-player";
      this.frame.addEventListener("load", () => {
        this.frame.contentWindow?.postMessage(
          JSON.stringify({ event: "listening", id: this.frame.id, channel: "widget" }),
          "https://www.youtube.com",
        );
        this.frame.contentWindow?.postMessage(
          JSON.stringify({ event: "command", func: "addEventListener", args: ["onStateChange"] }),
          "https://www.youtube.com",
        );
      });
      panel.querySelector("button").addEventListener("click", () => this.stop());
      panel.querySelector("a").addEventListener("click", (event) => {
        const bridge = window.chrome?.webview;
        if (!bridge) return;
        event.preventDefault();
        bridge.postMessage({ type: "openWillowJingle" });
      });
    },
    debugState() {
      return { canPlay: audio.canPlay, currentTime: this.currentTime, isMuted: this.isMuted, pending: this.pending, playerState: this.playerState, status: this.status, volume: this.volume };
    },
  };
  window.addEventListener("message", (event) => {
    if (event.origin !== "https://www.youtube.com" || event.source !== willowJingle.frame?.contentWindow) return;
    let message;
    try { message = typeof event.data === "string" ? JSON.parse(event.data) : event.data; } catch (_) { return; }
    const info = message?.info;
    if (typeof info?.currentTime === "number") willowJingle.currentTime = info.currentTime;
    if (typeof info?.muted === "boolean") willowJingle.isMuted = info.muted;
    if (typeof info?.volume === "number") willowJingle.volume = info.volume;
    const state = message?.event === "onStateChange" ? info : info?.playerState;
    if (state === 1) willowJingle.playerState = "playing";
    else if (state === 2) willowJingle.playerState = "paused";
    else if (state === 0) willowJingle.playerState = "ended";
    else if (state === 3) willowJingle.playerState = "buffering";
    else if (state === 5) willowJingle.playerState = "cued";
    else if (message?.event === "onAutoplayBlocked") willowJingle.playerState = "autoplay-blocked";
    if (message?.event === "onReady") willowJingle.status = "ready";
    else if (message?.event === "onError") willowJingle.status = `error:${info}`;
    else willowJingle.status = willowJingle.playerState;
  });
  window.__memeConchWillow = willowJingle;
})();

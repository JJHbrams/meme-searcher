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

  willowJingle = {
    element: null,
    pending: false,
    playerState: "idle",
    currentTime: 0,
    isMuted: false,
    volume: 1,
    status: "preloading",
    source: "local",
    ready: false,
    playRequestedAt: null,
    playLatencyMs: null,
    generation: 0,
    activeGeneration: null,
    ensure() {
      if (this.element) return;
      const element = new Audio("/assets/audio/willow-jingle.wav");
      element.preload = "auto";
      element.addEventListener("canplay", () => {
        this.ready = true;
        if (this.playerState === "idle" || this.playerState === "stopped") {
          this.status = "ready";
        }
      });
      element.addEventListener("playing", () => {
        if (this.activeGeneration === this.generation) {
          this.playerState = "playing";
          this.status = "playing";
          if (this.playRequestedAt !== null) {
            this.playLatencyMs = Date.now() - this.playRequestedAt;
          }
        }
      });
      element.addEventListener("timeupdate", () => {
        if (this.activeGeneration === this.generation) {
          this.currentTime = element.currentTime;
        }
      });
      element.addEventListener("ended", () => {
        if (this.activeGeneration === this.generation) {
          this.activeGeneration = null;
          this.playerState = "ended";
          this.status = "ended";
        }
      });
      element.addEventListener("error", () => {
        if (
          this.activeGeneration === null ||
          this.activeGeneration === this.generation
        ) {
          this.activeGeneration = null;
          this.pending = false;
          this.playerState = "error";
          this.status = "error";
        }
      });
      this.element = element;
      element.load();
    },
    play() {
      this.pending = true;
      this.playRequestedAt = Date.now();
      this.playLatencyMs = null;
      this.ensure();
      if (!audio.canPlay) {
        this.status = "queued";
        return;
      }
      const generation = ++this.generation;
      this.pending = false;
      this.activeGeneration = generation;
      this.currentTime = 0;
      this.playerState = "starting";
      this.status = "starting";
      this.element.currentTime = 0;
      const started = this.element.play();
      Promise.resolve(started).then(
        () => {
          if (this.generation !== generation) return;
          if (!audio.canPlay) {
            this.element.pause();
          }
        },
        () => {
          if (this.generation === generation) {
            this.activeGeneration = null;
            this.playerState = "error";
            this.status = "play-rejected";
          }
        },
      );
    },
    stop() {
      this.generation += 1;
      this.activeGeneration = null;
      this.pending = false;
      if (this.element) {
        this.element.pause();
        this.element.currentTime = 0;
      }
      this.currentTime = 0;
      this.playerState = "stopped";
      this.status = "stopped";
    },
    debugState() {
      return {
        canPlay: audio.canPlay,
        currentTime: this.element?.currentTime ?? this.currentTime,
        isMuted: this.element?.muted ?? this.isMuted,
        pending: this.pending,
        playerState: this.playerState,
        playLatencyMs: this.playLatencyMs,
        ready: this.ready,
        source: this.source,
        status: this.status,
        volume: this.element?.volume ?? this.volume,
      };
    },
  };
  willowJingle.ensure();
  window.__memeConchWillow = willowJingle;
})();

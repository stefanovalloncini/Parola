const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");

const previewRest = 1.6;
const previewLoops = 3;

function formatClock(seconds: number): string {
  const whole = Math.max(0, Math.round(seconds));
  const mins = String(Math.floor(whole / 60)).padStart(2, "0");
  const secs = String(whole % 60).padStart(2, "0");
  return `${mins}:${secs}`;
}

/** Plays the app's demo clip and lights each word on its timestamp. */
export function watchKaraoke(root: HTMLElement): void {
  const audio = root.querySelector<HTMLAudioElement>("audio");
  const button = root.querySelector<HTMLButtonElement>("[data-play]");
  const clockEl = root.querySelector<HTMLElement>("[data-clock]");
  const progressEl = root.querySelector<HTMLElement>("[data-progress]");
  const words = [...root.querySelectorAll<HTMLElement>("[data-s]")].map((el) => ({
    el,
    start: Number(el.dataset.s),
    end: Number(el.dataset.e),
  }));
  const duration = Number(root.dataset.duration ?? 0);
  if (!audio || !button || words.length === 0) return;

  const totalLabel = formatClock(duration);
  let onScreen = false;
  let frame = 0;
  let previewStart = performance.now();
  let shown = "";

  const paint = (time: number, audible = false) => {
    const clamped = duration > 0 ? Math.min(Math.max(time, 0), duration) : 0;
    if (progressEl && duration > 0) {
      progressEl.style.transform = `scaleX(${(clamped / duration).toFixed(4)})`;
    }
    if (clockEl) {
      clockEl.textContent = audible
        ? `${formatClock(clamped)} / ${totalLabel}`
        : `00:00 – ${totalLabel}`;
    }
    const spoken = words.filter((word) => time >= word.end).length;
    const current = words.findIndex((word) => time >= word.start && time < word.end);
    const key = `${spoken}:${current}`;
    if (key === shown) return;
    shown = key;
    for (const word of words) {
      word.el.classList.toggle("is-spoken", time >= word.end);
      word.el.classList.toggle("is-current", time >= word.start && time < word.end);
    }
  };

  const tick = () => {
    frame = 0;
    const playing = !audio.paused && !audio.ended;
    if (playing) {
      paint(audio.currentTime, true);
    } else if (onScreen && !reduceMotion.matches) {
      const elapsed = (performance.now() - previewStart) / 1000;
      const loop = duration + previewRest;
      if (elapsed >= loop * previewLoops) {
        paint(duration);
        return;
      }
      paint(elapsed % loop);
    }
    if (playing || (onScreen && !reduceMotion.matches)) frame = requestAnimationFrame(tick);
  };

  const run = () => {
    if (!frame) frame = requestAnimationFrame(tick);
  };

  const setPlaying = (playing: boolean) => {
    root.toggleAttribute("data-audible", playing);
    const label = button.querySelector("[data-label]");
    if (label)
      label.textContent = (playing ? root.dataset.pauseLabel : root.dataset.playLabel) ?? "";
  };

  for (const word of words) {
    word.el.addEventListener("click", () => {
      audio.currentTime = word.start;
      paint(word.start, true);
      void audio.play();
    });
  }

  button.addEventListener("click", () => {
    if (audio.paused) {
      if (audio.ended || audio.currentTime >= duration) audio.currentTime = 0;
      void audio.play();
    } else {
      audio.pause();
    }
  });
  audio.addEventListener("play", () => {
    setPlaying(true);
    run();
  });
  audio.addEventListener("pause", () => {
    setPlaying(false);
    previewStart = performance.now() - audio.currentTime * 1000;
    run();
  });
  audio.addEventListener("ended", () => {
    setPlaying(false);
    paint(duration);
  });

  paint(reduceMotion.matches ? duration : 0);
  new IntersectionObserver(([entry]) => {
    onScreen = entry?.isIntersecting ?? false;
    if (onScreen) {
      previewStart = performance.now();
      run();
    } else if (!audio.paused) {
      audio.pause();
    }
  }).observe(root);
}

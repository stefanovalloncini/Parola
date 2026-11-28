const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");

const previewRest = 1.6;
const previewLoops = 3;

/** Plays the app's demo clip and lights each word on its timestamp. */
export function watchKaraoke(root: HTMLElement): void {
  const audio = root.querySelector<HTMLAudioElement>("audio");
  const button = root.querySelector<HTMLButtonElement>("[data-play]");
  const words = [...root.querySelectorAll<HTMLElement>("[data-s]")].map((el) => ({
    el,
    start: Number(el.dataset.s),
    end: Number(el.dataset.e),
  }));
  const duration = Number(root.dataset.duration ?? 0);
  if (!audio || !button || words.length === 0) return;

  let onScreen = false;
  let frame = 0;
  let previewStart = performance.now();

  let shown = "";

  const paint = (time: number) => {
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
      paint(audio.currentTime);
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

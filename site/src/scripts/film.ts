import type { Films } from "../data/films";

const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
const dark = window.matchMedia("(prefers-color-scheme: dark)");
const av1 = 'video/mp4; codecs="av01.0.12M.08"';

/** Plays the film over its still while it is on screen, in the page's appearance, until the reader pauses it. */
export function watchFilm(root: HTMLElement): void {
  const video = root.querySelector("video");
  const button = root.querySelector<HTMLButtonElement>("[data-toggle]");
  const label = root.querySelector<HTMLElement>("[data-label]");
  if (!video || !button || !label) return;
  const films = JSON.parse(video.dataset.films ?? "{}") as Films;
  let onScreen = false;
  let stopped = false;
  let loaded: string | undefined;

  const showState = () => {
    root.toggleAttribute("data-paused", video.paused);
    label.textContent = (video.paused ? root.dataset.play : root.dataset.pause) ?? "";
  };

  // Taken whole: Safari won't play and Chrome won't loop a file from a host that serves no byte ranges.
  const load = async () => {
    const film = films[dark.matches ? "dark" : "light"];
    const url = video.canPlayType(av1) === "probably" ? film.av1 : film.h264;
    if (loaded === url) return;
    loaded = url;
    const response = await fetch(url);
    if (!response.ok) throw new Error(`${url} answered ${response.status}`);
    const blob = URL.createObjectURL(await response.blob());
    if (loaded !== url) {
      URL.revokeObjectURL(blob);
      return;
    }
    video.src = blob;
    root.setAttribute("data-ready", "");
    showState();
  };

  const unload = () => {
    loaded = undefined;
    root.removeAttribute("data-filmed");
    URL.revokeObjectURL(video.src);
    video.removeAttribute("src");
    video.load();
  };

  const update = async () => {
    if (!onScreen || stopped || reduceMotion.matches) {
      video.pause();
      return;
    }
    try {
      await load();
      if (onScreen && !stopped) await video.play();
    } catch {
      if (!video.src) loaded = undefined;
    }
  };

  video.addEventListener("play", showState);
  video.addEventListener("pause", showState);
  video.addEventListener("playing", () => root.setAttribute("data-filmed", ""));
  button.addEventListener("click", () => {
    stopped = !video.paused;
    void update();
  });
  reduceMotion.addEventListener("change", () => void update());
  dark.addEventListener("change", () => {
    unload();
    void update();
  });
  const sound = root.querySelector("[data-sound]");
  if (sound) {
    new IntersectionObserver(([entry]) => {
      sound.toggleAttribute("data-seen", entry?.isIntersecting ?? false);
    }).observe(sound);
  }
  new IntersectionObserver(
    ([entry]) => {
      onScreen = entry?.isIntersecting ?? false;
      void update();
    },
    { threshold: 0.2 },
  ).observe(video);
}

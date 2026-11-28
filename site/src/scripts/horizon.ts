import { barGeometry } from "../data/horizon";

const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
const svgns = "http://www.w3.org/2000/svg";
const barsPerSecond = 5;
const { bar, pitch, height, center, near } = barGeometry;
const hidden = 72;

const lerp = (a: number, b: number, p: number) => a + (b - a) * p;

/** While the pointer is over a horizon the recording flows right to left under the nib, unheard bars coming out written. */
export function watchHorizon(horizon: HTMLElement): void {
  const svg = horizon.querySelector("svg");
  const nib = svg?.querySelector("path");
  if (!svg || !nib) return;
  const drawn = [...svg.querySelectorAll<SVGRectElement>("rect[data-s]")];
  const number = (rect: Element, name: string) => Number(rect.getAttribute(name));
  const side = (left: boolean) =>
    drawn
      .filter((rect) => number(rect, "x") < center === left)
      .sort((a, b) => Number(a.dataset.s) - Number(b.dataset.s));
  const left = side(true);
  const right = side(false);
  const n = left.length;
  if (n === 0) return;
  const opacityLeft = left.map((rect) => number(rect, "opacity"));
  const opacityRight = right.map((rect) => number(rect, "opacity"));
  const stream = [
    ...left.map((r) => number(r, "height") / height).reverse(),
    ...right.map((r) => number(r, "height") / height),
  ];
  const at = (k: number) =>
    stream[(((k + n) % stream.length) + stream.length) % stream.length] ?? 0;
  const opacityAt = (list: number[], i: number) => list[Math.max(0, Math.min(i, n - 1))] ?? 0;

  let tick = 0;
  let phase = 0;
  let speed = 0;
  let target = 0;
  let last = 0;
  let frame = 0;
  let rects: SVGRectElement[] = [];

  const build = () => {
    drawn.forEach((rect) => rect.remove());
    const group = document.createElementNS(svgns, "g");
    svg.insertBefore(group, nib);
    rects = Array.from({ length: 2 * n + 2 }, () => {
      const rect = document.createElementNS(svgns, "rect");
      rect.setAttribute("width", String(bar));
      rect.setAttribute("rx", String(bar / 2));
      rect.setAttribute("fill", "currentColor");
      group.append(rect);
      return rect;
    });
  };

  const place = (
    rect: SVGRectElement | undefined,
    x: number,
    fraction: number,
    opacity: number,
  ) => {
    if (!rect) return;
    const clear = Math.min(1, Math.max(0, (Math.abs(x - center) - hidden) / (near - hidden)));
    const tall = Math.max(bar * 1.1, height * fraction);
    rect.setAttribute("x", (x - bar / 2).toFixed(1));
    rect.setAttribute("y", (center - tall / 2).toFixed(1));
    rect.setAttribute("height", tall.toFixed(1));
    rect.setAttribute("opacity", (opacity * clear).toFixed(3));
  };

  const draw = () => {
    for (let i = -1; i < n; i++) {
      const x = center - near - (i + phase) * pitch;
      const opacity = lerp(opacityAt(opacityLeft, i), opacityAt(opacityLeft, i + 1), phase);
      place(rects[i + 1], x, at(tick - 1 - i), opacity);
    }
    for (let i = 0; i <= n; i++) {
      const x = center + near + (i - phase) * pitch;
      const opacity = lerp(opacityAt(opacityRight, i), opacityAt(opacityRight, i - 1), phase);
      place(rects[n + 1 + i], x, at(tick + i), opacity * (i === n ? phase : 1));
    }
  };

  const step = (now: number) => {
    const dt = Math.min(0.05, (now - last) / 1000);
    last = now;
    if (target === Infinity) {
      speed = Math.min(barsPerSecond, speed + barsPerSecond * dt * 4);
      phase += speed * dt;
    } else {
      phase += Math.max(0.6, (target - (tick + phase)) * 6) * dt;
      if (tick + phase >= target) {
        tick = target;
        phase = 0;
        speed = 0;
        draw();
        frame = 0;
        return;
      }
    }
    while (phase >= 1) {
      phase -= 1;
      tick += 1;
    }
    draw();
    frame = requestAnimationFrame(step);
  };

  horizon.addEventListener("pointerenter", () => {
    if (reduceMotion.matches) return;
    if (rects.length === 0) build();
    target = Infinity;
    if (!frame) {
      last = performance.now();
      frame = requestAnimationFrame(step);
    }
  });
  horizon.addEventListener("pointerleave", () => {
    if (frame) target = tick + 1;
  });
}

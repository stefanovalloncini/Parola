// The icon's drawing on the 1024 full-bleed grid AppIconArtwork.Layout(side: 1024) gives.
const bar = 35.4;
const gap = 31.86;
const height = 737.28;
const nibWidth = bar * 4;
const pitch = bar + gap;
const center = 512;
const core = [0.5, 0.84, 0.62, 0.32];

export const barGeometry = {
  bar,
  pitch,
  height,
  center,
  near: nibWidth / 2 + gap + bar / 2,
} as const;

export const nibPath =
  "M582.80 191.11L582.80 331.11C582.80 380.40 570.62 380.40 570.62 417.71C570.62 595.16 534.56 765.75 518.09 843.76L518.09 485.23C526.85 482.62 533.24 474.50 533.24 464.89C533.24 453.16 523.73 443.65 512.00 443.65C500.27 443.65 490.76 453.16 490.76 464.89C490.76 474.50 497.15 482.62 505.91 485.23L505.91 843.76C489.44 765.75 453.38 595.16 453.38 417.71C453.38 380.40 441.20 380.40 441.20 331.11L441.20 191.11C441.20 176.48 448.52 169.16 463.15 169.16L560.85 169.16C575.48 169.16 582.80 176.48 582.80 191.11Z";

export interface Bar {
  x: number;
  y: number;
  width: number;
  height: number;
  opacity: number;
  step: number;
}

export interface Drawing {
  viewBox: string;
  bars: Bar[];
}

const offsetOf = (step: number) => nibWidth / 2 + gap + bar / 2 + (step - 1) * pitch;

function place(cx: number, fraction: number, opacity: number, step: number, weight = 1): Bar {
  const width = bar * weight;
  const tall = Math.max(width * 1.1, height * fraction);
  return {
    x: round(cx - width / 2),
    y: round(center - tall / 2),
    width: round(width),
    height: round(tall),
    opacity: round(opacity),
    step,
  };
}

/** The mark alone: eight bars around the nib, thickened for small lockups. */
export function markDrawing(weight = 1.3): Drawing {
  const bars = core.flatMap((fraction, i) => [
    place(center - offsetOf(i + 1), fraction, 1, i + 1, weight),
    place(center + offsetOf(i + 1), fraction, 1, i + 1, weight),
  ]);
  const edge = offsetOf(4) + (bar * weight) / 2;
  return { viewBox: `${round(center - edge)} 160 ${round(edge * 2)} 692`, bars };
}

/** The recording across the page: left of the nib is written (solid), right is still to be heard (faint). */
export function horizonDrawing(tail = 30): Drawing {
  let seed = 7;
  const random = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  const envelope = (i: number) => 0.22 + 0.5 * Math.abs(Math.sin(i * 0.55)) * (1 - i / (tail + 6));
  const bars: Bar[] = [];
  for (let step = 1; step <= tail + 4; step++) {
    const inner = step <= 4;
    const left = inner
      ? (core[step - 1] ?? 0)
      : Math.max(0.06, envelope(step) * (0.45 + random() * 0.75));
    const right = inner
      ? (core[step - 1] ?? 0)
      : Math.max(0.06, envelope(step + 3) * (0.45 + random() * 0.75));
    const written = inner ? 1 : Math.max(0.35, 1 - (step - 4) / (tail * 1.4));
    const unheard = inner ? 1 : Math.max(0.1, 0.36 - (step - 4) / (tail * 3.2));
    bars.push(place(center - offsetOf(step), left, written, step));
    bars.push(place(center + offsetOf(step), right, unheard, step));
  }
  const half = offsetOf(tail + 4) + bar;
  return { viewBox: `${round(center - half)} 160 ${round(half * 2)} 692`, bars };
}

function round(value: number): number {
  return Math.round(value * 100) / 100;
}

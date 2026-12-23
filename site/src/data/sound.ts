/** A made-up stretch of speech as upright strokes on a 1200 × 48 strip whose two ends join. */
export const stretch = { width: 1200, height: 48 } as const;

const pitch = 5;
const tallest = 36;

export function strokes(): string {
  const count = stretch.width / pitch;
  let seed = 7;
  const random = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  const wave = (cycles: number, step: number) => Math.sin((2 * Math.PI * cycles * step) / count);
  const loudness = Array.from({ length: count }, (_, step) => {
    const phrase = Math.max(0, 0.5 + 0.5 * wave(5, step) + 0.25 * wave(13, step));
    const syllable = 0.45 + 0.55 * Math.abs(wave(19, step));
    return phrase * syllable * (0.5 + 0.5 * random());
  });
  const loudest = Math.max(...loudness);
  return loudness
    .map((level, step) => {
      const tall = 1 + (tallest - 1) * (level / loudest);
      return `M${(step + 0.5) * pitch} ${((stretch.height - tall) / 2).toFixed(1)}v${tall.toFixed(1)}`;
    })
    .join("");
}

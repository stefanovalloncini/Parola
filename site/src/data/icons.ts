import globeSimpleBold from "@phosphor-icons/core/bold/globe-simple-bold.svg?raw";
import lightningFill from "@phosphor-icons/core/fill/lightning-fill.svg?raw";
import targetBold from "@phosphor-icons/core/bold/target-bold.svg?raw";
import translateBold from "@phosphor-icons/core/bold/translate-bold.svg?raw";
import waveformBold from "@phosphor-icons/core/bold/waveform-bold.svg?raw";
import { drawing } from "./svg";

const sources = {
  "globe-simple": globeSimpleBold,
  lightning: lightningFill,
  target: targetBold,
  translate: translateBold,
  waveform: waveformBold,
};

export type GlyphName = keyof typeof sources;

export function glyph(name: GlyphName): string {
  return drawing(sources[name]).body;
}

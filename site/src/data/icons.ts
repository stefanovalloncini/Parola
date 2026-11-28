import booksFill from "@phosphor-icons/core/fill/books-fill.svg?raw";
import checkBold from "@phosphor-icons/core/bold/check-bold.svg?raw";
import exportFill from "@phosphor-icons/core/fill/export-fill.svg?raw";
import fileAudioBold from "@phosphor-icons/core/bold/file-audio-bold.svg?raw";
import fileTextBold from "@phosphor-icons/core/bold/file-text-bold.svg?raw";
import globeSimpleBold from "@phosphor-icons/core/bold/globe-simple-bold.svg?raw";
import lightningFill from "@phosphor-icons/core/fill/lightning-fill.svg?raw";
import microphoneFill from "@phosphor-icons/core/fill/microphone-fill.svg?raw";
import microphoneSlashBold from "@phosphor-icons/core/bold/microphone-slash-bold.svg?raw";
import recordFill from "@phosphor-icons/core/fill/record-fill.svg?raw";
import sparkleFill from "@phosphor-icons/core/fill/sparkle-fill.svg?raw";
import speakerHighFill from "@phosphor-icons/core/fill/speaker-high-fill.svg?raw";
import stopFill from "@phosphor-icons/core/fill/stop-fill.svg?raw";
import terminalWindowFill from "@phosphor-icons/core/fill/terminal-window-fill.svg?raw";
import waveformBold from "@phosphor-icons/core/bold/waveform-bold.svg?raw";
import { drawing } from "./svg";

const sources = {
  books: booksFill,
  check: checkBold,
  export: exportFill,
  "file-audio": fileAudioBold,
  "file-text": fileTextBold,
  "globe-simple": globeSimpleBold,
  lightning: lightningFill,
  microphone: microphoneFill,
  "microphone-slash": microphoneSlashBold,
  record: recordFill,
  sparkle: sparkleFill,
  "speaker-high": speakerHighFill,
  stop: stopFill,
  "terminal-window": terminalWindowFill,
  waveform: waveformBold,
};

export type GlyphName = keyof typeof sources;

export function glyph(name: GlyphName): string {
  return drawing(sources[name]).body;
}

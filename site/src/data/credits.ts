import demoEn from "../../../ParolaApp/ParolaApp/Resources/Introduction/demo-en.json";
import demoIt from "../../../ParolaApp/ParolaApp/Resources/Introduction/demo-it.json";

const whisperKit = "https://github.com/argmaxinc/WhisperKit";
const supertonic = "https://huggingface.co/Supertone/supertonic-3";
const pocketTts = "https://huggingface.co/kyutai/pocket-tts";
const sparkle = "https://sparkle-project.org";

export interface Credit {
  before: string;
  mark: string;
  after: string;
  name: string;
  maker?: string;
  href?: string;
}

export const credits: Record<"en" | "it", Credit[]> = {
  en: [
    {
      before: "Runs OpenAI’s Whisper as",
      mark: "Core ML",
      after: " models on Apple Silicon.",
      name: "WhisperKit",
      maker: "Argmax",
      href: whisperKit,
    },
    {
      before: "Tells the voices in a recorded file",
      mark: "apart",
      after: ", so each line gets a speaker.",
      name: "SpeakerKit",
      maker: "Argmax",
      href: whisperKit,
    },
    {
      before: "Runs NVIDIA’s Parakeet, the live speaker labels, and the",
      mark: "Supertonic and Pocket voices",
      after: ".",
      name: "FluidAudio",
      maker: "FluidInference",
      href: "https://github.com/FluidInference/FluidAudio",
    },
    {
      before: "The speech engine built into",
      mark: "macOS 26",
      after: ", so there’s nothing to download.",
      name: "Speech framework",
      maker: "Apple",
    },
    {
      before: "Summaries, chapters and titles, written",
      mark: "on device",
      after: ".",
      name: "Apple Intelligence",
      maker: "Apple",
    },
    {
      before: "Fetches the audio behind",
      mark: "a link",
      after: " you paste, from YouTube and many other sites.",
      name: "yt-dlp",
      href: "https://github.com/yt-dlp/yt-dlp",
    },
    {
      before: "Runs the scripts",
      mark: "YouTube pages",
      after: " need, so yt-dlp can read their audio.",
      name: "Deno",
      href: "https://github.com/denoland/deno",
    },
    {
      before: "Translates a finished transcript",
      mark: "on device",
      after: ", into the languages your Mac offers.",
      name: "Translation framework",
      maker: "Apple",
    },
    {
      before: "Ready to read",
      mark: "straight away",
      after: ", in any language your Mac has a voice for.",
      name: "Apple voices",
      maker: "Apple",
    },
    {
      before: "Fast computer-generated voices in",
      mark: "31 languages",
      after: ".",
      name: "Supertonic-3",
      maker: "Supertone",
      href: supertonic,
    },
    {
      before: "Computer-generated voices with a",
      mark: "native accent",
      after: " in six languages.",
      name: "Pocket TTS",
      maker: "Kyutai",
      href: pocketTts,
    },
    {
      before: "Checks for signed updates and installs them",
      mark: "inside the app",
      after: ".",
      name: "Sparkle",
      maker: "Sparkle Project",
      href: sparkle,
    },
  ],
  it: [
    {
      before: "Esegue Whisper di OpenAI come modelli",
      mark: "Core ML",
      after: " su Apple Silicon.",
      name: "WhisperKit",
      maker: "Argmax",
      href: whisperKit,
    },
    {
      before: "Distingue",
      mark: "le voci",
      after: " di un file registrato, così ogni riga indica chi parla.",
      name: "SpeakerKit",
      maker: "Argmax",
      href: whisperKit,
    },
    {
      before: "Esegue Parakeet di NVIDIA, distingue chi parla in diretta e genera le",
      mark: "voci Supertonic e Pocket",
      after: ".",
      name: "FluidAudio",
      maker: "FluidInference",
      href: "https://github.com/FluidInference/FluidAudio",
    },
    {
      before: "Il motore vocale integrato in",
      mark: "macOS 26",
      after: ", quindi non c’è niente da scaricare.",
      name: "Framework Speech",
      maker: "Apple",
    },
    {
      before: "Riassunti, capitoli e titoli, scritti",
      mark: "sul dispositivo",
      after: ".",
      name: "Apple Intelligence",
      maker: "Apple",
    },
    {
      before: "Scarica l’audio di",
      mark: "un link",
      after: " che incolli, da YouTube e da molti altri siti.",
      name: "yt-dlp",
      href: "https://github.com/yt-dlp/yt-dlp",
    },
    {
      before: "Esegue gli script che servono alle",
      mark: "pagine di YouTube",
      after: ", così yt-dlp può leggerne l’audio.",
      name: "Deno",
      href: "https://github.com/denoland/deno",
    },
    {
      before: "Traduce una trascrizione finita",
      mark: "sul dispositivo",
      after: ", nelle lingue disponibili sul tuo Mac.",
      name: "Framework Translation",
      maker: "Apple",
    },
    {
      before: "Leggono ad alta voce",
      mark: "da subito",
      after: ", in ogni lingua per cui il tuo Mac ha una voce.",
      name: "Voci Apple",
      maker: "Apple",
    },
    {
      before: "Voci veloci generate dal computer in",
      mark: "31 lingue",
      after: ".",
      name: "Supertonic-3",
      maker: "Supertone",
      href: supertonic,
    },
    {
      before: "Voci generate dal computer con pronuncia",
      mark: "madrelingua",
      after: " in sei lingue.",
      name: "Pocket TTS",
      maker: "Kyutai",
      href: pocketTts,
    },
    {
      before: "Controlla gli aggiornamenti firmati e li installa",
      mark: "dentro l’app",
      after: ".",
      name: "Sparkle",
      maker: "Sparkle Project",
      href: sparkle,
    },
  ],
};

export const openWork = {
  en: {
    title: "Built on open work.",
    lead: "The pieces under Parola are openly licensed or part of macOS.",
    sourceBefore: "Parola itself is GPL-3.0 licensed.",
    sourceMark: "Read every line",
    sourceAfter: ", change what you like.",
    button: "Source on GitHub",
  },
  it: {
    title: "Costruito su progetti aperti.",
    lead: "Tutto quello che c’è sotto Parola ha una licenza aperta o fa parte di macOS.",
    sourceBefore: "Parola ha licenza GPL-3.0.",
    sourceMark: "Leggi ogni riga",
    sourceAfter: ", cambia quello che vuoi.",
    button: "Codice su GitHub",
  },
};

const voiceNotes: Record<"en" | "it", Record<string, string>> = {
  en: {
    "pocket-tts-english/alba":
      "Computer-generated voice: Pocket TTS by Kyutai, using Alba MacKenna’s voice (both CC BY 4.0).",
    "pocket-tts-english/michael":
      "Computer-generated voice: Pocket TTS by Kyutai, using a voice from the VCTK corpus by CSTR, University of Edinburgh (both CC BY 4.0).",
  },
  it: {
    "pocket-tts-italian/giovanni": "Voce generata dal computer: Pocket TTS di Kyutai (CC BY 4.0).",
  },
};

const plainVoiceNote = { en: "Computer-generated voice.", it: "Voce generata dal computer." };

function voiceNote(clip: object, locale: "en" | "it"): string {
  if (!("voice" in clip) || typeof clip.voice !== "string") return "";
  return voiceNotes[locale][clip.voice] ?? plainVoiceNote[locale];
}

export const demoVoiceNote: Record<"en" | "it", string> = {
  en: voiceNote(demoEn, "en"),
  it: voiceNote(demoIt, "it"),
};

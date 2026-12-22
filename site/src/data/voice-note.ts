import demoEn from "../../../ParolaApp/ParolaApp/Resources/Introduction/demo-en.json";
import demoIt from "../../../ParolaApp/ParolaApp/Resources/Introduction/demo-it.json";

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

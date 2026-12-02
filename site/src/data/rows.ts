import type { Locale } from "../i18n";
import type { MarkName } from "./marks";
import type { ShotName } from "./shots";

export interface Row {
  id: string;
  shot: ShotName;
  title: string;
  text: string;
  facts: string[];
  marks?: { mark: MarkName; name: string }[];
  formats?: string[];
  alt: string;
}

const providers: { mark: MarkName; name: string }[] = [
  { mark: "intelligence", name: "Apple Intelligence" },
  { mark: "ollama", name: "Ollama" },
  { mark: "openai", name: "OpenAI" },
  { mark: "anthropic", name: "Anthropic" },
  { mark: "groq", name: "Groq" },
  { mark: "cerebras", name: "Cerebras" },
];

const formats = [
  "SRT",
  "VTT",
  "DOCX",
  "PDF",
  "MD",
  "TXT",
  "HTML",
  "FCPXML",
  "LRC",
  "JSON",
  "JSONL",
  "CSV",
  "TSV",
];

export const rows: Record<Locale, Row[]> = {
  en: [
    {
      id: "library",
      shot: "library",
      title: "Meetings, memos and dictation, in one library.",
      text: "Record a call, drop in a file or hold a key and talk. Everything lands in the same place, sorted by what it is.",
      facts: [
        "Audio and video files, one at a time or a whole folder",
        "Speaker labels, and names that follow a person into every transcript",
        "Folders, people and labels",
        "Search across every transcript",
      ],
      alt: "The Parola library with recordings from Zoom, Teams and Slack, sorted into folders.",
    },
    {
      id: "summary",
      shot: "summary",
      title: "Summaries from the model you choose.",
      text: "Action items, chapters and key points, written by Apple Intelligence on your Mac or by a service you add with your own key.",
      facts: [
        "Nineteen prompts, plus your own in plain words",
        "Chat with a transcript and get the timestamp it quotes",
        "A cloud service gets the text, not your audio, and Parola asks before the first time",
        "Keys stay in your keychain",
      ],
      marks: providers,
      alt: "A meeting summary in Parola with chapters, key points and action items.",
    },
    {
      id: "export",
      shot: "export",
      title: "Thirteen formats, out in one click.",
      text: "Subtitles, documents or data, with a live preview. You can also burn the captions into a copy of the video.",
      facts: ["Notes written straight into an Obsidian folder"],
      formats,
      alt: "Parola’s export sheet previewing a transcript before saving.",
    },
  ],
  it: [
    {
      id: "library",
      shot: "library",
      title: "Riunioni, memo e dettature, in un’unica libreria.",
      text: "Registra una chiamata, trascina un file o tieni premuto un tasto e parla. Tutto finisce nello stesso posto, ordinato per tipo.",
      facts: [
        "File audio e video, uno alla volta o un’intera cartella",
        "Chi parla in ogni riga, con un nome che segue la persona in ogni trascrizione",
        "Cartelle, persone ed etichette",
        "Ricerca in tutte le trascrizioni",
      ],
      alt: "La libreria di Parola con registrazioni da Zoom, Teams e Slack, ordinate in cartelle.",
    },
    {
      id: "summary",
      shot: "summary",
      title: "Riassunti dal modello che scegli tu.",
      text: "Cose da fare, capitoli e punti chiave, scritti da Apple Intelligence sul tuo Mac o da un servizio che aggiungi con la tua chiave.",
      facts: [
        "Diciannove prompt, più quelli che scrivi tu con parole semplici",
        "Chat con una trascrizione, con il minutaggio che cita",
        "Un servizio cloud riceve il testo, non il tuo audio, e Parola chiede conferma la prima volta",
        "Le chiavi restano nel portachiavi",
      ],
      marks: providers,
      alt: "Il riassunto di una riunione in Parola, con capitoli, punti chiave e cose da fare.",
    },
    {
      id: "export",
      shot: "export",
      title: "Tredici formati, a un clic.",
      text: "Sottotitoli, documenti o dati, con l’anteprima dal vivo. Puoi anche imprimere i sottotitoli in una copia del video.",
      facts: ["Note scritte direttamente in una cartella di Obsidian"],
      formats,
      alt: "La finestra di esportazione di Parola con l’anteprima di una trascrizione prima del salvataggio.",
    },
  ],
};

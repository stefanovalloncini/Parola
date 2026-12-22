import type { Locale } from "../i18n";
import type { MarkName } from "./marks";
import type { ShotName } from "./shots";

export interface Row {
  id: string;
  shot: ShotName;
  title: string;
  text: string;
  facts?: string[];
  marks?: { mark: MarkName; name: string }[];
  alt: string;
}

const providers: { mark: MarkName; name: string }[] = [
  { mark: "intelligence", name: "Apple Intelligence" },
  { mark: "qwen", name: "Qwen3.5 4B" },
  { mark: "ollama", name: "Ollama" },
  { mark: "openai", name: "OpenAI" },
  { mark: "anthropic", name: "Anthropic" },
  { mark: "groq", name: "Groq" },
  { mark: "cerebras", name: "Cerebras" },
];

export const rows: Record<Locale, Row[]> = {
  en: [
    {
      id: "library",
      shot: "library",
      title: "Meetings, memos and dictation, in one library.",
      text: "Record a call, drop in a file or paste a link. Parola tells the speakers apart and keeps the time of every line.",
      facts: [
        "Ask a question across your recordings, and each answer links to the line it came from",
        "Export to 13 formats, SRT, Word and PDF among them, or send to Notes, Notion or Obsidian",
      ],
      alt: "The Parola library, with recent recordings as cards above a list sorted by day.",
    },
    {
      id: "summary",
      shot: "summary",
      title: "Summaries from the model you choose.",
      text: "Action items, chapters and key points, written on your Mac or by a service you add with your own key. A cloud service gets the text, never the audio.",
      marks: providers,
      alt: "A meeting summary in Parola with chapters, key points and action items.",
    },
  ],
  it: [
    {
      id: "library",
      shot: "library",
      title: "Riunioni, memo e dettature, in un’unica libreria.",
      text: "Registra una chiamata, trascina un file o incolla un link. Parola distingue chi parla e conserva il minutaggio di ogni riga.",
      facts: [
        "Fai una domanda su tutte le registrazioni: ogni risposta rimanda alla riga da cui arriva",
        "Esporta in 13 formati, tra cui SRT, Word e PDF, o invia a Note, Notion oppure Obsidian",
      ],
      alt: "La libreria di Parola, con le registrazioni recenti in schede sopra un elenco ordinato per giorno.",
    },
    {
      id: "summary",
      shot: "summary",
      title: "Riassunti dal modello che scegli tu.",
      text: "Cose da fare, capitoli e punti chiave, scritti sul tuo Mac o da un servizio che aggiungi con la tua chiave. Un servizio cloud riceve il testo, mai l’audio.",
      marks: providers,
      alt: "Il riassunto di una riunione in Parola, con capitoli, punti chiave e cose da fare.",
    },
  ],
};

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
];

export const rows: Record<Locale, Row[]> = {
  en: [
    {
      id: "library",
      shot: "library",
      title: "Library",
      text: "Every transcript is kept here, from a call you recorded to a link you pasted, with its speakers and the time of each line.",
      facts: [
        "You can search all of them, or ask a question. The answer links to the lines it came from.",
        "Parola exports to 13 formats, SRT, Word and PDF among them, and can send to Notes, Notion or Obsidian.",
      ],
      alt: "The Parola library, with recent recordings as cards above a list sorted by day.",
    },
    {
      id: "summary",
      shot: "summary",
      title: "Summary",
      text: "Key points, chapters and action items, written by the model you pick: one on your Mac, or a service you add with your own key. A cloud service gets the text, never the audio.",
      marks: providers,
      alt: "The summary of an interview in Parola, with its chapters and action items.",
    },
  ],
  it: [
    {
      id: "library",
      shot: "library",
      title: "Libreria",
      text: "Qui trovi ogni trascrizione, dalla chiamata che hai registrato al link che hai incollato, con chi parla e il minutaggio di ogni riga.",
      facts: [
        "Puoi cercare in tutte, o fare una domanda. La risposta rimanda alle righe da cui arriva.",
        "Parola esporta in 13 formati, tra cui SRT, Word e PDF, e può inviare a Note, Notion oppure Obsidian.",
      ],
      alt: "La libreria di Parola, con le registrazioni recenti in schede sopra un elenco ordinato per giorno.",
    },
    {
      id: "summary",
      shot: "summary",
      title: "Riassunto",
      text: "Punti chiave, capitoli e cose da fare, scritti dal modello che scegli: uno sul tuo Mac, o un servizio che aggiungi con la tua chiave. Un servizio cloud riceve il testo, mai l’audio.",
      marks: providers,
      alt: "Il riassunto di un’intervista in Parola, con capitoli e cose da fare. La registrazione è in inglese.",
    },
  ],
};

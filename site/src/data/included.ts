import type { GlyphName } from "./icons";

export interface IncludedGroup {
  title: string;
  glyph: GlyphName;
  items: string[];
}

const english: IncludedGroup[] = [
  {
    title: "Transcription",
    glyph: "waveform",
    items: [
      "Audio and video files, one at a time or a whole folder",
      "Links from YouTube, Vimeo, SoundCloud and more",
      "A batch queue and watched folders",
      "Speaker labels and word timings",
      "Translation, shown side by side",
    ],
  },
  {
    title: "Recording",
    glyph: "record",
    items: [
      "The microphone or anything your Mac plays",
      "A recording prompt when a call starts, in meeting apps and browsers",
      "A timer that ends a recording on its own",
      "Live captions in a panel that stays on top",
    ],
  },
  {
    title: "Dictation",
    glyph: "microphone",
    items: [
      "Dictation into any app, on a key you choose",
      "Styles for messages, email, notes and code",
      "Corrections and snippets that apply as you speak",
    ],
  },
  {
    title: "Export",
    glyph: "export",
    items: [
      "Thirteen formats with a live preview",
      "Captions burned into a copy of the video",
      "Notes written straight into an Obsidian folder",
      "Exports and YouTube chapters use your own chapters",
    ],
  },
  {
    title: "AI",
    glyph: "sparkle",
    items: [
      "Summaries, chapters and chat",
      "Nineteen prompts, plus your own",
      "Apple Intelligence, Ollama or your own key",
    ],
  },
  {
    title: "Automation",
    glyph: "terminal-window",
    items: [
      "Shortcuts actions and a parola:// URL scheme",
      "The parola command-line tool",
      "An MCP server for Claude and other LLMs",
    ],
  },
  {
    title: "Library",
    glyph: "books",
    items: [
      "Search across every transcript",
      "Browse it as a list or as a grid of cards",
      "Edit any line, and fix a name everywhere with find and replace",
      "Favorite lines, pins and labels",
      "Flag a moment with M, start a chapter on any line, and jump between them from a list",
      "Full-screen video with the current line as a caption, and its translation when one is shown",
      "Cut silence or a stretch out of a recording, with the original kept in Recently Deleted",
      "Recently Deleted keeps transcripts for 30 days",
    ],
  },
  {
    title: "Read Aloud",
    glyph: "speaker-high",
    items: [
      "Listen to a transcript, its summary or its translation",
      "The voices built into macOS, plus Supertonic and Pocket voices to download",
      "The sentence being read lights up in the transcript",
      "Keeps reading while you use other apps",
      "Pause and resume from the media keys or AirPods",
    ],
  },
];

const italian: IncludedGroup[] = [
  {
    title: "Trascrizione",
    glyph: "waveform",
    items: [
      "File audio e video, uno alla volta o un’intera cartella",
      "Link da YouTube, Vimeo, SoundCloud e altri siti",
      "Una coda batch e cartelle monitorate",
      "Nomi di chi parla e timestamp di ogni parola",
      "Traduzione affiancata al testo",
    ],
  },
  {
    title: "Registrazione",
    glyph: "record",
    items: [
      "Il microfono o qualsiasi audio riprodotto dal Mac",
      "Un invito a registrare quando inizia una chiamata, nelle app per riunioni e nel browser",
      "Un timer che ferma la registrazione da solo",
      "Sottotitoli in tempo reale in un pannello sempre in primo piano",
    ],
  },
  {
    title: "Dettatura",
    glyph: "microphone",
    items: [
      "Dettatura in qualsiasi app, con il tasto che scegli",
      "Stili per messaggi, email, note e codice",
      "Correzioni e snippet che si applicano mentre parli",
    ],
  },
  {
    title: "Esportazione",
    glyph: "export",
    items: [
      "Tredici formati con anteprima",
      "Sottotitoli impressi in una copia del video",
      "Note scritte direttamente in una cartella di Obsidian",
      "Esportazioni e capitoli YouTube usano i tuoi capitoli",
    ],
  },
  {
    title: "AI",
    glyph: "sparkle",
    items: [
      "Riassunti, capitoli e chat",
      "Diciannove prompt, più i tuoi",
      "Apple Intelligence, Ollama o la tua chiave",
    ],
  },
  {
    title: "Automazione",
    glyph: "terminal-window",
    items: [
      "Azioni per Comandi Rapidi e lo schema URL parola://",
      "Lo strumento a riga di comando parola",
      "Un server MCP per Claude e altri LLM",
    ],
  },
  {
    title: "Libreria",
    glyph: "books",
    items: [
      "Ricerca in tutte le trascrizioni",
      "Sfogliala come elenco o come griglia di schede",
      "Modifica qualsiasi riga e correggi un nome ovunque con Trova e sostituisci",
      "Righe preferite, trascrizioni fissate in alto ed etichette",
      "Segna un momento con una bandiera (M), inizia un capitolo da qualsiasi riga e salta dall’uno all’altro da un elenco",
      "Video a tutto schermo con la riga corrente come sottotitolo, tradotta quando è visibile la traduzione",
      "Taglia i silenzi o un tratto da una registrazione, con l’originale conservato in Eliminati di recente",
      "Eliminati di recente conserva le trascrizioni per 30 giorni",
    ],
  },
  {
    title: "Lettura ad alta voce",
    glyph: "speaker-high",
    items: [
      "Ascolta una trascrizione, il suo riassunto o la sua traduzione",
      "Le voci integrate in macOS, più le voci Supertonic e Pocket da scaricare",
      "La frase in lettura si illumina nella trascrizione",
      "Continua a leggere mentre usi altre app",
      "Metti in pausa e riprendi con i tasti multimediali o gli AirPods",
    ],
  },
];

export const included = { en: english, it: italian };

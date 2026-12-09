import { cli, links, requirements } from "../links";
import type { Question } from ".";

export const italian: Question[] = [
  {
    question: "Di cosa ha bisogno Parola?",
    answer: [
      {
        text: [
          `${requirements.it}. Per riassunti e titoli sul dispositivo serve anche Apple Intelligence attiva.`,
        ],
      },
    ],
  },
  {
    question: "È davvero gratis?",
    answer: [
      {
        text: [
          "Sì. Parola è open source con ",
          { href: links.license, label: "licenza GPL-3.0" },
          " e ogni funzione è inclusa nel download. Non c’è niente da comprare e nessun account da creare.",
        ],
      },
    ],
  },
  {
    question: "Il mio audio esce dal Mac?",
    answer: [
      {
        text: [
          "Solo se lo scegli tu. La trascrizione avviene sul tuo Mac. Parola va online solo per scaricare un modello o una voce, recuperare l’audio di un link che incolli o collegarsi a un servizio AI, a un webhook o a una pagina Notion che aggiungi tu. Per riassunti e chat un servizio AI riceve il testo, non l’audio, e Parola chiede conferma la prima volta. La trascrizione online è disattivata per impostazione predefinita: se scegli come modello per i file un servizio che hai configurato (OpenAI, Groq o un altro server che trascrive), l’audio di ogni file che apri o trascini, o di ogni link che incolli, viene inviato a quel servizio. Una cartella monitorata impostata su uno di questi servizi gli invia ogni file che arriva nella cartella, e Trascrivi di nuovo invia l’audio di un file o di un link a un servizio che scegli lì. Un amministratore può disattivarla.",
        ],
      },
    ],
  },
  {
    question: "Funziona offline?",
    answer: [
      {
        text: [
          "Sì. Una volta che un modello è sul tuo Mac, la trascrizione non ha bisogno della rete. Apple Speech non richiede alcun download da Parola, anche se macOS può scaricare i file delle lingue.",
        ],
      },
    ],
  },
  {
    question: "Quale motore conviene usare?",
    answer: [
      {
        text: [
          "Inizia con Apple Speech, che è pronto subito. Whisper Large v3 Turbo è più preciso e si scarica una volta sola (1,6 GB). Parakeet v3 è il motore multilingue più veloce e copre 25 lingue europee.",
        ],
      },
    ],
  },
  {
    question: "Quali lingue supporta?",
    answer: [
      {
        text: [
          "Nell’app puoi scegliere la lingua o lasciare che Parola la riconosca. Whisper copre quasi cento lingue, Parakeet v3 copre 25 lingue europee e Apple Speech offre le lingue installate sul tuo Mac.",
        ],
      },
    ],
  },
  {
    question: "Come funzionano i link?",
    answer: [
      {
        text: [
          "Parola scarica l’audio e lo trascrive sul tuo Mac. Un link diretto a un file audio o video funziona subito. Per YouTube e gli altri siti, Parola chiede una volta di scaricare due strumenti gratuiti, yt-dlp e Deno, dalle loro pagine GitHub. Se hai già yt-dlp da Homebrew, Parola usa quello.",
        ],
      },
    ],
  },
  {
    question: "Come ricevo gli aggiornamenti?",
    answer: [
      {
        text: [
          "Le nuove versioni escono sulla ",
          { href: links.releases, label: "pagina Releases" },
          " di GitHub.",
        ],
      },
    ],
  },
  {
    question: "La mia azienda può distribuirlo?",
    answer: [
      {
        text: [
          "Sì. Parola legge una configurazione gestita, così l’IT può impostare il modello predefinito, limitare i motori e disattivare la dettatura, l’AI nel cloud, la trascrizione online, i download dei modelli o altre funzioni. La ",
          { href: links.deploymentDocs, label: "guida alla distribuzione" },
          " (in inglese) elenca tutte le chiavi.",
        ],
      },
    ],
  },
  {
    question: "Claude o un altro LLM possono usarlo?",
    answer: [
      {
        text: [
          "Sì. Parola include un server MCP. Aggiungilo a Claude Code e chiedi quello che ti serve con parole tue:",
        ],
      },
      { code: `claude mcp add parola -- ${cli} mcp` },
      {
        text: [
          "La ",
          { href: links.mcpDocs, label: "guida MCP" },
          " (in inglese) spiega come configurare Claude Desktop e gli altri client.",
        ],
      },
    ],
  },
  {
    question: "Qualcosa non va. Come lo segnalo?",
    answer: [
      { text: ["Esegui questo comando nel Terminale:"] },
      { code: `${cli} diagnostics` },
      {
        text: [
          "Il rapporto non contiene il testo delle trascrizioni, nomi di file o percorsi, e puoi leggerlo prima di allegarlo a una ",
          { href: links.issues, label: "segnalazione su GitHub" },
          ".",
        ],
      },
    ],
  },
];

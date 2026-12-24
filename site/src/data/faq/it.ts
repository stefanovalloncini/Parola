import { cli, links } from "../links";
import type { Question } from ".";

export const italian: Question[] = [
  {
    question: "Il mio audio esce dal Mac?",
    answer: [
      {
        text: [
          "No, a meno che tu non lo scelga. La trascrizione online è disattivata in partenza. Se come modello per i file scegli un servizio che hai configurato tu, il loro audio va a quel servizio. Registrazioni, riunioni e dettature si trascrivono sul tuo Mac. Per riassunti e chat, un servizio AI che aggiungi riceve il testo, non l’audio. La ",
          { href: "/it/privacy/", label: "pagina sulla privacy" },
          " elenca tutti i casi.",
        ],
      },
    ],
  },
  {
    question: "Come funzionano i link?",
    answer: [
      {
        text: [
          "Parola scarica l’audio e lo trascrive. Un link diretto a un file audio o video funziona subito. Per YouTube e gli altri siti, Parola chiede una volta di scaricare due strumenti gratuiti, yt-dlp e Deno.",
        ],
      },
    ],
  },
  {
    question: "Claude o un altro LLM possono usarlo?",
    answer: [
      {
        text: [
          "Sì. Parola include un server MCP. Aggiungilo a Claude Code e chiedi quello che ti serve con parole tue. Da quel momento può leggere le tue trascrizioni, e Claude passa quello che legge al suo servizio online.",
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
    question: "La mia azienda può distribuirlo?",
    answer: [
      {
        text: [
          "Sì. Con una configurazione gestita, l’IT può impostare il modello predefinito e disattivare l’AI nel cloud, la trascrizione online, la dettatura e altre funzioni. La ",
          { href: links.deploymentDocs, label: "guida alla distribuzione" },
          " (in inglese) elenca tutte le chiavi.",
        ],
      },
    ],
  },
];

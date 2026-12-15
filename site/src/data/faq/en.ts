import { cli, links, requirements } from "../links";
import type { Question } from ".";

export const english: Question[] = [
  {
    question: "What does Parola need?",
    answer: [
      {
        text: [
          `${requirements.en}. Summaries and titles on device also need Apple Intelligence turned on.`,
        ],
      },
    ],
  },
  {
    question: "Is it really free?",
    answer: [
      {
        text: [
          "Yes. Parola is open source under the ",
          { href: links.license, label: "GPL-3.0 license" },
          ", and every feature is in the download. There’s nothing to buy and no account to make.",
        ],
      },
    ],
  },
  {
    question: "Does my audio leave my Mac?",
    answer: [
      {
        text: [
          "Not unless you choose it. Transcription runs on your Mac. Parola goes online only to download a model or a voice, fetch a link you paste, or reach an AI service, a webhook or a Notion page you add yourself. For summaries and chat an AI service gets text, not audio, and Parola asks before the first time. Online transcription is off by default: if you pick a service you set up as the model for files (OpenAI, Groq, or another server that offers transcription), the audio of each file you open or drop, or link you paste, is sent to that service. A watched folder set to such a service sends it every file that arrives in the folder, and Transcribe Again sends a file’s or a link’s audio to a service you pick there. An administrator can turn it off.",
        ],
      },
    ],
  },
  {
    question: "Does it work offline?",
    answer: [
      {
        text: [
          "Yes. Once a model is on your Mac, transcription needs no connection. Apple Speech needs no download from Parola at all, though macOS may fetch its language files.",
        ],
      },
    ],
  },
  {
    question: "Which engine should I use?",
    answer: [
      {
        text: [
          "Start with Apple Speech, which is ready straight away. Whisper Large v3 Turbo is more accurate and downloads 1.6 GB once. Parakeet Ultra is the fastest multilingual engine and covers 25 European languages.",
        ],
      },
    ],
  },
  {
    question: "Which languages does it support?",
    answer: [
      {
        text: [
          "Pick a language in the app or let Parola detect it. Whisper covers nearly a hundred languages, Parakeet covers 25 European languages, and Apple Speech offers the languages installed on your Mac.",
        ],
      },
    ],
  },
  {
    question: "How do links work?",
    answer: [
      {
        text: [
          "Parola downloads the audio and transcribes it on your Mac. A link straight to an audio or video file works right away. For YouTube and other sites, Parola asks once to download two free tools, yt-dlp and Deno, from their GitHub pages. If you already have yt-dlp from Homebrew, Parola uses that.",
        ],
      },
    ],
  },
  {
    question: "How do I get updates?",
    answer: [
      {
        text: [
          "New versions are published on the ",
          { href: links.releases, label: "Releases page" },
          " on GitHub.",
        ],
      },
    ],
  },
  {
    question: "Can my company deploy it?",
    answer: [
      {
        text: [
          "Yes. Parola reads a managed configuration, so IT can set the default model, limit the engines, and turn off dictation, cloud AI, online transcription, model downloads or other features. The ",
          { href: links.deploymentDocs, label: "deployment guide" },
          " lists every key.",
        ],
      },
    ],
  },
  {
    question: "Can Claude or another LLM use it?",
    answer: [
      {
        text: [
          "Yes. Parola includes an MCP server. Add it to Claude Code, then ask in plain words:",
        ],
      },
      { code: `claude mcp add parola -- ${cli} mcp` },
      {
        text: [
          "The ",
          { href: links.mcpDocs, label: "MCP guide" },
          " covers Claude Desktop and other clients.",
        ],
      },
    ],
  },
  {
    question: "Something went wrong. How do I report it?",
    answer: [
      { text: ["Run this in Terminal:"] },
      { code: `${cli} diagnostics` },
      {
        text: [
          "The report holds no transcript text, file names or paths, so you can read it before you attach it to an ",
          { href: links.issues, label: "issue on GitHub" },
          ".",
        ],
      },
    ],
  },
];

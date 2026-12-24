import { cli, links } from "../links";
import type { Question } from ".";

export const english: Question[] = [
  {
    question: "Does my audio leave my Mac?",
    answer: [
      {
        text: [
          "Not unless you choose it. Online transcription is off by default. If you pick a service you set up yourself as the model for files, their audio goes to that service. Recordings, meetings and dictation are transcribed on your Mac. For summaries and chat, an AI service you add gets text, not audio. The ",
          { href: "/privacy/", label: "privacy page" },
          " lists every case.",
        ],
      },
    ],
  },
  {
    question: "How do links work?",
    answer: [
      {
        text: [
          "Parola downloads the audio and transcribes it. A link straight to an audio or video file works right away. For YouTube and other sites, Parola asks once to download two free tools, yt-dlp and Deno.",
        ],
      },
    ],
  },
  {
    question: "Can Claude or another LLM use it?",
    answer: [
      {
        text: [
          "Yes. Parola includes an MCP server. Add it to Claude Code, then ask in plain words. It can then read your transcripts, and Claude passes what it reads to its online service.",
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
    question: "Can my company deploy it?",
    answer: [
      {
        text: [
          "Yes. With a managed configuration, IT can set the default model and turn off cloud AI, online transcription, dictation and other features. The ",
          { href: links.deploymentDocs, label: "deployment guide" },
          " lists every key.",
        ],
      },
    ],
  },
];

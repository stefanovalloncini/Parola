# Let it work by itself

## Transcribe what lands in a folder

If your recorder or your phone puts files in a folder, Parola can watch it.

1. Open Settings ▸ Files and Links ▸ Watched Folders and click **+**.
2. Choose the folder.

New files are transcribed as they arrive. Files that were already there are left alone, and ones that came while Parola was closed are done at the next start.

**Options…** beside the folder says what happens next: which files to write and where, which Library folder to use, whether to translate or send the result.

## Get a file every time

Settings ▸ Export ▸ Auto-Export writes a file after each transcription. A rule can be for one kind of file only: subtitles for every .mp4, for example.

For files you opened, the result goes next to the original. Recordings and links have no original, so choose an **Auto-Export folder** on the same page. Until you do, nothing is written for them.

To have each transcript delivered to Notion, Obsidian or another app instead, see [Straight to another app](export-and-share.md#straight-to-another-app).

## Summarize every time

In the options of a summary, turn on **Summarize automatically**. It then happens after each transcription, with the AI you chose for summaries.

## Apple's Shortcuts app

Parola has actions in the Shortcuts app: **Start Recording**, **Stop Recording**, **Transcribe File**, **Search Transcripts**, **Get Transcript Text**, **Get Summary**, **Export Transcript** and a few more. You could make one that starts a recording at the same time each week, or one that transcribes the files you select in the Finder.

## Terminal

The `parola` command does most of what the app does.

1. In Settings ▸ MCP & Automation, click **Install** beside **Terminal command**.
2. Try it:

```sh
parola transcribe interview.m4a -f srt -o interview.srt
```

If Terminal doesn't find the command, that page says whether its folder is on your PATH. [The `parola` command](../cli.md) explains the rest.

Links that start with `parola://` open a part of the app or start a recording, from a script or a launcher. [They're listed here](../links.md).

## Let Claude or another program use it

Claude Code, Cursor and Codex can transcribe files with Parola and read your library, through a common way of talking to tools called MCP.

1. In Settings ▸ MCP & Automation, click **Connect** beside the program.
2. If the program was open, start it again.
3. Ask in plain words: "Transcribe standup.m4a and list who promised what."

Think about this one first. A connected program reads your transcripts as they are, and most of these programs send what they read to an online service. **Hide personal data** doesn't apply to them.

For Claude Desktop and others, and to keep a program inside certain folders, see [the MCP guide](../mcp.md).

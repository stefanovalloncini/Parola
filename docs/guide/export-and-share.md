# Export, share and send

## Just the text

Press ⇧⌘C to copy the whole transcript, or ⌥⌘C to copy it with the times.

## A file

1. Click the share button at the top and choose **Export…** (⇧⌘E).
2. Pick a **Style**: transcript, subtitles or segments. Then a **Format**.
3. Look at the preview. Turn times and speaker names on or off until it's right.
4. Click **Export…** and choose where the file goes.

![The Export window set to subtitles, with the choices on the left and a preview on the right](../../site/src/assets/shots/export-light.png)

What to choose:

| You want | Format |
| --- | --- |
| Subtitles for almost any video app | .srt |
| Subtitles for a web page | .vtt |
| A document to edit | Word (.docx) |
| A document to print or send | PDF |
| Text for a notes app | Markdown (.md) |
| Rows for a spreadsheet | CSV |
| Captions in Final Cut Pro or Avid | their own formats |

**Save as Preset…** keeps these choices for next time. Your presets are listed in **Transcript ▸ Export As**, and ⌘E runs the first one.

**Transcript ▸ Burn Subtitles into Video…** puts the subtitles into the picture itself. You get a copy of the video, and the original isn't touched.

To move a transcript to another Mac or an iPhone with its sound, press ⌘S. That saves a .parola document, which Parola opens on either.

## Straight to another app

**Send to** delivers a transcript to Apple Notes, Bear, Notion, an Obsidian vault, or any address that takes a webhook. You set each one up once in Settings ▸ Send To. After that it's in the **Transcript** menu and when you right-click a recording.

**Send automatically**, on each destination, does it for every new transcript. When you transcribe several files at once nothing goes by itself, so you don't end up with forty notes.

Your own notes on a recording don't go along unless you turn that on for the destination. The audio never does.

## Hide names and numbers

**Hide personal data**, in the Export window, replaces names, phone numbers, mail and street addresses, card numbers, IBANs and ID numbers with placeholders like [NAME 1]. Click **Review…** to see what it found and leave some of it in.

It misses some of them. Read the text before you send it.

Once it's on, it stays on, also for Copy, Share, Print and Send to. It doesn't touch the audio, a .parola document, or what other programs read through the [`parola` command and MCP](automation.md#let-claude-or-another-program-use-it).

## What can go wrong

- **Notion refuses the page.** Check that you've shared the page with your integration in Notion. Parola only sees pages you've shared with it.
- **Apple Notes takes nothing.** The first time, macOS asks whether Parola may control Notes. If you said no, change it in System Settings ▸ Privacy & Security ▸ Automation.
- **A send failed.** Parola tries again by itself when the network or the other side was the problem. If the key or the address is wrong it stops and tells you.

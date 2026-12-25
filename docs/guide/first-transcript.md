# Your first transcript

Parola needs macOS 26 and a Mac with Apple Silicon. Download it from the [latest release](https://github.com/stefanovalloncini/Parola/releases/latest), open the disk image and drag Parola to Applications.

You can start right after you open it. The speech recognizer built into macOS does the writing until you choose another model, so you don't have to download anything first.

## From a file

1. Drag an audio or video file onto Parola's window. Two cards appear.
2. Let go on **Transcribe Now**.
3. The page opens and the lines come in with their times. If you go back to the Library meanwhile, a row at the top of the sidebar returns you to it.

**File ▸ Open Files…** (⌘O) does the same without dragging.

There is no Save button. The transcript is in your Library as soon as it's done, with a copy of the audio, and your file stays where it was.

![The Library, with recent transcripts at the top, folders under them, and the sidebar on the left](../../site/src/assets/shots/library-light.png)

## From a link

Copy the address of a video or a podcast episode and press ⌘V in Parola's window. **Transcribe Link…**, under **+** in the toolbar, does the same and takes several links at once.

A link straight to an audio or video file works at once. For YouTube and other sites Parola first asks to set up two free tools, yt-dlp and Deno, about 93 MB together. The audio comes down to your Mac and is transcribed there.

If a video already has captions, **Use Captions** takes those instead. It's quicker, but the text is only as good as the captions are.

## From your voice

Click **Record** in the toolbar, or press ⌘N, and speak. The first time, macOS asks whether Parola may use the microphone. Click **Stop** (⌘↩) when you're done.

For calls, read [Record a meeting](record-a-meeting.md).

## Several files at once

Drop them together. **Transcribe Now** opens the first one and the others wait in the Queue. **Add to Queue** puts them all there. The Queue also writes a .txt and an .srt file next to each original. Choose other formats, or none, in Settings ▸ Export ▸ Batch Export.

If each file is one speaker of the same conversation, as podcast recorders save them, choose **File ▸ New Multi-Track Transcript…** instead. You get one transcript with a name on every line.

## If the text comes out wrong

- **It's in the wrong language.** With the built-in recognizer, **Auto-detect** only tries the languages your Mac is set up for, four at most. If you recorded another one, name it: click the small waveform button at the top of the Library and pick the **Language**. Then choose **Transcript ▸ Transcribe Again**.
- **Many words are wrong.** Try a better model. Parola suggests one on a small card in the Library, and [Choose a speech model](speech-models.md) explains the differences.
- **One name is always wrong.** Add it to your [words](words-and-snippets.md).

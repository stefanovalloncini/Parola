# When something goes wrong

Find the line that sounds like your problem. If yours isn't here, [tell us](#still-stuck).

## A recording is gone

Parola writes a recording to disk while it runs, so after a crash or an empty battery most of it is usually still there.

1. Open Parola again. If something was cut short, it asks **Restore recovered recording?** Choose **Open Recording**, or **Save to Library** to look at it later.
2. Look in the Library for a recording with **(recovered)** in its name.
3. Look in **Recently Deleted** (⌘6). Whatever you deleted in the last 30 days is there.
4. If it was a dictation, look in **Dictations**. One that was cut short is marked **Interrupted**; choose **Transcribe** on it.

A recording you ended with **Discard** can't be brought back.

## No sound from the other people in a call

While you record, Parola says "No sound from the call." or "No sound from your Mac." when that side is silent for a while. Check these in order.

1. **Permission.** Open System Settings ▸ Privacy & Security ▸ Screen & System Audio Recording and see that Parola is on. If it's on and there's still no sound, see [A permission is on but doesn't work](#a-permission-is-on-but-doesnt-work).
2. **Only one app.** Turn off **Record only the meeting app's audio** in Settings ▸ Meetings. Some apps play the call through a second program that Parola then misses.
3. **The right recording.** **Microphone** records only you. Choose **System Audio** in the menu beside **Record**.

## No sound from me

- Parola says **"The microphone is silent."** Another microphone may be chosen, or yours has a mute switch. You can change it during the recording: click the microphone's name on the recording page.
- **"Microphone access is off."** Turn Parola on in System Settings ▸ Privacy & Security ▸ Microphone.
- In a meeting, check **Record my microphone in meetings** in Settings ▸ Meetings.

To test it without recording, open Settings ▸ Microphone and speak. The bars at **Input level** should move.

## A permission is on but doesn't work

This happens after Parola was replaced by another copy, for example one you built yourself. macOS still holds the permission of the old one.

Where Parola shows the missing permission, click **Reset and ask again**, then allow it in the question macOS puts up. If there's no such button, switch Parola off and on again in System Settings and reopen it.

## Dictation does nothing

1. Is **Enable dictation** on in Settings ▸ Dictation?
2. Is Parola on in System Settings ▸ Privacy & Security ▸ Accessibility? The right ⌘ key needs it.
3. Is a password field open somewhere? While it is, macOS hides the keyboard from other apps.

If the key works but no text appears, there was no field to type in. The text is on the clipboard, so click where you want it and press ⌘V. It's also in **Dictations**.

## The text is empty or makes no sense

- **It's another language.** Choose the language yourself and use **Transcript ▸ Transcribe Again**. An English-only model can't write anything else.
- **"No Speech Detected."** Play the recording. If you can hardly hear the voice, neither can the model.
- **Sentences repeat, or appear where nobody spoke.** Models do that over silence and music. Try another model, and see [How they differ](speech-models.md#how-they-differ).
- **Speakers are mixed up.** **Transcript ▸ Detect Speakers Again…** lets you say how many there were.

## A model doesn't download or load

- **"… because the network isn't reachable."** Try again later; the download goes on where it stopped. The models come from huggingface.co, which some company networks block.
- **"… because the disk is full."** Parola needs the size of the model and some room to spare. You can keep models on another disk: click **Choose…** beside **Models folder** in Settings ▸ Local Models, then restart Parola. Models you already have stay in the old folder.
- **"Its files may be damaged…"** Delete the model in Settings ▸ Local Models and download it again.
- **"Parola ran out of memory."** Close some apps, or use a smaller model.

The first run of a new model is slow, because macOS prepares it for your Mac. The next ones aren't.

## A file doesn't open

- **.mkv, .webm and .wmv** need a free program called ffmpeg. With Homebrew: `brew install ffmpeg`. Or convert the file to .mp4.
- **"The file is copy-protected."** Parola can't read bought films and music.
- **"This file has no audio track."** There is nothing to transcribe in it.
- **"Parola wasn't allowed to read…"** Turn on the folder for Parola in System Settings ▸ Privacy & Security ▸ Files & Folders.

## A link doesn't work

- **"Your yt-dlp is out of date."** Sites change often and the tool has to keep up. Click **Update yt-dlp**.
- **"The site asked to check that you're not a bot."** Turn off a VPN, try another network, or wait.
- **Private, members-only and age-restricted videos** can't be downloaded.
- **A whole channel** isn't taken. Paste single videos or a playlist.

## It's slow, or the Mac gets warm

- During a call Parola slows a long transcription down on purpose, and goes back to full speed afterward.
- Whisper models are the heaviest. For live text, choose Parakeet under **Live text model** in Settings ▸ Live Captions.
- **Detect speakers** and **Word timestamps** both add time. Leave them off if you don't need them.

## macOS won't open Parola

The first time, macOS says that Parola was downloaded from the internet and that Apple found no malicious software in it. Click **Open**.

If it says instead that Apple couldn't check Parola, or that it's damaged, delete that copy and download it again from [Parola's own page](https://github.com/stefanovalloncini/Parola/releases/latest).

## Where the files are

Everything is in your home folder, under `Library/Application Support/Parola`:

- `Library` has a .parola document for each recording, with its sound and text
- `Models` has the speech models
- `Dictation History` has your dictations

To get there, choose **Go ▸ Go to Folder…** in the Finder and type `~/Library/Application Support/Parola`. You can copy things out. Don't move or rename anything inside while Parola is open.

## Still stuck

Choose **Help ▸ Export Diagnostics…** and attach the file to [a new issue](https://github.com/stefanovalloncini/Parola/issues/new/choose). It has no transcripts in it. After a crash it also has macOS's crash reports, which contain folder names and your Mac's model, so look through it first.

For a question, use [Discussions](https://github.com/stefanovalloncini/Parola/discussions).

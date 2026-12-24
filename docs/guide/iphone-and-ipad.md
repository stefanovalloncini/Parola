# iPhone and iPad

The app for iPhone and iPad isn't in the App Store yet. If you have Xcode, you can [build it yourself](../../CONTRIBUTING.md#iphone-and-ipad). It needs iOS 26 or iPadOS 26.

## Record

Tap the red microphone. The recording goes on when you lock the phone, and the Lock Screen shows the time, the last line it heard, and buttons to pause and stop.

**Notes** opens a page to write on while it records. On an iPhone, **Pocket mode** darkens the screen and ignores touches, so nothing gets pressed in your pocket. Hold for a second to leave it.

You can start without opening the app first, from the Action Button, Control Center or the Lock Screen. Choose **Parola Record** there.

![The recording page on an iPhone, with the time and the text as it is spoken](../../site/src/assets/shots/iphone-record-light.png)

## Transcribe a file

Tap **+** in the library, or share an audio file from another app and choose Parola.

If a transcription is long, keep an eye on the battery: when it's low, iOS may stop work in the background, and Parola tells you to keep it open.

## Read and ask

Tap a time to play from there. Hold a line to copy it, star it, or name its speaker. The sparkles menu has **Summarize** and the other prompts, and beside it is Chat. Both use Apple Intelligence on the device. On an iPhone or iPad without it, such as an iPhone 12, neither is there. You can still read a summary or a chat that came with a transcript from the Mac.

## What it doesn't do

- **It doesn't sync with the Mac.** Each has its own library. To move a transcript from the Mac, save it as a .parola document (⌘S) and open that on the iPhone.
- **It can't record phone calls or other apps.** iOS doesn't allow it. For a call, use the Mac.
- **It doesn't tell speakers apart.** Names come along with transcripts from the Mac.
- **You can't correct words in it**, only on the Mac.
- **There are no folders.** Labels do that job.
- **It can't dictate into other apps.**

## Models and storage

It has fewer [speech models](speech-models.md) to choose from than the Mac, and it offers only those your iPhone or iPad has the memory for. With 6 GB of memory, as in an iPhone 12 Pro, Whisper Small is the one to take. Do the first download on Wi-Fi.

Your recordings are on the device and in its backups, nowhere else. If you delete the app, you delete them too.

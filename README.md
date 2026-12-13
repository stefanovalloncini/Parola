<p align="center">
  <img src="ParolaApp/ParolaApp/Resources/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="120" alt="Parola icon">
</p>

<h1 align="center">Parola</h1>

<p align="center">
  On-device speech-to-text for macOS: transcription, dictation and meeting recording.<br>
  A SwiftUI app, a command-line tool and an MCP server, built on one Swift package.
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="Licence: GPL-3.0"></a>
  <img src="https://img.shields.io/badge/platform-macOS%2026%20%7C%20Apple%20Silicon-lightgrey" alt="Platform: macOS 26 on Apple Silicon">
</p>

<p align="center"><a href="https://parola.stefanovalloncini.com/">parola.stefanovalloncini.com</a></p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="site/src/assets/shots/transcript-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="site/src/assets/shots/transcript-light.png">
  <img src="site/src/assets/shots/transcript-light.png" alt="Parola with a meeting transcript open: speaker names and timestamps in the middle, the library and folders in the sidebar, and the summary, chapters and action items on the right.">
</picture>

## Install

There is no release yet, so there is nothing to download. Until the first signed build is out, [build Parola from source](#build-from-source).

The first launch opens a short introduction where you pick the speech engine (Apple Speech needs no download) and grant permissions.

## What it does

- Transcribe audio and video files, links to a page or a media file, or a whole batch queue
- Record the microphone or system audio, with a prompt when a call starts in a meeting app or a browser
- Live streaming transcription with speaker labels, plus on-screen live captions
- System-wide dictation with per-app rules, snippets and voice commands
- Word-level timestamps, speaker detection, translation, and search across your library
- Export to SRT, VTT, TXT, DOCX, PDF, FCPXML, LRC and more; burn subtitles into video
- Flags and chapters while you listen: press M to flag the moment, start a chapter from any line, jump between them
- Full-screen video with the transcript as captions, translated when a translation is shown
- Summaries, chapters and chat over a transcript through Apple Intelligence, Ollama, or a cloud provider with your own key
- Read a transcript or a summary aloud with the voices built into macOS or on-device voices you download
- Send finished transcripts to a webhook, an Obsidian vault or Notion ([webhook format](docs/webhooks.md))
- Watched folders, App Intents, a `parola` CLI and an MCP server for automation
- Desktop widgets for the last transcript, a Record button and today's totals
- Managed deployment: an MDM profile can switch whole features off ([docs/deployment.md](docs/deployment.md))

The interface is in English, Italian, Spanish, French and German.

## iPhone and iPad

`ParolaiOS/` holds an iPhone and iPad app built on the same package. It records with the screen locked, transcribes files shared to it, dictates into other apps through its keyboard, and has widgets, controls and a Live Activity. It is not released yet: there is no App Store or TestFlight build, so to try it, [run it in the Simulator](#iphone-and-ipad-app).

## Privacy

Everything runs locally. Audio leaves your Mac only if you pick an online service to transcribe files with, and a transcript only goes to a cloud AI provider you connect yourself.

## Engines

Parola runs three speech engines. Each one declares what it supports, and `parola engines list` prints the same table from the code.

| Engine | Models | Translate to English | Prompt | Word timings | Speaker labels |
|---|---|---|---|---|---|
| WhisperKit | Whisper, from `tiny` to `large-v3` and `large-v3_turbo`, in Core ML | yes | yes | yes | yes |
| Parakeet, through FluidAudio | NVIDIA Parakeet TDT 0.6B v3, 25 European languages | no | no | yes | yes |
| Apple Speech | The speech recognizer in macOS 26 | no | no | yes | yes |

Whisper and Parakeet models download on first use. Apple Speech downloads nothing inside Parola: macOS installs its language assets itself.

A WhisperKit model folder of your own, such as a fine-tuned Whisper converted to Core ML, can be added with Add Model… in Settings ▸ Local Models or with `parola models add <folder>`. The folder needs `MelSpectrogram.mlmodelc`, `AudioEncoder.mlmodelc` and `TextDecoder.mlmodelc`, and the model's `tokenizer.json` and `tokenizer_config.json` unless Parola already has the tokenizer of that Whisper size from a model it downloaded. Parola copies the folder into `Added Models` in the models folder, lists it under Added by you in every model list and never goes online for it. Removing it moves the folder to the Trash.

## CLI

Release builds of the app carry the CLI at `Parola.app/Contents/Helpers/parola`, beside `parola-mcp`; a Debug build from Xcode does not. To build it on its own:

```sh
cd ParolaCore
swift build
.build/debug/parola models download openai_whisper-tiny
.build/debug/parola transcribe audio.wav --model openai_whisper-tiny --language en
```

A podcast or an interview recorded with one file per speaker comes out as one transcript with every line under its speaker:

```sh
.build/debug/parola transcribe anna.wav marco.wav --tracks --track-name Anna --track-name Marco
```

Without `--track-name`, each speaker is named after the file. The files have to start at the same moment.

Give a folder to transcribe the audio and video files directly in it, each transcript written beside its file. `--recursive` (`-r`) goes through the subfolders too, skipping hidden files, packages and linked folders. With `--output-dir` the transcripts go there instead, each at the same path it has in the folder:

```sh
.build/debug/parola transcribe ~/Recordings --recursive --output-dir ~/Transcripts -f srt
```

The export flags set what the Export window sets. `--style` picks transcript, subtitles or segments (its first format unless `-f` names another of its own), and `--timestamps`, `--end-timestamps`, `--milliseconds`, `--speaker-names`, `--caption-length`, `--html-theme`, `--grouping`, `--start-offset`, `--media-timecode`, `--frame-rate` and, with `--translate-to`, `--content` set the options. Each one left out keeps the format's usual output, and one the format doesn't read is refused:

```sh
.build/debug/parola transcribe talk.m4a -f srt --speaker-names --caption-length short -o talk.srt
.build/debug/parola transcribe talk.m4a --end-timestamps --grouping speaker-paragraphs
```

`--stream` shows the text on stderr while one file is decoded; the transcript goes to stdout or `-o` once it is done.

While a file is transcribed, stderr shows how far it has got when the file's length is known: a bar in a terminal, and a line at every 10 % when stderr is a log or a pipe. Under `--mcp` the `transcribing` events carry a `fraction` from 0 to 1.

`--save-to-library` adds the run to Parola's library as an entry with a copy of the audio, and prints the entry's id on stderr. `--folder` files it in a library folder that already exists, given as a path such as `Clients/Acme`. A file the library already holds gets a second entry unless `--skip-duplicates` skips it.

`parola app` drives the running app over its automation bridge, which Settings ▸ MCP & Automation turns on. `parola app <command> [json]` sends one command and prints the reply, and `parola app transcribe` queues files in the app and, with `--wait`, follows them until each is done:

```sh
.build/debug/parola app transcribe week1.m4a week2.m4a -l en -f srt --output-dir ~/Transcripts --wait
```

[docs/test-bridge.md](docs/test-bridge.md#from-a-shell) has the details.

To read a transcript's chapters and flags, give its library id or a `.parola` bundle:

```sh
.build/debug/parola library marks <id> --json
```

`parola --help` lists every subcommand. `transcribe` is the default; the others are `record`, `models`, `engines`, `library`, `burn`, `bench`, `open`, `diagnostics`, `mcp` and `app`.

If something goes wrong, `parola diagnostics` collects what this Mac runs and what Parola logged when it failed. It writes `Parola-Diagnostics-<date>.txt` in the current directory and prints the path. The report holds no transcript text, file names, or paths, so you can read it before you attach it to a bug report. Pass `--stdout` to print it instead of writing a file, and `--clear` to delete the recorded diagnostics once the report is out (a file a live process is still writing is spared).

## Use from Claude and other LLMs

Parola speaks MCP over stdio. Point Claude Code at the bundled CLI:

```sh
claude mcp add parola -- /Applications/Parola.app/Contents/Helpers/parola mcp
```

Then ask in plain language: "transcribe ~/Recordings/standup.m4a as SRT next to the file". Claude calls the engine directly, on device, and gets progress back while the model runs. With a source build, give the absolute path of `ParolaCore/.build/debug/parola` instead. [docs/mcp.md](docs/mcp.md) has the setup for Claude Desktop and other clients, plus the full tool reference.

## Build from source

You need macOS 26 on an Apple Silicon Mac, Xcode 27, and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
brew install xcodegen
```

The Xcode project is generated from `ParolaApp/project.yml` and is not checked in. From a clone of this repository:

```sh
cd ParolaApp
xcodegen generate
open ParolaApp.xcodeproj
```

Run the `ParolaApp` scheme. Debug builds are signed ad hoc, so you don't need an Apple developer account. Run `xcodegen generate` again whenever files are added or removed.

The engine, the CLI and the MCP server build with SwiftPM alone:

```sh
cd ParolaCore
swift build
swift test
```

### iPhone and iPad app

The iOS project is generated the same way, from `ParolaiOS/project.yml`:

```sh
cd ParolaiOS
xcodegen generate
open ParolaiOS.xcodeproj
```

Pick an iPhone or iPad Simulator and run the `ParolaiOS` scheme. If Xcode lists no iOS Simulator, download the iOS platform under Xcode → Settings → Components. The Simulator needs no developer account; running on your own device does, and [CONTRIBUTING.md](CONTRIBUTING.md#iphone-and-ipad) lists what to change.

[CONTRIBUTING.md](CONTRIBUTING.md) covers the app's test suite, the scenario tests and the website.

## Repository layout

| Folder | What it holds |
|---|---|
| `ParolaCore/` | The Swift package: engines, library, export, AI, dictation, Read Aloud, the MCP server and the `parola` CLI. No UI code. |
| `ParolaApp/` | The macOS app (SwiftUI and AppKit), its Quick Look extension, its tests, and `project.yml`. |
| `ParolaiOS/` | The iPhone and iPad app (not released yet), its keyboard, share and widget extensions, its tests, and `project.yml`. |
| `Shared/` | App-side wording and display helpers, compiled into both apps. |
| `site/` | The website, built with Astro. |
| `docs/` | Developer and integration docs. |
| `scripts/` | Build, release, test and asset scripts. |
| `bench/` | The accuracy check: public test recordings, the scorer, and the runner behind [docs/accuracy.md](docs/accuracy.md). |
| `.githooks/` | An optional pre-commit hook that runs the core tests. |

[docs/architecture.md](docs/architecture.md) explains how these fit together.

## Documentation

- [Architecture](docs/architecture.md): package targets, app layout, where tests live
- [Adding a feature](docs/adding-a-feature.md): the steps for a new user-visible feature or setting
- [MCP server](docs/mcp.md): client setup and the tool reference
- [Test bridge](docs/test-bridge.md): the local automation bridge and its commands
- [Managed deployment](docs/deployment.md): MDM keys and feature units
- [Webhooks](docs/webhooks.md): the request Parola sends
- [Accuracy](docs/accuracy.md): word error rate per model on public recordings, and how to measure it again
- [Versioning](docs/versioning.md) and [Releasing](RELEASING.md)

## Contributing

Bug reports and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Questions go to Discussions; [SUPPORT.md](SUPPORT.md) says where each kind of request belongs. Report security problems privately, as [SECURITY.md](SECURITY.md) describes. Everyone taking part follows the [code of conduct](CODE_OF_CONDUCT.md).

## Licence

[GPL-3.0](LICENSE). Copyright © 2026 Stefano Valloncini.

Contributions are accepted under the [contributor licence agreement](CLA.md).

The voice preview clips and the introduction's demo clips are computer-generated with third-party voice models and are not GPL-licensed. They carry the terms listed [beside the clips](ParolaCore/Sources/ParolaSpeech/Resources/Previews/README.md) and in [Acknowledgements.txt](ParolaApp/ParolaApp/Resources/Acknowledgements.txt).

## Acknowledgements

Parola transcribes with [WhisperKit](https://github.com/argmaxinc/WhisperKit) and [FluidAudio](https://github.com/FluidInference/FluidAudio), and updates itself with [Sparkle](https://github.com/sparkle-project/Sparkle). [Acknowledgements.txt](ParolaApp/ParolaApp/Resources/Acknowledgements.txt) lists the third-party packages, models and voices the app uses, each with its licence. The app shows the same list in its Acknowledgements window.

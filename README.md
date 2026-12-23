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
- Send finished transcripts to a webhook, an Obsidian vault, Notion, Bear or Apple Notes ([webhook format](docs/webhooks.md))
- Watched folders, App Intents, a `parola` CLI and an MCP server for automation
- Desktop widgets for the last transcript, a Record button and today's totals
- Managed deployment: an MDM profile can switch whole features off ([docs/deployment.md](docs/deployment.md))

The interface is in English, Italian, Spanish, French and German.

## iPhone and iPad

`ParolaiOS/` holds an iPhone and iPad app built on the same package. It records with the screen locked, transcribes files shared to it, dictates into other apps through its keyboard, and has widgets, controls and a Live Activity. It is not released yet: there is no App Store or TestFlight build, so to try it, [run it in the Simulator](#iphone-and-ipad-app).

## Privacy

Everything runs locally. Audio leaves your Mac only if you pick an online service to transcribe files with, and a transcript only goes to a cloud AI provider you connect yourself.

## Engines

Parola runs four speech engines. Each one declares what it supports, and `parola engines list` prints the same table from the code.

| Engine | Models | Translate to English | Prompt | Word timings | Speaker labels |
|---|---|---|---|---|---|
| WhisperKit | Whisper, from `tiny` to `large-v3` and `large-v3_turbo`, in Core ML | yes | yes | yes | yes |
| Parakeet, through FluidAudio | Parakeet TDT Ultra, a further-trained NVIDIA Parakeet TDT 0.6B v3, in 25 European languages | no | no | yes | yes |
| Apple Speech | The speech recognizer in macOS 26 | no | no | yes | yes |
| Cohere Transcribe, through FluidAudio | Cohere Transcribe 2.0 Nano, 14 languages, for files and finished recordings only | no | no | yes | yes |

Whisper, Parakeet and Cohere models download on first use. Parakeet v3 keeps working where it is already downloaded; new downloads get Ultra. Apple Speech downloads nothing inside Parola: macOS installs its language assets itself.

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

The export flags set what the Export window sets. `--style` picks transcript, subtitles or segments (its first format unless `-f` names another of its own), and `--timestamps`, `--end-timestamps`, `--milliseconds`, `--speaker-names`, `--caption-length`, `--html-theme`, `--grouping`, `--start-offset`, `--media-timecode`, `--frame-rate` and, with `--translate-to`, `--content` set the options. `--no-timestamps` and `--no-speaker-names` turn the first and the speaker names off. Each one left out keeps the format's usual output, and one the format doesn't read is refused:

```sh
.build/debug/parola transcribe talk.m4a -f srt --speaker-names --caption-length short -o talk.srt
.build/debug/parola transcribe talk.m4a --end-timestamps --grouping speaker-paragraphs
```

`--stream` shows the text on stderr while one file is decoded; the transcript goes to stdout or `-o` once it is done.

`--translate` has Whisper write English instead of the spoken language; to keep both texts, use `--translate-to`. `--word-timestamps` emits word-level timestamps in addition to segments; it is slower and only visible in `-f json`. `--prompt` is a short text that biases the decoder toward specific words, such as proper nouns and jargon. `--diarize` identifies speakers and tags each segment, which is slower and loads a second model; `--speakers` hints how many there are, and without it the diarizer detects them. `--summarise` generates a summary and chapter markers with the on-device language model, on macOS 26 and later. For a video link, `--prefer-existing-subs` downloads the existing captions instead of running Whisper. `--save <path>` also saves a `.parola` bundle (audio, transcript and manifest) to that path, `--library` names the library folder to check for duplicates and to save into (the app's library by default), and `--verbose` (`-v`) turns on verbose logging.

While a file is transcribed, stderr shows how far it has got when the file's length is known: a bar in a terminal, and a line at every 10 % when stderr is a log or a pipe. Under `--mcp` the `transcribing` events carry a `fraction` from 0 to 1.

`--save-to-library` adds the run to Parola's library as an entry with a copy of the audio, and prints the entry's id on stderr. `--folder` files it in a library folder that already exists, given as a path such as `Clients/Acme`. A file the library already holds gets a second entry unless `--skip-duplicates` skips it.

`parola app` drives the running app over its automation bridge, which Settings ▸ MCP & Automation turns on. `parola app <command> [json]` sends one command and prints the reply, and `parola app transcribe` queues files in the app and, with `--wait`, follows them until each is done:

```sh
.build/debug/parola app transcribe week1.m4a week2.m4a -l en -f srt --output-dir ~/Transcripts --wait
```

[docs/test-bridge.md](docs/test-bridge.md#from-a-shell) has the details.

The library can be read from the terminal with the app open or closed. `search` prints each entry's id, day and title with the lines that match and their times (`--json` for scripts), and takes the words, quoted phrases and tokens [the search field takes](docs/mcp.md#parola_search_library). `show` prints a transcript, `export` writes it in any export format to stdout or `-o`, and `ask` answers a question with Apple Intelligence on this Mac and lists its sources:

```sh
.build/debug/parola library search launch person:Anna after:30d
.build/debug/parola library show <id>
.build/debug/parola library export <id> --format srt -o talk.srt
.build/debug/parola ask "What did we decide about the launch?" --folder Clients/Acme
```

`parola words` and `parola snippets` list the Words list and the dictation snippets. `add` and `remove` go through the running app, which holds both lists, so its automation bridge has to be on; with Parola closed they change nothing and say so:

```sh
.build/debug/parola words add "post gress" Postgres
.build/debug/parola words remove "post gress"
.build/debug/parola snippets add "my address" "12 Main Street"
```

To read a transcript's chapters and flags, give its library id or a `.parola` bundle:

```sh
.build/debug/parola library marks <id> --json
```

`parola record` records from the microphone or from system audio, then transcribes. `--source` (`-s`) is `mic` or `system`, `mic` by default, and `--seconds` (`-d`) is how long to record; without it the recording runs until Ctrl-C. It also takes `--model`, `--language`, `--translate`, `--format`, `--output`, `--prompt`, `--verbose` and `--stream`; `--stream` writes partial transcription to stderr as audio comes in.

`parola burn <video> --output <path>` burns subtitles into a video. `--srt` is the SRT file to burn in and `--parola` is a `.parola` bundle whose transcript is rendered to SRT on the fly; give one of them, not both. `--font` sets the subtitle font (Helvetica-Bold by default) and `--font-size` its size in pixels on a 1080p frame, which other frame sizes scale (28 by default).

`parola bench` benchmarks the installed models on a corpus and prints a markdown table. `--corpus` is a directory of `.wav` files and without it a short clip is synthesised, `--models` is a comma-separated list of model variants (every installed catalog entry by default), `--language` is a language hint, and `--snapshot` is where to write a JSON snapshot, by default in `~/Library/Application Support/Parola/benchmarks`.

`parola models list` groups the models by category, and `--flat` lists them ungrouped. `parola models rm <name>` deletes a downloaded model or moves an added one to the Trash; with `--leftovers` it deletes only the unused copies of that model and keeps the one in use. The `parola library` commands and `parola ask` use the app's library unless `--library` names another folder.

`parola --help` lists every subcommand. `transcribe` is the default; the others are `record`, `models`, `engines`, `library`, `ask`, `words`, `snippets`, `burn`, `bench`, `open`, `diagnostics`, `mcp` and `app`.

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
- [Links](docs/links.md): the `parola://` links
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

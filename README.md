<p align="center">
  <img src="ParolaApp/ParolaApp/Resources/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="120" alt="Parola icon">
</p>

<h1 align="center">Parola</h1>

<p align="center">
  Turns recordings, meetings and dictation into text on your Mac.<br>
  Free and open source. <a href="https://parola.stefanovalloncini.com/">parola.stefanovalloncini.com</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="site/src/assets/shots/transcript-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="site/src/assets/shots/transcript-light.png">
  <img src="site/src/assets/shots/transcript-light.png" alt="Parola with the transcript of an interview open: speaker names and timestamps in the middle, the library and folders in the sidebar, and the summary, chapters and action items on the right.">
</picture>

## Install

Parola needs macOS 26 on a Mac with Apple Silicon. Download it from the [latest release](https://github.com/stefanovalloncini/Parola/releases/latest), open the disk image and drag Parola to Applications. Or use Homebrew:

```sh
brew install --cask stefanovalloncini/parola/parola
```

You can also [build it from source](#build-from-source).

It works right after the first launch with Apple Speech, which needs no download. Whisper, Parakeet and Cohere models can be added in Settings.

## What it does

- **Files and links.** Transcribes audio and video, one file or a whole queue, with speakers and the time of each word.
- **Recordings and meetings.** Records your microphone and the sound of a call, and writes along while people speak.
- **Dictation.** Types what you say into any app, with your own words, snippets and rules for each app.
- **Afterwards.** Search, summaries, chapters, translation and questions across your library, with Apple Intelligence, a model on your Mac, or an online service you connect.
- **Out again.** Subtitles, documents and plain text, or straight to Notion, Obsidian, Bear, Apple Notes or a webhook.

The app is in English, Italian, Spanish, French and German. An app for iPhone and iPad is in `ParolaiOS/` and isn't in the App Store yet: [what it does and doesn't do](docs/guide/iphone-and-ipad.md).

## Privacy

Everything runs on your Mac. Audio leaves it only if you choose an online service to transcribe files with. A transcript leaves it only for an AI service or a Send To destination you set up yourself, or through a program you connect, such as Claude. There is no account, and Parola sends no usage data. [More on the website](https://parola.stefanovalloncini.com/privacy/).

## In the terminal, and from other apps

```sh
parola transcribe interview.m4a -f srt -o interview.srt
```

The `parola` command comes with the app: [docs/cli.md](docs/cli.md). It is also an MCP server, so Claude Code and other programs can transcribe files and read your library: [docs/mcp.md](docs/mcp.md).

## Build from source

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen). No Apple developer account is needed.

```sh
brew install xcodegen
git clone https://github.com/stefanovalloncini/Parola.git
cd Parola/ParolaApp
xcodegen generate
open ParolaApp.xcodeproj
```

Run the `ParolaApp` scheme. [CONTRIBUTING.md](CONTRIBUTING.md) covers the tests, the iPhone and iPad app and the website.

## Documentation

- **[The guide](docs/guide/README.md)**: how to use Parola, one task per page
- [The `parola` command](docs/cli.md), [MCP server](docs/mcp.md), [`parola://` links](docs/links.md), [webhooks](docs/webhooks.md)
- [Speech engines](docs/engines.md) and [how accurate they are](docs/accuracy.md)
- [Deployment in an organization](docs/deployment.md)
- For contributors: [all the documents](docs/README.md), [architecture](docs/architecture.md), [adding a feature](docs/adding-a-feature.md), [test bridge](docs/test-bridge.md), [versioning](docs/versioning.md), [releasing](RELEASING.md)

Questions go to Discussions and faults to Issues; [SUPPORT.md](SUPPORT.md) says more. Report security problems privately, as [SECURITY.md](SECURITY.md) describes. Everyone taking part follows the [code of conduct](CODE_OF_CONDUCT.md).

## Licence

[GPL-3.0](LICENSE). Copyright © 2026 Stefano Valloncini. Contributions are accepted under the [contributor licence agreement](CLA.md).

Parola transcribes with [WhisperKit](https://github.com/argmaxinc/WhisperKit) and [FluidAudio](https://github.com/FluidInference/FluidAudio), and updates itself with [Sparkle](https://github.com/sparkle-project/Sparkle). [Acknowledgements.txt](ParolaApp/ParolaApp/Resources/Acknowledgements.txt) lists every package, model and voice with its licence. The voice samples are not under the GPL: [their terms](ParolaCore/Sources/ParolaSpeech/Resources/Previews/README.md).

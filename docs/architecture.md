# Architecture

Parola is one Swift package, `ParolaCore/`, and two apps that depend on it: the macOS app in `ParolaApp/` and an iPhone and iPad app in `ParolaiOS/`, which is not released yet. The `parola` CLI and the MCP server are executables inside the package, so they run the same engines and read the same library as the app without linking SwiftUI.

## The package

[`ParolaCore/Package.swift`](../ParolaCore/Package.swift) uses swift-tools-version 6.0, so every target builds in the Swift 6 language mode with full data-race checking.

| Target | Kind | What it owns |
|---|---|---|
| `ParolaCore` | library | The speech engines, the model catalog and downloads, audio capture and decoding, the library store and its search index, transcript clean-up, export formats, the LLM clients, Send To destinations, App Intents, diagnostics and managed configuration |
| `ParolaDictation` | library | The dictation pipeline: the coordinator, the text post-processors (capitalisation, find and replace, snippets, voice commands, self-corrections) and the dictation history store |
| `ParolaSpeech` | library | Read Aloud: the voice catalog and store, the speech renderers, audio output and Now Playing. `Resources/Previews` holds the voice preview clips |
| `ParolaLlama` | library | The llama.cpp engine behind the language models Parola downloads (`LLM/Local/` in `ParolaCore` holds their catalog and runner). Only the Mac app links it; on iOS it builds empty and never links the framework |
| `llama` | binary | llama.cpp's release xcframework, pinned by URL and checksum |
| `ParolaMCP` | library | The MCP server: JSON-RPC over stdio, the engine tools, the typed app tools, and `BridgeClient` with `AppBridge`, which talk to a running app for the server and for `parola app` |
| `parola` | executable | The CLI, on Swift Argument Parser, one file per subcommand in `Sources/parola/Commands/` |
| `parola-mcp` | executable | The same server as `parola mcp`, kept for client configs that still point at it |
| `BuildStamp` | build tool plugin | Stamps `parola` and `parola-mcp` with the build number in `ParolaApp/project.yml` and the commit they are built from, for `--version` |
| `ScenarioKit` | library | The bridge client the scenario tests drive the app with |
| `ParolaTestSupport` | library | Helpers shared by the package's tests and the app's tests, in `Tests/Support/` |

WhisperKit (with SpeakerKit) and FluidAudio are pinned to exact versions. The other dependencies are swift-clocks and, for the CLI, swift-argument-parser.

The Mac app also depends on Sparkle, which installs updates and so is pinned to an exact version in `ParolaApp/project.yml` (`exactVersion`). A build never picks up a newer release by itself: to move it, change that version and run `xcodegen generate` in `ParolaApp/`.

`Sources/ParolaCore/` is split by area: `Engine/`, `Transcription/`, `Models/`, `Audio/`, `Library/`, `Transcript/`, `Export/`, `LLM/`, `Translation/`, `Conversation/`, `Delivery/`, `ReadAloud/`, `People/`, `Vocabulary/`, `Facts/` (the numbers, times and names a rewrite has to keep), `PersonalData/` (finding names and numbers to hide, and putting them back), `LinkTools/`, `Programs/` (adding the MCP server to Claude Code, Codex and Cursor), `Intents/`, `Diagnostics/`, `Project/`, `Helper/` and `Types/`.

### Engines

`ParolaCoreBootstrap.registerBuiltInEngines()` registers four implementations of the `Transcriber` protocol in `EngineRegistry`:

| `EngineID` | Type | Built on |
|---|---|---|
| `whisperkit` | `WhisperKitTranscriber` | WhisperKit |
| `parakeet` | `ParakeetTranscriber` | FluidAudio |
| `apple-speech` | `AppleSpeechTranscriber` | Apple's Speech framework, macOS 26 and later |
| `cohere` | `CohereTranscriber` | FluidAudio, files only |

Each registration carries an `EngineCapabilities` value (languages, translation, prompt, word timings, speaker labels) and a downloader. Callers ask the registry for a `Transcriber` by `EngineID`. When a mock is installed in `MockTranscriberRegistry`, the registry hands that back instead, which is how tests and test-mode launches run without models.

A registry made with a `TranscriberHost` hands out transcribers that run somewhere else. The Mac app's file session uses `EngineHelperLink` (`Helper/`), which runs the engine in the `ParolaHelper` XPC service and streams its progress back; the app's downloaded language model goes the same way through `HelperModelEngine`. The app decodes each file into its caches folder for the helper, so the helper never opens a file the person picked. The helper exits a few seconds after it holds no job and no model: the app's own rules (Keep models loaded, the language model's idle time, memory pressure) unload the models. A crash in it fails the jobs it held. The CLI, the MCP server, dictation, live captions, a test-mode launch and the test host use registries without a host, so their engines run in their own process.

### Platforms

The package declares macOS 14 and iOS 17 as its minimums and puts newer APIs behind `#available`. A few files have `#if os(iOS)` branches, which the iPhone and iPad app builds; keep them compiling when you change the code around them. `scripts/check.sh --ios` builds the package and the app for iOS.

## The app

[`ParolaApp/project.yml`](../ParolaApp/project.yml) is the source of truth. XcodeGen turns it into `ParolaApp.xcodeproj`, which is not tracked. Its main targets:

- `ParolaApp`, the app itself (product name Parola), for macOS 26 on arm64, with `SWIFT_STRICT_CONCURRENCY: complete`.
- `ParolaQuickLook`, the Quick Look extension that previews `.parola` documents.
- `ParolaShare`, the share extension that hands audio and video files to the app.
- `ParolaHelper`, an XPC service in `Contents/XPCServices` that runs file transcription and the downloaded language model, so their memory goes back to the system after a job and a crash in them leaves the app running. `main.swift` hands the connection to `EngineHelperListener` in the core.
- `ParolaWidgets`, the desktop widgets. The app writes a snapshot for them (`DesktopWidgetSnapshot` in the core) into the App Group container `<Team ID>.app.parola.shared`. A build signed to run locally has no Team ID, so neither side opens the container and the widgets only offer to open Parola.
- `ParolaAppTests`, the app's tests, hosted inside `Parola.app`.

There are three build configurations. `Debug` and `Release` build Parola. `Dev` builds Parola Dev, which has its own bundle id, Application Support folder, defaults domain, keychain services and URL scheme, so it never reads or writes what an installed Parola keeps.

Inside `ParolaApp/ParolaApp/`:

| Path | What it holds |
|---|---|
| `ParolaApp.swift`, `AppDelegate.swift` | The SwiftUI `App` and the AppKit delegate |
| `ParolaLink.swift` | Reads a `parola://` link into the thing it asks for ([docs/links.md](links.md)); `handleParolaOpen` in `ParolaApp.swift` acts on it |
| `AppBootstrap.swift` | Decides between a normal launch, a `--test-mode` launch and the unit-test host, and which library, models folder and defaults suite each one gets |
| `AppModel.swift`, `AppModel+*.swift` | `AppModel`, a `@MainActor @Observable final class` that wires the app together and still holds most of the state and actions the views and the bridge call. New features keep their own state in their own types, which `AppModel` holds by reference: `ReadAloudController`, `DictationController`, `LinkToolsController` and `WatchedFoldersStore` are examples. The older areas in the `AppModel+*.swift` extensions move out one at a time |
| `OffMain.swift` | `OffMain.io`, which runs blocking Foundation work on a GCD queue and not on the Swift pool |
| `Settings/` | `SettingKey`, every persisted setting with its default and the pane that shows it, and `UserSettings`, which holds the values and which `AppModel` reaches as `settings` |
| `DesignSystem*.swift`, `Theme.swift` | Spacing, type and colour tokens (`DS`) |
| `Bridge/` | The automation bridge: `ParolaAutomationServer.swift` listens, `Commands/` holds the commands in one file per area, and `AutomationConsent.swift` asks the person at the Mac before a command records audio or uses a file the caller names, and before a link starts a recording |
| `Views/` | SwiftUI views, in subfolders by area (`Transcript/`, `Library/`, `Settings/`, `Sidebar/`, `Recording/`, `Export/` and others) plus files at the top level |
| `Dictation/` | Global hotkeys, text insertion into other apps, the dictation HUD |
| `Recording/`, `Meetings/`, `Live/` | Recording sessions, call detection, live captions |
| `Runs/` | `LiveRun`, a transcription under way as the page shows it, with the words it has so far, and `RunStatus`, what it says about itself |
| `Tips/` | The one-time pointers that hang off newer controls: `TipRules` says when one may come up, `TipCenter` runs a window's tips against the ledger of those seen, and `TipPopover.swift` draws them |
| `ReadAloud/`, `Translation/` | The app side of Read Aloud and transcript translation |
| `Library/` | The shortcut tiles in the sidebar and on the Library page, watched folders, `AudioRemovalController`, which deletes a new transcript's audio a day after it lands when Keep only the transcript is on, `AudioRetentionController`, which deletes audio once it is as old as the days picked under Delete audio after, and `LabelsController`, which holds the labels' colours and makes every edit to what an entry is labelled with |
| `Export/` | `BurnController`, which burns the open transcript into a video as hard subtitles |
| `Notes/` | `EntryNotes`, one entry's notes as its Notes tab edits them; the notes of a running take sit in its `RecordingSession` |
| `Delivery/` | `DeliveryController`, which sends a transcript to the Send To destinations, keeps their list and the queue behind it, and says how the last send went |
| `Reminders/` | `TaskReminders`, which adds a transcript's action items to Apple Reminders and finds the ones it added before, `ReminderStore`, its way to EventKit, and `DueDay`, which reads "Friday" or "2 March" as a day only when it can be one |
| `Rules/` | `RuleListsController`, which holds the word list, the ignored phrases and the snippets, term pack import and export, and the words learned from a fix |
| `People/` | `PeopleController`, which holds the people directory and who is "me", assigns the open transcript's speakers to people, renames, merges and deletes a person with undo, keeps their photos, and opens the People sheet |
| `PersonalData/` | `PersonalDataHider`, which hides personal data in what is exported, copied, shared or sent, and the sheet that reviews what was found |
| `Downloads/` | `ModelDownload`, the model Parola suggests and the downloads of speech models |
| `Links/` | Link tools: `LinkToolsController` (finding, setting up and updating yt-dlp and Deno) and the Homebrew updater |
| `Introduction/`, `WhatsNew/` | The first-run introduction, and the page that says once after an update what is new |
| `Windows/`, `Notifications/`, `AutoUpdate/` | Window management, system notifications, Sparkle |
| `Resources/` | The asset catalog, the string catalogs (English, Italian, Spanish, French and German), `Acknowledgements.txt`, the introduction's demo clips |

## The iPhone and iPad app

[`ParolaiOS/project.yml`](../ParolaiOS/project.yml) generates `ParolaiOS.xcodeproj`, which is not tracked either. Every target is for iOS 26, iPhone and iPad, with `SWIFT_STRICT_CONCURRENCY: complete`:

- `ParolaiOS`, the app (product name Parola). Its sources are `../Shared`, `SharediOS/` and `ParolaiOS/`.
- `ParolaiOSKeyboard`, a keyboard extension that dictates through the app. It is left out of the app for now: set `PAROLA_KEYBOARD` to `YES` in `ParolaiOS/project.yml` to have it and what belongs to it.
- `ParolaiOSShare`, a share extension for audio and video files.
- `ParolaiOSWidgets`, the widgets, the Control Center controls and the recording Live Activity.
- `ParolaiOSTests`, unit tests hosted inside the app, and `ParolaiOSUITests`, UI tests in a scheme of their own that run against a made-up library.

`ParolaiOS/ParolaiOS/` follows the Mac app's layout on a smaller scale: `AppModel.swift` and its `AppModel+*.swift` extensions, `Views/`, `Settings/`, `Transcription/` (recording, file runs, background continuation, crash-safe takes), `Notes/` (`NotesDraft`, the notes of a running take and then of its entry), `Library/` (`LibraryLabels`), `Playback/` and `Onboarding/`.

`SharediOS/` holds the code the app shares with its extensions. They pass data through the App Group `group.app.parola.shared`:

- The keyboard and the app exchange a request and its text as JSON files in the group, and signal each other with Darwin notifications (`DictationHandshake.swift`).
- The share extension copies each file into an inbox folder in the group (`ShareInbox.swift`); the app imports it the next time it is open.
- The app writes a library snapshot for the widgets (`WidgetSnapshot` in the core) and the recording state the widgets and controls read (`RecordingActivityAttributes.swift`). The controls' intents run in the app's process.

## Core or app

Code that works without a window goes in the package: engines, storage, formats, pipelines, and anything the CLI or the MCP server also needs. Windows, views, menus and the AppKit glue (global hotkeys, text insertion, the status item, Sparkle) stay in the app.

- The `ParolaCore` target imports neither SwiftUI nor AppKit. The package imports AppKit in two files, `ParolaMCP/AppLauncher.swift` and the CLI's `parola/Commands/App.swift`, each behind `#if canImport(AppKit)`: the first launches the app, the second checks whether it is running.
- The core defaults to structs and enums. Actors hold state that lives across `await`s (`EngineRegistry` is one). Classes are the exception: lock-guarded state shared between threads, and objects a framework asks for, such as delegates.
- Every `@unchecked Sendable` has a comment next to it saying why it is safe. `@preconcurrency import` is used only for WhisperKit, SpeakerKit and FluidAudio.
- Errors thrown by the core carry English text, which the CLI and the MCP server show as they are. The app words them for people in `Shared/FailureText.swift`.
- The engine seams have mocks in the core, such as `MockTranscriberRegistry`, `MockLanguageModelStore` and `MockAudioSourceRegistry`. Tests install them directly; a test-mode app installs them through the bridge's mock commands.
- The host of the Mac app's tests refuses the real microphone, the Mac's audio (`LiveAudioSourceFactory`) and real downloads (`RealDownloads`). A test that starts a transcription waits for its end, or the run goes on without its mock and fails there.

## Trimming an entry's audio

Trim Audio rewrites an entry's audio and every time stored with it, so it never edits a bundle in place. `LibraryStore.trim` (`Library/LibraryStore+Trim.swift`) renders the new audio into `<library>/.trim/<run>/`, outside any `.parola` bundle, and then, in the entry's mutation turn and without suspending: clones the bundle into Recently Deleted with `replacedBy` set and not yet committed, builds the trimmed bundle in `.trim/`, and swaps it with the live one in a single `renamex_np(RENAME_SWAP)`. The live bundle is always wholly old or wholly new, and the original is in Recently Deleted before the live one changes. At launch the owner calls `finishInterruptedReplacements()` before anything else reads the library: a pending copy whose entry now carries a different `contentID` is dropped, any other is kept and committed, and `.trim/` is emptied. Undo, redo and Restore Original go through the same steps in `restoreReplacedContent`. Every file the swap brings in is flushed with `F_FULLFSYNC` first; that the copy is listed before the swap across a power cut rests on APFS committing metadata changes in order. The time map and what follows it (words, lines, flags, chapters, translations) are pure functions in `Transcript/TrimPlan.swift` and `Transcript/TranscriptTrim.swift`, and `Audio/AudioTrim.swift` cuts the file: PCM stays PCM, FLAC and ALAC become ALAC, and compressed audio is encoded once as AAC.

A recording with video goes through `Audio/VideoTrim.swift`. Its check refuses what the render can't write back as it was: a codec other than H.264 or 4:2:0 HEVC, a file other than `.mov`, `.mp4` or `.m4v`, protected media, a second picture track, transparency, subtitle, caption or chapter tracks, other tracks it would drop, pixels that aren't square or interlaced fields, and sound that isn't one stretch running alongside the picture from the movie's start. `VideoFrames` reads the frame times from the sample table, on the movie's timeline. A cut stays where it was asked, on the picture's nearest tick, so the picture, the sound and the transcript are cut at the same instant; a frame that a cut starts or ends inside is written once, for the part of its time that is kept, so a slide held for minutes shows up to the cut and again after the join. The sheet rounds cuts the same way, and as it opens it runs the same checks (`LibraryStore.checkTrim`), so a file no cut could trim says why before any cut is drawn. The render (`Audio/VideoTrim+Render.swift`) decodes the kept frames, one `AVAssetReader` per kept run, gives each its new time in the track's own timescale, and encodes them again with the source's codec, size, colour and average bit rate. The sound is cut by the same loop as an audio trim and encoded by the same `AVAssetWriter`, and one loop feeds whichever input is ready. A cut at the ends moves a `.mov`'s timecode on; a cut in the middle drops it. The written movie must hold exactly the kept frames, with none stored behind its edits, or the trim is refused. The render waits for the writer on a dispatch thread, not on the Swift pool, which the writer needs to finish its file. Video is trimmed only on a volume that clones, and a bundle with a picture is never copied when a clone fails, for a trim or a restore, since copying gigabytes would hold the library for minutes.

## Shared/

`Shared/` holds app-side code that sits between the core and the views, such as the app's wording for core failures (`FailureText.swift`), the view that draws a model's Markdown (`MarkdownView.swift`), library row and date formatting, language names, the brand palette, the colors of folders and labels, the waveform history and the model residency coordinator.

It is not a package target. Both `project.yml` files list `../Shared` among the app target's sources, so its types are internal to each app module and its `String(localized:)` strings go into that app's string catalog with the rest of its text. That keeps UI wording and SwiftUI out of the core. No file in it imports AppKit; platform differences sit behind `#if os(macOS)`.

## Tests

The package and both apps use Swift Testing (`import Testing`); only the iPhone and iPad UI tests use XCTest.

| Suite | Where | How to run | Notes |
|---|---|---|---|
| Core | `ParolaCore/Tests/`: `ParolaCoreTests` (which also covers `ParolaDictation` and keeps its golden files under `Resources/`), `ParolaCLITests`, `ParolaSpeechTests`, `ParolaMCPTests`, `ParolaLlamaTests` | `swift test` in `ParolaCore/` | about 5,000 tests in under half a minute once built |
| App | `ParolaApp/ParolaAppTests/` | `xcodebuild … test` or ⌘U in Xcode | about 11 min |
| Scenarios | `ParolaCore/Tests/ScenarioTests/` | `scripts/scenarios.sh` | skipped by a plain `swift test` |
| iPhone and iPad | `ParolaiOS/ParolaiOSTests/` | `scripts/check.sh --ios`, or ⌘U in Xcode on a Simulator | about 350 tests in under a minute once built; needs developer mode on |
| CLI smoke test | `scripts/smoke.sh` | `scripts/smoke.sh` | downloads `openai_whisper-tiny` on its first run |
| Website | `site/tests/` | `pnpm gate` in `site/` | Playwright, after the type check, lint and build |

The app's test host gets a defaults suite of its own, and a library and models folder under the temporary directory (`TestHostSandbox.swift`), so the suite never touches your library or settings. The scenario tests run only when `PAROLA_RUN_SCENARIOS=1` is set: `scripts/scenarios.sh` sets it after it builds the app and launches it in test mode against a throwaway library, defaults domain and home folder under `/tmp`.

`scripts/check.sh` runs the core, app and scenario suites and the bench's Python tests in one go, and fails when a suite runs fewer tests than `scripts/test-baseline.txt` records. With `--ios` it also builds the iPhone and iPad app and its tests for the Simulator. [CONTRIBUTING.md](../CONTRIBUTING.md#run-the-tests) has the exact commands.

## The test bridge

When the `automationBridgeEnabled` setting is on (the default in Debug, off in Release), the app listens on a loopback TCP port for one-line JSON commands that run against the same `AppModel` the views use; the MCP server's app tools and the scenario tests drive the app through it. A Debug build launched with `--test-mode` also gets a sandboxed library and settings and the test-only commands, such as the ones that install mock engines; [test-bridge.md](test-bridge.md) has the protocol, the security model and every command.

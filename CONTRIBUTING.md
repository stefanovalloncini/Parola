# Contributing

Bug reports and pull requests are welcome. For anything larger than a small fix, open an issue first so we can agree on the approach before you write the code.

- Questions and ideas go to Discussions. [SUPPORT.md](SUPPORT.md) says where each kind of request belongs.
- For a bug, use the bug report form and attach a diagnostics report: Help → Export Diagnostics… in the app, or `parola diagnostics` in a terminal. It holds no transcript text or file names. After a crash, the one from the app also has macOS's crash reports, which hold file paths and your Mac's model.
- Security problems go through private reporting, never a public issue. See [SECURITY.md](SECURITY.md).
- Everyone taking part follows the [code of conduct](CODE_OF_CONDUCT.md).

## Where to start

Read [docs/architecture.md](docs/architecture.md) for how the package and the app fit together, and [docs/adding-a-feature.md](docs/adding-a-feature.md) for the steps a user-visible feature or a new setting takes.

| To change | Look in |
|---|---|
| An engine or the model list | `ParolaCore/Sources/ParolaCore/Engine/`, `Transcription/`, `Models/ModelCatalog.swift` |
| An export format | `ParolaCore/Sources/ParolaCore/Export/` |
| How dictated text is cleaned up | `ParolaCore/Sources/ParolaDictation/` |
| A CLI subcommand | `ParolaCore/Sources/parola/Commands/` |
| An MCP tool | `ParolaCore/Sources/ParolaMCP/` ([docs/mcp.md](docs/mcp.md)) |
| A view | `ParolaApp/ParolaApp/Views/` |
| App state and actions | The area's own type where it has one (`ParolaApp/ParolaApp/Settings/UserSettings.swift`, `ParolaApp/ParolaApp/Links/LinkToolsController.swift`), otherwise `ParolaApp/ParolaApp/AppModel+<Area>.swift`. A new feature gets its own type ([docs/adding-a-feature.md](docs/adding-a-feature.md)) |
| A setting | `ParolaApp/ParolaApp/Settings/SettingKey.swift` |
| A bridge command | `ParolaApp/ParolaApp/Bridge/Commands/` ([docs/test-bridge.md](docs/test-bridge.md)) |
| The app's wording for a core error | `Shared/FailureText.swift` |
| The iPhone and iPad app | `ParolaiOS/` ([docs/architecture.md](docs/architecture.md#the-iphone-and-ipad-app)) |
| The guide for people who use Parola | `docs/guide/`, which the website shows under `/guide/` |
| The website | `site/` ([site/README.md](site/README.md)) |

## Setup

You need macOS 26 on an Apple Silicon Mac, Xcode 27, and XcodeGen:

```sh
brew install xcodegen
cd ParolaApp
xcodegen generate
open ParolaApp.xcodeproj
```

The Xcode project is generated from `ParolaApp/project.yml` and is not tracked. Run `xcodegen generate` again after you add, move or delete a file, or after pulling a change that does: until you do, a new test file is not in the project and its tests don't run.

A Debug build is Parola and uses the same library and settings as an installed copy. To keep them apart, run the `Dev` configuration instead (in Xcode: Product → Scheme → Edit Scheme → Run → Build Configuration). It builds Parola Dev, with its own library, settings, keychain items and URL scheme.

The repository has an optional pre-commit hook. Turn it on with:

```sh
git config core.hooksPath .githooks
```

When a commit stages Swift files, the hook runs `scripts/check.sh --quick`, which builds `ParolaCore` and runs its tests, leaving out the slow memory footprint suite. `git commit --no-verify` skips it once.

### iPhone and iPad

The iOS app has its own generated project. To build the app and its tests for the Simulator from a terminal:

```sh
cd ParolaiOS
xcodegen generate
xcodebuild -project ParolaiOS.xcodeproj -scheme ParolaiOS -destination 'generic/platform=iOS Simulator' build-for-testing
```

In Xcode, pick a Simulator and run the `ParolaiOS` scheme; ⌘U runs the unit tests. The `ParolaiOSUITests` scheme holds a few UI tests that drive the app against a made-up library. Run them on an iPad Simulator too: its sidebar, search included, is built differently.

The Simulator needs no developer account. To run on your own iPhone or iPad you need your own team, bundle ids and App Group, and as with the Mac's team ID in [RELEASING.md](RELEASING.md), keep them in a local copy and out of your commits:

- set `DEVELOPMENT_TEAM` in `ParolaiOS/project.yml` to your team ID;
- change the `app.parola.ParolaiOS` bundle ids of the app and its three extensions to a prefix you own;
- register an App Group and put its id wherever the tree has `group.app.parola.shared`: the four `.entitlements` files under `ParolaiOS/`, three files in `ParolaiOS/SharediOS/` and `WidgetSnapshot.swift` in the core.

Then run `xcodegen generate` again.

## Translations

Both apps come in English, Italian, Spanish, French and German. The Spanish, French and German texts still need to be read by someone who speaks the language natively, and you don't have to write code for that.

If something sounds wrong, start a [discussion](https://github.com/stefanovalloncini/Parola/discussions) with the text as it is and how you would say it. You can also change it yourself in `ParolaApp/ParolaApp/Resources/Localizable.xcstrings`, or `ParolaiOS/ParolaiOS/Resources/Localizable.xcstrings` for the iPhone and iPad, and open a pull request. Xcode shows these files as a table, with one column for each language's text.

## Run the tests

`scripts/check.sh` runs what a pull request has to pass. It regenerates the Xcode project, builds `ParolaCore` and runs its tests, then builds the app and runs the app suite, and ends with the mock scenarios and the bench's Python tests. It stops at the first step that fails and says where the full log is. A full run takes about 15 minutes, most of it the app suite. `--quick` runs only the core and takes about a minute once the package is built.

`--ios` adds a step that builds the core for iOS, then generates the iPhone and iPad project, builds the app and its tests for the Simulator, and runs the unit tests on the first iPhone of the newest iOS runtime installed. Developer mode has to be on, or a Simulator test launch waits at a password prompt: turn it on once with `sudo DevToolsSecurity -enable`. The step checks that and picks the Simulator before it builds anything, so a Mac that can't run the tests stops it at once and says why. A test launch still running after 10 minutes (`IOS_TESTS_TIME_LIMIT` sets the seconds) fails the step with a line saying the launch stalled.

```sh
scripts/check.sh
scripts/check.sh --quick
scripts/check.sh --only core,app --suites "InterfaceLanguagesTests"
```

A step also fails on a compiler warning in Parola's sources, and when it runs fewer tests than `scripts/test-baseline.txt` records. The second catches tests that stop running without failing, such as a suite switched off by mistake. If you removed tests on purpose, run `scripts/check.sh --update-baseline` and commit the file with your change. `scripts/check.sh --help` lists the steps and options.

To run one suite on its own, the plain commands work too. In `ParolaCore/`, `swift test` runs the core suite (about 5,000 tests in under half a minute once built) and `swift test --filter LibrarySearchIndexTests` runs a single suite. The app suite runs from Xcode with ⌘U, or:

```sh
cd ParolaApp
xcodegen generate
xcodebuild -project ParolaApp.xcodeproj -scheme ParolaApp -configuration Debug -destination 'platform=macOS' test
```

Add `-only-testing:ParolaAppTests/<SuiteName>` to that command for a single app suite.

Two scripts drive the real binaries. `scripts/scenarios.sh` builds the app, launches it in test mode against a throwaway library under `/tmp`, and runs the bridge-driven `ScenarioTests` against it; `check.sh` runs it with `--mock`. `scripts/smoke.sh` speaks a sentence with `say`, transcribes it with the CLI and checks the words; its first run downloads `openai_whisper-tiny` (about 75 MB), so `check.sh` leaves it out.

For the website you need Node 22.12 or later and pnpm. In `site/`, run `pnpm install`, then `pnpm gate`, which runs the type check, lint, formatting, the build and the Playwright tests.

On a pull request GitHub runs the core suite and the bench's Python tests, and the website checks if it touches `site/` or `docs/guide/`. The iPhone suite runs there once a night, on `main` only, and the Mac app suite only when the maintainer starts it, so run `scripts/check.sh` on your Mac before you open one. GitHub has few machines with Xcode 27: a job that ends with "not acquired by Runner" never started, and says nothing about your change.

## What the tests don't check

The suites run against fakes: scripted audio input and canned transcripts. Nothing automatic records from a real microphone or captures another app's sound, and nothing notices when Bluetooth headphones change the input in the middle of a take. A test run never meets a macOS permission prompt, and no test downloads a speech model or transcribes with a real one. Debug builds are signed ad hoc, so the Share extension and updates through Sparkle are only checked once a signed Release build exists. No test looks at the app either: a view can pass every suite and still be clipped. Before each release the maintainer goes through [the checklist in RELEASING.md](RELEASING.md#before-a-release) with a signed build; if your change touches one of these areas, say in the pull request what you tried by hand.

The iPhone and iPad app has even less: its unit tests run on GitHub only at night, and its keyboard, share extension, widgets and Live Activity are only checked by hand on a device.

## House style

- No comments by default. A good name is the documentation. Write a comment only when the code is correct but surprising, or works around a bug outside Parola (link or quote it), and keep it to one line. Don't narrate what the code does, and don't explain why the change was made: that belongs in the pull request.
- Public types and functions in `ParolaCore` get a short doc comment.
- The `ParolaCore` target never imports SwiftUI or AppKit.
- Strict concurrency is on. An `@unchecked Sendable` needs a one-line comment saying why it is safe. Keep `@preconcurrency import` for the third-party engine modules.
- In the core, use structs and enums by default, and actors for state that lives across `await`s.
- Text shown in the app goes through the string catalog. Both apps ship in English, Italian, Spanish, French and German, and a test fails when a string lacks one of them; if you can't write a translation, say so in the pull request. The iPhone and iPad app has a catalog in each target.

## Commits

Write the subject as one line of about 50 characters, in the imperative, with no trailing period: `Redesign Recently Deleted around retention time`. A body is rarely needed.

A commit that adds a feature, or removes or renames something people depend on, gets a `Release: minor` or `Release: major` trailer after a blank line. [docs/versioning.md](docs/versioning.md) explains how `scripts/bump.sh` reads it. If you're unsure which applies, say so in the pull request. A change users would notice also adds a line to the `## Unreleased` section of `CHANGELOG.md`.

## Pull requests

Before you open one, check that:

- it makes one change, and the description says what and why;
- a bug fix comes with a test that fails without the fix, and a feature with tests for what it does;
- `scripts/check.sh` passes on your Mac, with `--ios` if you changed `ParolaiOS/`, `Shared/` or the package;
- the `ParolaCore` target still has no `import SwiftUI` or `import AppKit`;
- new text in the app is in the string catalog.

## Licence of contributions

Parola is licensed under the [GPL-3.0](LICENSE). By opening a pull request you confirm that you wrote the change or have the right to submit it, and you agree that:

- your contribution is licensed under the GPL-3.0, and
- Stefano Valloncini may also distribute it under other terms, for example in an App Store build.

The CLA check on your first pull request records this agreement against your GitHub account; the full terms are in [CLA.md](CLA.md).

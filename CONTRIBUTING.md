# Contributing

Bug reports and pull requests are welcome. For anything larger than a small fix, open an issue first so we can agree on the approach before you write the code.

- Questions and ideas go to Discussions. [SUPPORT.md](SUPPORT.md) says where each kind of request belongs.
- For a bug, use the bug report form and attach a diagnostics report: Help → Export Diagnostics… in the app, or `parola diagnostics` in a terminal. It holds no transcript text, file names or paths.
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
| App state and actions | `ParolaApp/ParolaApp/AppModel+<Area>.swift` |
| A setting | `ParolaApp/ParolaApp/SettingKey.swift` |
| A bridge command | `ParolaApp/ParolaApp/Bridge/Commands/` ([docs/test-bridge.md](docs/test-bridge.md)) |
| The app's wording for a core error | `Shared/FailureText.swift` |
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

When a commit stages Swift files, the hook builds the core tests and runs `swift test` in `ParolaCore/`, leaving out the memory footprint suite. `git commit --no-verify` skips it once.

## Run the tests

The core suite runs about 4,000 tests in under half a minute once the package is built:

```sh
cd ParolaCore
swift test
```

`swift test --filter LibrarySearchIndexTests` runs a single suite. The app suite takes about 13 minutes. Run it from Xcode with ⌘U, or:

```sh
cd ParolaApp
xcodegen generate
xcodebuild -project ParolaApp.xcodeproj -scheme ParolaApp -configuration Debug -destination 'platform=macOS' test
```

Two scripts drive the real binaries. `scripts/scenarios.sh` builds the app, launches it in test mode against a throwaway library under `/tmp`, and runs the bridge-driven `ScenarioTests` against it. `scripts/smoke.sh` speaks a sentence with `say`, transcribes it with the CLI and checks the words; its first run downloads `openai_whisper-tiny` (about 75 MB).

For the website you need Node 22.12 or later and pnpm. In `site/`, run `pnpm install`, then `pnpm gate`, which runs the type check, lint, formatting, the build and the Playwright tests.

Pull requests that touch `site/` run the website checks on GitHub. The Swift suites don't run on pull requests yet, because GitHub's hosted runners don't have Xcode 27, so run them on your Mac before you open one.

## House style

- No comments by default. A good name is the documentation. Write a comment only when the code is correct but surprising, or works around a bug outside Parola (link or quote it), and keep it to one line. Don't narrate what the code does, and don't explain why the change was made: that belongs in the pull request.
- Public types and functions in `ParolaCore` get a short doc comment.
- The `ParolaCore` target never imports SwiftUI or AppKit.
- Strict concurrency is on. An `@unchecked Sendable` needs a one-line comment saying why it is safe. Keep `@preconcurrency import` for the third-party engine modules.
- In the core, use structs and enums by default, and actors for state that lives across `await`s.
- Text shown in the app goes through the string catalog. The app ships in English and Italian; if you can't write the Italian, say so in the pull request.

## Commits

Write the subject as one line of about 50 characters, in the imperative, with no trailing period: `Redesign Recently Deleted around retention time`. A body is rarely needed.

A commit that adds a feature, or removes or renames something people depend on, gets a `Release: minor` or `Release: major` trailer after a blank line. [docs/versioning.md](docs/versioning.md) explains how `scripts/bump.sh` reads it. If you're unsure which applies, say so in the pull request.

## Pull requests

Before you open one, check that:

- it makes one change, and the description says what and why;
- a bug fix comes with a test that fails without the fix, and a feature with tests for what it does;
- `swift test` passes in `ParolaCore/`, and the app suite passes if you touched `ParolaApp/` or `Shared/`;
- the `ParolaCore` target still has no `import SwiftUI` or `import AppKit`;
- new text in the app is in the string catalog.

## Licence of contributions

Parola is licensed under the [GPL-3.0](LICENSE). By opening a pull request you confirm that you wrote the change or have the right to submit it, and you agree that:

- your contribution is licensed under the GPL-3.0, and
- Stefano Valloncini may also distribute it under other terms, for example in an App Store build.

The CLA check on your first pull request records this agreement against your GitHub account; the full terms are in [CLA.md](CLA.md).

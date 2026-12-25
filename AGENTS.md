# Working on Parola

[CONTRIBUTING.md](CONTRIBUTING.md) covers setup, tests and pull requests, and has a table of where each kind of change goes. This file lists what is easy to miss.

Before you add a feature or a setting, read [docs/adding-a-feature.md](docs/adding-a-feature.md). For anything larger than a small fix, agree on the approach in an issue before writing code.

## Checks

| After a change to | Run |
|---|---|
| `ParolaCore/` | `scripts/check.sh --quick` |
| One area of the Mac app | `scripts/check.sh --only project,app --suites "FirstTests SecondTests"` |
| `ParolaiOS/`, `Shared/` or the package | `scripts/check.sh --ios` before the pull request |
| `site/` or `docs/guide/` | `pnpm gate` in `site/` |
| Anything else, before a pull request | `scripts/check.sh` (15 minutes or more) |

- On a pull request GitHub runs the core suite, the bench's tests and the website's checks. The Mac app and iPhone suites run only on your Mac.
- A compiler warning in Parola's sources fails the check.
- A step fails when it runs fewer tests than `scripts/test-baseline.txt` records. Use `--update-baseline` only when you removed tests on purpose.
- The suites use scripted audio and canned transcripts. If a change touches the microphone, another app's sound, permissions or a real speech model, say in the pull request what you tried by hand and what you didn't.

## Project and builds

- The Xcode projects are generated and untracked. Edit `ParolaApp/project.yml` or `ParolaiOS/project.yml`, never the `.xcodeproj`.
- Run `xcodegen generate` in the app's folder after you add, move or delete a file. Until then a new test file isn't in the project, and its tests don't run or fail.
- A plain Debug build opens the same library and settings as the installed app. Launch the `Dev` configuration, or a Debug build with `--test-mode`, so you don't change someone's real recordings.

## Code

- The `ParolaCore` target never imports SwiftUI or AppKit.
- The package also builds for iOS. Keep its `#if os(iOS)` code compiling.
- Add no stored property to `AppModel` and no `AppModel+X.swift` file. A feature gets its own type, and `AppModel` holds one `let` to it.
- Strict concurrency is on. An `@unchecked Sendable` needs a one-line comment saying why it is safe. `@preconcurrency import` is only for the third-party engine modules.
- Write no comments by default. Add one line when code is correct but surprising, or works around an outside bug, with a link to it. Don't narrate the code or explain why the change was made.
- Public types and functions in `ParolaCore` get a short doc comment.

## Text in the app

- Every string goes in its target's string catalog, in English, Italian, Spanish, French and German. If you aren't sure of a translation, say so in the pull request.
- Use plain verbs and short sentences, with no marketing words: "Downloads the model", not "Seamlessly delivers the model".

## Commits

- The subject is one imperative line of about 50 characters with no trailing period. Leave out the body.
- The only trailer is `Release: minor` for a new feature, or `Release: major` when something people depend on is removed or renamed. Most commits have none. See [docs/versioning.md](docs/versioning.md).
- A change users would notice adds a line under `## Unreleased` in `CHANGELOG.md`, in the same commit.
- A new feature also gets its line in `docs/guide/features.md`, which the website shows.
- Keep plans, notes and review write-ups out of the repository.

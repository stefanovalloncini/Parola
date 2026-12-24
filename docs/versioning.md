# Versioning

Parola uses semantic versioning. One version string covers the app, the CLI, and
the MCP server — they ship together, so they never diverge.

The iPhone and iPad app carries the same version. `bump.sh` writes it into
`ParolaiOS/project.yml` beside the Mac's, and the release workflow rejects a tag
that any `project.yml` disagrees with.

The App Store asks two things of these numbers: a version higher than the last one it approved, and a build
number it hasn't seen for that version. `bump.sh` gives both. If an upload has to be repeated for the same version,
archive a later commit with `CURRENT_PROJECT_VERSION=$(git rev-list --count HEAD)` on the `xcodebuild` line and leave
`project.yml` alone. The Mac's build number is then lower than the iPhone's, which nothing compares; the next release
passes both.

## Where the numbers live

| Number | Source | Looks like |
|---|---|---|
| Marketing version | `ParolaCore/Sources/ParolaCore/Parola.swift` (`Parola.version`), mirrored into `MARKETING_VERSION` in both `project.yml` files | `0.2.0` |
| Build number | `CURRENT_PROJECT_VERSION` in both `project.yml` files | `1181` |

The build number is the commit count at release time, so it always rises and
never needs a decision. `scripts/bump.sh` writes both; nothing else should.

The marketing version reaches users through the About window
(`AboutInfo.versionString`, which renders `0.2.0 (1181)`), the `appVersion`
field the MCP bridge reports, and `parola --version` and `parola-mcp --version`,
which add the build number and the commit the tool was built from:
`0.2.0 (build 1181, commit 05b916d, 2026-12-08)`. The `BuildStamp` plugin in
`ParolaCore` writes these at build time, so `swift build`, the app's Release
build and `scripts/release.sh` all get them; outside a git checkout the commit
reads `unknown`. When the app in /Applications (or the app a `parola` sits
inside) is a newer build than the tool, `parola` says so in one line on stderr,
except under `--mcp` and `parola mcp`.

## Choosing the next version

`bump.sh` reads the commits since the last tag and picks the level itself:

```sh
scripts/bump.sh --dry-run     # show what it would do
scripts/bump.sh               # derive, confirm, build, test, commit, tag
```

Default is a patch bump. To ask for more, add a `Release:` trailer to the commit
that earns it — the subject line stays exactly as it always was:

```
Redesign Recently Deleted around retention time

Release: minor
```

Valid values are `major`, `minor`, and `patch`. The highest trailer in the range
wins, so one `Release: minor` anywhere since the last tag makes the whole release
a minor. Commits without a trailer are patches, which is most of them.

Rules of thumb:

- `patch` — bug fixes, performance, copy, anything a user won't have to relearn.
- `minor` — new features, new MCP tools or CLI flags, new settings.
- `major` — removing or renaming something people depend on: a CLI flag, an MCP
  tool, a `ParolaCore` public API, a document format that older builds can't read.

Two escape hatches:

```sh
scripts/bump.sh --level=minor    # override the trailers
scripts/bump.sh 1.0.0            # name the version outright
```

### Before 1.0

While the major version is 0, a `Release: major` trailer is treated as a minor
bump and `bump.sh` says so. Reaching 1.0.0 is a claim that the public surface is
stable, not something a trailer should trigger, so it takes the explicit form:

```sh
scripts/bump.sh 1.0.0
```

## What a bump does

1. Refuses to start on a dirty tree, a version that isn't higher, an existing tag, or a minor or major version without its What's New lines.
2. Checks that `Parola.swift` and both `project.yml` files already agree.
3. Writes the new version to all three, plus the new build number.
4. Turns the `## Unreleased` section of `CHANGELOG.md` into the new version's section. With no Unreleased section, it builds one from the commit subjects in the range.
5. Regenerates both Xcode projects with `xcodegen`.
6. Runs `swift build`, `swift test`, and an `xcodebuild` build of the macOS app.
7. Commits as `release vX.Y.Z` and creates the annotated tag `vX.Y.Z`.

If a step fails, it puts the version and the changelog back, so the next run starts clean.

It never pushes. `git push --follow-tags origin main` is yours to run.

## Changelog

`CHANGELOG.md` keeps a `## Unreleased` section at the top. A change a user would
notice adds one line there in the same commit, written for the person reading the
release notes, not as the commit subject. Bug fixes worth mentioning go under
`### Fixed`; features under the area they belong to. Internal work gets no line.
`bump.sh` renames the section to the version and date when it cuts a release.

Pushing the tag runs `.github/workflows/release.yml`, which fails if the tag
disagrees with the version in source or if `CHANGELOG.md` has no section for it. Signing and notarization stay on your Mac; CI has no certificates.

## What's New

After an update to a version with something to tell, the app opens one page, once: three to five
lines, each a symbol, a few words and a sentence. Help ▸ What's New in Parola opens it again.
The lines are in `ParolaApp/ParolaApp/WhatsNew/WhatsNewNotes.swift`, by version, and their
translations in the app's string catalog. Pick what a person notices first from the top of the
changelog's Unreleased section, and name the features a line needs, so a build without them
leaves the line out. A patch needs no lines: its page stays the last version's.

## Sparkle

`appcast.xml` at the repo root is the update feed, and `scripts/release.sh --ship`
adds each release to it. Two fields matter and they are not interchangeable:

- `sparkle:version` is the **build number**. Sparkle compares it against the
  installed app's `CFBundleVersion` to decide whether an update exists.
- `sparkle:shortVersionString` is the marketing version, and is only ever shown
  to the user.

Putting the marketing version in `sparkle:version` makes every installed copy look
newer than the feed, and the update is silently never offered.

The feed is signed, and the app refuses it unsigned or changed. After an edit by hand, run
`scripts/sign-update.sh appcast.xml`.

See [RELEASING.md](../RELEASING.md) for the rest of the release ritual.

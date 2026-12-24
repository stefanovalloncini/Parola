# Releasing Parola

Cutting a release is two scripts and a push. Version numbering lives in [docs/versioning.md](docs/versioning.md).

Sparkle is wired up. The hooks live in `ParolaApp/project.yml` (`SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks`), and `AppDelegate.swift` starts the updater on launch. Both keys are set; if either is empty, `SparkleUpdater.start()` returns early and the Updates pane links to the Releases page instead.

## One-time setup

1. **Developer ID Application certificate**, made under your own Apple Developer Program membership: Xcode › Settings › Accounts › your team › Manage Certificates › +. Check that it is in your keychain:
   ```sh
   security find-identity -v -p codesigning
   ```
   `release.sh` finds the certificate there and reads the team ID from its name. `ParolaApp/project.yml` keeps its empty team and ad-hoc signing, so everyone else can build.

2. **App-specific password** for `notarytool`. Generate one at account.apple.com, then store it in your keychain:
   ```sh
   xcrun notarytool store-credentials --apple-id you@example.com --team-id TEAMID parola-notarize
   ```

3. **Sparkle EdDSA key pair**. Sparkle ships a `generate_keys` tool; after the first `xcodebuild` it sits under DerivedData. Run it once:
   ```sh
   ./generate_keys
   ```
   It writes the private key to your Keychain and prints the public key. Paste that public key into `ParolaApp/project.yml` under `SUPublicEDKey`. For Parola this is done; `./scripts/sign-update.sh --check-key` says whether this Mac holds the matching private key.

4. **Appcast hosting on GitHub Releases**. Set `SUFeedURL` in `project.yml` to the latest-release asset URL so Sparkle always reads the newest appcast:

   ```
   https://github.com/stefanovalloncini/Parola/releases/latest/download/appcast.xml
   ```

   This requires the repo (or at least its Releases) to be **public**. Each release carries two assets: the notarized DMG and a cumulative `appcast.xml` listing every shipped `<item>`. Sparkle reads `appcast.xml` from the most recent release; each `<enclosure url>` points at that version's DMG (`…/releases/download/vX.Y.Z/Parola-X.Y.Z.dmg`).

5. **Signed feed**. `SURequireSignedFeed` makes the app refuse an `appcast.xml` that isn't signed with the same key, or was changed afterwards; Sparkle starts only if `SUVerifyUpdateBeforeExtraction` is on beside it. `--ship` signs the feed and checks it. After any change by hand, sign it again: `./scripts/sign-update.sh appcast.xml`. While the feed is refused, Check for Updates… says that it is improperly signed, and the daily check says nothing. After 20 days of that, Sparkle reads the feed anyway, without its texts and links, so that a lost key can be replaced; the update itself must still carry a valid signature, the key's or the Developer ID's.

## Before a release

`scripts/check.sh` runs against fakes, so part of the app is only checked by hand. Build a signed copy with `./scripts/release.sh` (without `--ship`), install it from the DMG on a Mac with real audio hardware, and go through this list. Anything that fails here either gets fixed or ships switched off.

Before the first release, and after a change to signing, let Apple check that copy too, while no version is tagged yet. Apple can hold a new developer's first upload for days, and the copy you try is then the one people will get:

```sh
xcrun notarytool submit dist/Parola-X.Y.Z.dmg --keychain-profile parola-notarize --wait
xcrun stapler staple dist/Parola-X.Y.Z.dmg
```

The first command has to end with `status: Accepted`. For any other status, `xcrun notarytool log <id> --keychain-profile parola-notarize` names each file and the reason.

**Recording**

- [ ] Record Microphone with the built-in microphone, stop, play the take back: audio and words line up.
- [ ] Record with a USB microphone, then switch to AirPods mid-take: the take goes on and keeps its audio.
- [ ] Unplug the microphone a take is using: nothing hangs, and the take keeps what it recorded.
- [ ] Record System Audio while a video plays: the file has the sound.
- [ ] Record Meeting during a real call with the microphone on: both sides are in the transcript, split by speaker.
- [ ] Live Captions on the microphone and on system audio keep up with speech for ten minutes.
- [ ] With the Library Folder on an external drive, eject it mid-take: the take stops with the disk message and keeps what was written.

**Dictation**

- [ ] Start Dictation into TextEdit, Safari, Chrome and a chat app: the text lands at the caret.
- [ ] Hold-to-talk with a function key and with a lone modifier: the take stops when the key comes up.
- [ ] Right-click the dictation indicator during a take: the menu opens and the app in front keeps its caret.
- [ ] Indicator style Hidden: nothing shows while talking, and a failure still shows.

**Permissions**

- [ ] On a fresh user account, each prompt appears the first time its feature needs it, and a denied one leaves a note that names it.
- [ ] The permission rows in Settings match System Settings after a grant and after a denial.

**Models and transcription**

- [ ] Download a model in Settings › Local Models, then transcribe a file with it: the progress fills and the transcript reads right.
- [ ] Cut the network during a model download: the error reads well and a retry finishes.
- [ ] Transcribe an hour-long real recording with the default model: no stall, and the text is no worse than the last release's.
- [ ] Transcribe an Italian file with the language on Auto-detect: the language is found.
- [ ] Detect Speakers on a real meeting recording: the speakers come out separate.
- [ ] If online transcription is on, transcribe a short file and one over ten minutes with a real key for each service; a wrong key gives a readable error.
- [ ] With a service picked for files, drop three files at once: each queue row names the service and comes back transcribed; with a wrong key each row fails with a readable error and the rest still run.
- [ ] Transcribe Again a file's transcript through a service from Details › Model: the alert names the service, the transcript comes back, and the button then reads Transcribe Again with that service.
- [ ] Set a watched folder to a service in its options and drop a file in: the folder's row names the service and the file is transcribed there; with a wrong key the toast pauses and Retry sends it again.
- [ ] Add a custom service for an OpenAI-compatible transcription server on this Mac, name its transcription model, and transcribe a file over ten minutes: the pickers say the audio stays on this Mac and the transcript comes back. If the server answers with text only, Details shows Timing as Approximate.

**Library and files**

- [ ] Delete Audio… on an entry while it plays: playback stops and the transcript stays.
- [ ] Delete Audio… on several selected rows, one playing in its own window and one without audio: one confirmation counts them, that playback stops, and one notice says how many lost their audio.
- [ ] Double-click a `.parola` file in the Finder: it opens with its audio.
- [ ] Open a video with several audio tracks: the track can be picked and a rerun uses it.
- [ ] Export SRT and DOCX from a real transcript and open them in other apps.
- [ ] Drop a file into a watched folder: it is transcribed and auto-export writes where the rule says.

**The rest of the Mac**

- [ ] Share a video from the Finder's Share menu: Parola is listed and the file lands in the queue.
- [ ] Press Space on a `.parola` file in the Finder: Quick Look shows the transcript.
- [ ] Run Transcribe File from the Shortcuts app on a real file.
- [ ] Run `parola transcribe` on a real file in Terminal with a downloaded model.
- [ ] VoiceOver reads the library and the recording controls.

**Install and update**

- [ ] During a file transcription, Activity Monitor lists ParolaHelper, and it goes once the model unloads.
- [ ] With the previous release installed, Check for Updates… installs this one and keeps the library and settings.
- [ ] First launch on a fresh account: the introduction plays, and a copy run from Downloads offers to move itself to Applications.
- [ ] Switch Parola to Italian, Spanish, French and German: Settings labels fit and the menus read right.
- [ ] In light and dark mode, with the main window at its smallest size: nothing is clipped or overlapping.

## Cutting a release

```sh
./scripts/bump.sh                    # derives the version from Release: trailers, then builds, tests, commits, tags
git push --follow-tags origin main

./scripts/release.sh --ship          # archive → export → signature checks → DMG → notarize → staple → sign-update → appcast.xml
```

`--ship` builds the tagged commit only. It asks Apple's notary service first whether this Mac may use it, so a wrong password shows before the build and not after it. It stops before notarizing if a program in the app is not signed the way Apple asks, if a file holds your home folder's path or your e-mail address (`scripts/check-release.sh`), or if the Sparkle key is the wrong one. It publishes nothing: the last commands it prints do. If it stops, see [If it stops halfway](#if-it-stops-halfway).

There is a second way through the script, for a release without that certificate: see [the next section](#without-a-developer-id-certificate).

Pushing the tag also runs `.github/workflows/release.yml`, which refuses the tag if it
disagrees with the version in source or `CHANGELOG.md` has no section for it. It does
not build, sign or notarize; CI holds no certificates.

How the version is chosen, what the `Release:` trailer does, and why 1.0.0 is
explicit: [docs/versioning.md](docs/versioning.md). Check the plan first with
`./scripts/bump.sh --dry-run`.

Without `--ship`, `release.sh` stops after building and checking the signed DMG.

`--ship` also writes the release into `appcast.xml`, creating the file on the first
run and inserting later releases above the previous ones. Each item looks like this:

```xml
<item>
    <title>Version X.Y.Z</title>
    <pubDate>...</pubDate>
    <sparkle:version>1181</sparkle:version>
    <sparkle:shortVersionString>X.Y.Z</sparkle:shortVersionString>
    <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
    <description sparkle:format="markdown"><![CDATA[...]]></description>
    <enclosure
        url="https://github.com/stefanovalloncini/Parola/releases/download/vX.Y.Z/Parola-X.Y.Z.dmg"
        sparkle:edSignature="..."
        length="..."
        type="application/octet-stream" />
</item>
```

`sparkle:version` is the build number (`CFBundleVersion`), read from the app that
was just built. Sparkle compares it against the installed copy's `CFBundleVersion`,
so putting the marketing version there makes every install look newer than the feed
and no update is ever offered. `sparkle:shortVersionString` is what users see.
The description holds the opening lines of the version's section in `CHANGELOG.md`; the update window shows them.

The signature of the whole feed is in a comment at its end. Before it adds an item, `--ship` checks that the feed is still as the last release signed it.

Commit the updated `appcast.xml`, then publish it alongside the DMG:

```sh
git add appcast.xml && git commit -m "appcast: X.Y.Z" && git push
gh release create vX.Y.Z dist/Parola-X.Y.Z.dmg appcast.xml --verify-tag --title "X.Y.Z" --notes-file dist/notes-X.Y.Z.md
```

`dist/notes-X.Y.Z.md` is the version's section of `CHANGELOG.md`; `--ship` writes it. Keep `dist/Parola-X.Y.Z.xcarchive`: a crash report from that version can only be read with it.

Because `SUFeedURL` points at `releases/latest/download/appcast.xml`, existing installs pick up the new version on their next Sparkle check. Every release needs `appcast.xml` among its files: a latest release without it leaves installed copies with no feed to read.

After the first release only:

- Set `released` to `true` in `site/src/data/links.ts`, run `pnpm gate` and deploy the site (`site/README.md`), so its button leads to the download instead of the source.
- Take out the sentences that say there is no release yet: "Install" in `README.md` and "Supported versions" in `SECURITY.md`.

## The iPhone and iPad app

It goes out through the App Store and TestFlight, with the same version as the Mac app.

Once, with the membership: add the account in Xcode › Settings › Accounts and run the second command below. Xcode registers the bundle IDs and the App Group `group.app.parola.shared` with it and makes the certificate. Then make the app's entry in App Store Connect (My Apps › + › New App) with the bundle ID `app.parola.ParolaiOS`; an upload needs it.

```sh
./scripts/release-ios.sh                          # unsigned: builds and checks, sends nothing
./scripts/release-ios.sh --team=TEAMID            # signed for the App Store, in dist/ios
./scripts/release-ios.sh --team=TEAMID --upload   # also sends it to App Store Connect
```

`scripts/check-ios-release.sh` runs each time. It stops an app that still holds the keyboard, lacks a privacy manifest, a permission text or debug symbols, has parts with different versions, or holds your home folder's path or your e-mail address.

An upload shows up under TestFlight after Apple has processed it. People on the team can install it at once, everybody else after a short review. Nothing is in the App Store until you submit a version there.

## If it stops halfway

Nothing is public until `gh release create` has run, so every step before it can be repeated.

| It stopped | What is left | Go on with |
|---|---|---|
| In `bump.sh`, before the commit | Nothing: the version is put back | Fix the cause, run `bump.sh` again |
| While building, signing or making the DMG | Parts in `dist/`, which the next run clears | `./scripts/release.sh --ship` |
| While sending to Apple or waiting, also after Control-C or a restart | The finished DMG and Apple's number for it, in `dist/` | `./scripts/release.sh --resume`. It builds nothing and sends nothing twice. If Apple lost the upload, take the second line out of `dist/ship-X.Y.Z.txt` first, and it is sent again |
| Apple said Invalid | The log, printed on the screen. The tag stays | Fix it, run `bump.sh` for the next version |
| While stapling, or at the Sparkle key | The DMG, accepted by Apple. `appcast.xml` is as it was | `./scripts/release.sh --resume` |
| After `appcast.xml` got its item, before you published | A changed `appcast.xml` | The commands `--ship` printed; `dist/notes-X.Y.Z.md` is there |
| In `gh release create` | At most a draft that only you see | Delete the draft on GitHub, run the command again |

The first run asks two things on the screen, right at its start: whether `codesign` may use the certificate's key (type your login password, choose Always Allow) and whether the terminal may control the Finder, which lays out the disk image. If create-dmg stops, eject the disk image it may have left open in the Finder and run the script again.

A release that turns out to be broken is never replaced under the same number: installed copies compare build numbers and would not see it. Fix it and release the next patch version. To stop more people from getting the broken one meanwhile, mark the previous release as latest on GitHub (`gh release edit vX.Y.Z --latest`): the site's button and the update feed both follow the latest release.

## Without a Developer ID certificate

`./scripts/release.sh --preview` signs with a certificate of your own. Apple checks nothing, so macOS stops people from opening Parola until they click Open Anyway in System Settings › Privacy & Security, once. The disk image and the release notes say how (`packaging/how-to-open.txt`). The desktop widgets are left out: they share a container with the app, and macOS gives one only to a team.

Make the certificate once. It is called "Parola Preview" and lasts ten years:

```sh
cd "$(mktemp -d)"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=Parola Preview" \
  -addext "basicConstraints=critical,CA:false" -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning" -keyout key.pem -out certificate.pem
/usr/bin/openssl pkcs12 -export -inkey key.pem -in certificate.pem -name "Parola Preview" -out parola-preview.p12
security import parola-preview.p12 -k ~/Library/Keychains/login.keychain-db -T /usr/bin/codesign
rm key.pem certificate.pem
open .
```

The first time `codesign` uses it, macOS asks for your login password: choose Always Allow. Keep `parola-preview.p12` and its password in your password manager, then delete the file. Every preview has to be signed with this certificate: macOS ties the microphone, Accessibility and the other permissions to it, and with another one people are asked for all of them again.

Then bump and push as above, and:

```sh
./scripts/release.sh --preview --ship     # as above, without notarizing
```

Publish it as a full release, not as a pre-release: installed copies look for `appcast.xml` in the latest full release. There is no Homebrew cask for a preview.

When the Developer ID certificate comes, run `./scripts/release.sh --ship`. Installed previews update to it through Sparkle, with their library and settings. The rule a preview is signed with (`scripts/sign-app.sh`) also accepts a Developer ID in the name of Stefano Valloncini, so permissions and saved keys stay. If the name on the certificate is another one, people are asked again.

An Apple Development certificate is no way round this. It is for your own devices and carries your e-mail address, so the script refuses it.

## Homebrew cask

Once the signed DMG is published on the release, `scripts/cask.sh` turns it into a cask:

```sh
./scripts/cask.sh X.Y.Z              # uses dist/Parola-X.Y.Z.dmg, or downloads the published one
```

It refuses a DMG that is not stapled, fills `packaging/homebrew/parola.rb.template` with the version and the DMG's SHA-256, and writes `dist/parola.rb`.

Homebrew takes a cask only from a tap, never from a file. homebrew-cask accepts an app its own developer submits once the repository has 225 stars, or 90 forks or watchers, and is 30 days old, so Parola starts in a tap of its own, the repository `stefanovalloncini/homebrew-parola`.

1. Put `dist/parola.rb` in that repository as `Casks/parola.rb` and push it.
2. `brew tap stefanovalloncini/parola`, then `brew audit --cask --online stefanovalloncini/parola/parola`.
3. On a Mac or account you can spare: `brew install --cask stefanovalloncini/parola/parola`. That is also the command for everyone else.

`zap` removes the downloaded models and tools, caches, preferences and extension containers, and leaves the library, dictation history, prompts, people and voices in place on purpose. The cask's `livecheck` follows the GitHub releases and Sparkle keeps installed copies current (`auto_updates true`). Each release needs the new version and checksum in the tap.

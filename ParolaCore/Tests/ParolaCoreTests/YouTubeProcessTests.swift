#if os(macOS)
import Foundation
import os
import Testing
import ParolaTestSupport
@testable import ParolaCore

private func fakeYtDlp(_ body: String, in directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
    let url = directory.appendingPathComponent("parola-fake-yt-dlp-\(UUID().uuidString)")
    try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

/// Limits for runs on a `TestClock`, which moves only when a test advances it.
private func tight(
    startup: Duration = .seconds(10), quiet: Duration = .seconds(5), processing: Duration = .seconds(5)
) -> YtDlpRunner.ProgressLimits {
    var limits = YtDlpRunner.ProgressLimits()
    limits.startup = startup
    limits.quiet = quiet
    limits.processingFloor = processing
    limits.processingUnknownLength = processing
    return limits
}

private func isAlive(_ pid: Int32) -> Bool {
    kill(pid, 0) == 0
}

/// The pid a fake wrote to `file`, or nil, with an issue, when it never wrote one.
private func childPID(in file: URL, sourceLocation: SourceLocation = #_sourceLocation) async -> Int32? {
    var pid: Int32?
    await pollUntil("the child to write its pid", sourceLocation: sourceLocation) {
        pid = (try? String(contentsOf: file, encoding: .utf8)).flatMap {
            Int32($0.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return pid != nil
    }
    return pid
}

private func expectEnded(_ pid: Int32?, sourceLocation: SourceLocation = #_sourceLocation) async {
    guard let pid else { return }
    await pollUntil("pid \(pid) to be gone", sourceLocation: sourceLocation) { !isAlive(pid) }
}

/// Points where a fake yt-dlp waits for the test, so the test clock moves only between the lines it chooses.
private struct Steps {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-steps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Shell that holds the script until `open(step)`; `step` may be a shell expression such as `$i`.
    func hold(_ step: String) -> String {
        "until [ -e '\(folder.path)/go'\"\(step)\" ]; do sleep 0.05; done"
    }

    func open(_ step: Int) {
        FileManager.default.createFile(atPath: folder.appendingPathComponent("go\(step)").path, contents: nil)
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// A download on a test clock nobody advances, so no limit can end it; nil, with an issue, if it never finishes.
private func fetched(
    _ source: YouTubeAudioSource,
    sourceLocation: SourceLocation = #_sourceLocation,
    progress: @escaping @Sendable (LinkFetchEvent) -> Void = { _ in }
) async throws -> FetchedMedia? {
    try await GuardedTask { try await source.fetch(progress: progress) }
        .value("the download to finish", sourceLocation: sourceLocation)
}

private func expectCancelled<T>(_ run: GuardedTask<T>, sourceLocation: SourceLocation = #_sourceLocation) async {
    do {
        _ = try await run.value("the cancelled run to return", sourceLocation: sourceLocation)
        Issue.record("expected the run to be cancelled", sourceLocation: sourceLocation)
    } catch is CancellationError {
    } catch {
        Issue.record("expected a cancellation, got \(error)", sourceLocation: sourceLocation)
    }
}

private func linkFailure(_ body: () async throws -> Void) async -> LinkDownloadFailure? {
    do {
        try await body()
    } catch ParolaError.linkDownloadFailed(let failure) {
        return failure
    } catch {
        Issue.record("expected a link download failure, got \(error)")
    }
    return nil
}

@Suite("yt-dlp runner", .timeLimit(.minutes(1)))
struct YouTubeProcessTests {
    @Test("a run that exits on its own comes back with its status and its lines")
    func waitsForNaturalExit() async throws {
        let clock = TestClock()
        let run = GuardedTask {
            try await YtDlpRunner.run(
                ytDlpPath: "/bin/sh", arguments: ["-c", "echo one; echo two >&2; exit 3"], run: .download,
                watch: .wallClock(seconds: 30), clock: clock
            )
        }
        let output = try await run.value("the run to exit on its own")
        #expect(output?.status == 3)
        #expect(output?.stdout == ["one"])
        #expect(output?.stderr == "two")
    }

    @Test("a run past its wall clock is ended and fails as a timeout")
    func wallClockOverrun() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("parola-pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let clock = TestClock()
        let run = GuardedTask {
            try await YtDlpRunner.run(
                ytDlpPath: "/bin/sh", arguments: ["-c", "echo $$ > '\(pidFile.path)'; exec sleep 30"],
                run: .download, watch: .wallClock(seconds: 3), clock: clock
            )
        }
        let pid = await childPID(in: pidFile)
        await clock.waitForSleeper()
        clock.advance(by: .seconds(3))

        let failure = await linkFailure { _ = try await run.value("the run to end at its wall clock") }
        #expect(failure?.reason == .timedOut(seconds: 3))
        await expectEnded(pid)
    }

    @Test("output well past a pipe's buffer is read as it comes, without blocking the producer")
    func largeOutput() async throws {
        let clock = TestClock()
        let run = GuardedTask {
            try await YtDlpRunner.run(
                ytDlpPath: "/bin/sh", arguments: ["-c", "yes hello | head -n 20000"], run: .download,
                watch: .wallClock(seconds: 30), clock: clock
            )
        }
        let output = try await run.value("the run to print everything and exit")
        #expect(output?.stdout.count == 20000)
        #expect(output?.status == 0)
    }

    @Test("a download that keeps printing progress runs past the quiet limit")
    func progressKeepsTheRunAlive() async throws {
        let steps = try Steps()
        defer { steps.remove() }
        let fake = try fakeYtDlp("""
            for i in 1 2 3 4; do echo "[PAROLA_P] $((i * 100)) 400"; \(steps.hold("$i")); done
            echo "[PAROLA_FILE] /tmp/audio.m4a"
            """)
        defer { try? FileManager.default.removeItem(at: fake) }
        let clock = TestClock()
        let seen = Awaitable<[YtDlpLine]>([])
        let run = GuardedTask {
            try await YtDlpRunner.run(
                ytDlpPath: fake.path, arguments: [], run: .download, watch: .progress(tight(quiet: .seconds(3))), clock: clock
            ) { line in seen.update { $0.append(line) } }
        }

        for step in 1...4 {
            await seen.wait(until: { $0.count >= step }, "progress line \(step)")
            await clock.waitForSleeper()
            clock.advance(by: .seconds(2))
            steps.open(step)
        }
        let output = try await run.value("the download to finish")

        #expect(output?.status == 0)
        #expect(output?.filePath == "/tmp/audio.m4a")
        #expect(output?.stdout.isEmpty == true)
    }

    @Test("a download that goes quiet is ended as stalled, however long it ran before")
    func quietDownloadStalls() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("parola-pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let steps = try Steps()
        defer { steps.remove() }
        let fake = try fakeYtDlp("""
            echo $$ > '\(pidFile.path)'
            for i in 1 2 3 4 5; do echo "[PAROLA_P] $i 10"; \(steps.hold("$i")); done
            exec sleep 30
            """)
        defer { try? FileManager.default.removeItem(at: fake) }
        let clock = TestClock()
        let seen = Awaitable<[YtDlpLine]>([])
        let run = GuardedTask {
            try await YtDlpRunner.run(
                ytDlpPath: fake.path, arguments: [], run: .download, watch: .progress(tight(quiet: .seconds(3))), clock: clock
            ) { line in seen.update { $0.append(line) } }
        }
        let pid = await childPID(in: pidFile)

        for step in 1...5 {
            await seen.wait(until: { $0.count >= step }, "progress line \(step)")
            await clock.waitForSleeper()
            clock.advance(by: .seconds(2))
            steps.open(step)
        }
        await clock.waitForSleeper()
        clock.advance(by: .seconds(3))

        let failure = await linkFailure { _ = try await run.value("the quiet download to be ended") }
        #expect(failure?.reason == .stalled(seconds: 3))
        await expectEnded(pid)
    }

    @Test("a silent extraction longer than the quiet limit is still within the startup allowance")
    func silentStartupSurvives() async throws {
        let steps = try Steps()
        defer { steps.remove() }
        let fake = try fakeYtDlp("""
            \(steps.hold("1"))
            echo '[PAROLA_META] {"title": "Slow page", "duration": 12}'
            echo "[PAROLA_P] 10 10"
            echo "[PAROLA_FILE] /tmp/audio.m4a"
            """)
        defer { try? FileManager.default.removeItem(at: fake) }
        let clock = TestClock()
        let run = GuardedTask {
            try await YtDlpRunner.run(
                ytDlpPath: fake.path, arguments: [], run: .download,
                watch: .progress(tight(startup: .seconds(15), quiet: .seconds(3))), clock: clock
            )
        }

        await clock.waitForSleeper()
        clock.advance(by: .seconds(5))
        steps.open(1)
        let output = try await run.value("the download to finish after its silent start")

        #expect(output?.status == 0)
        #expect(output?.metadata?.title == "Slow page")
    }

    @Test("a run that never gets past extraction is ended once the startup allowance runs out")
    func silentStartupStalls() async throws {
        let fake = try fakeYtDlp("exec sleep 30")
        defer { try? FileManager.default.removeItem(at: fake) }
        let clock = TestClock()
        let run = GuardedTask {
            try await YtDlpRunner.run(
                ytDlpPath: fake.path, arguments: [], run: .download,
                watch: .progress(tight(startup: .seconds(3), quiet: .seconds(1))), clock: clock
            )
        }

        await clock.waitForSleeper()
        clock.advance(by: .seconds(3))

        let failure = await linkFailure { _ = try await run.value("the silent run to be ended") }
        #expect(failure?.reason == .stalled(seconds: 3))
    }

    @Test("post-processing runs on its own budget, not the quiet limit")
    func processingHasItsOwnBudget() async throws {
        let steps = try Steps()
        defer { steps.remove() }
        let fake = try fakeYtDlp("""
            echo '[PAROLA_META] {"title": "Clip", "duration": 12}'
            echo "[PAROLA_P] 10 10"
            echo "[PAROLA_PP] started ExtractAudio" >&2
            \(steps.hold("1"))
            echo "[PAROLA_FILE] /tmp/audio.m4a"
            """)
        defer { try? FileManager.default.removeItem(at: fake) }
        let clock = TestClock()
        let seen = Awaitable<[YtDlpLine]>([])
        let run = GuardedTask {
            try await YtDlpRunner.run(
                ytDlpPath: fake.path, arguments: [], run: .download,
                watch: .progress(tight(quiet: .seconds(3), processing: .seconds(15))), clock: clock
            ) { line in seen.update { $0.append(line) } }
        }

        await seen.wait(until: { $0.count >= 3 && $0.contains(.processing) }, "the metadata, progress and processing lines")
        await clock.waitForSleeper()
        clock.advance(by: .seconds(4))
        steps.open(1)
        let output = try await run.value("the download to finish after post-processing")

        #expect(output?.status == 0)
        #expect(output?.metadata?.title == "Clip")
    }

    @Test("post-processing that overruns its budget fails as a timeout")
    func processingOverrun() async throws {
        let fake = try fakeYtDlp("""
            echo "[PAROLA_P] 10 10"
            echo "[PAROLA_PP] started ExtractAudio" >&2
            exec sleep 30
            """)
        defer { try? FileManager.default.removeItem(at: fake) }
        let clock = TestClock()
        let seen = Awaitable<[YtDlpLine]>([])
        let run = GuardedTask {
            try await YtDlpRunner.run(
                ytDlpPath: fake.path, arguments: [], run: .download,
                watch: .progress(tight(quiet: .seconds(30), processing: .seconds(3))), clock: clock
            ) { line in seen.update { $0.append(line) } }
        }

        await seen.wait(until: { $0.count >= 2 && $0.contains(.processing) }, "the progress and processing lines")
        await clock.waitForSleeper()
        clock.advance(by: .seconds(3))

        let failure = await linkFailure { _ = try await run.value("the overrunning post-processing to be ended") }
        #expect(failure?.reason == .timedOut(seconds: 3))
    }

    @Test("cancelling a run ends the process")
    func cancelEndsTheProcess() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("parola-pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let clock = TestClock()
        let run = GuardedTask {
            try await YtDlpRunner.run(
                ytDlpPath: "/bin/sh", arguments: ["-c", "echo $$ > '\(pidFile.path)'; exec sleep 30"],
                run: .download, watch: .progress(tight(quiet: .seconds(30))), clock: clock
            )
        }
        let pid = await childPID(in: pidFile)
        run.cancel()

        await expectCancelled(run)
        await expectEnded(pid)
    }

    @Test("a run and its children that ignore SIGTERM are killed as a group")
    func stubbornGroupIsKilled() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("parola-stubborn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let childPid = scratch.appendingPathComponent("child")
        let fake = try fakeYtDlp("""
            trap '' TERM
            sleep 30 &
            echo $! > '\(childPid.path)'
            echo "[PAROLA_P] 1 10"
            while true; do sleep 1; done
            """)
        defer { try? FileManager.default.removeItem(at: fake) }
        let clock = TestClock()
        let seen = Awaitable<[YtDlpLine]>([])
        let run = GuardedTask {
            try await YtDlpRunner.run(
                ytDlpPath: fake.path, arguments: [], run: .download,
                watch: .progress(tight(quiet: .seconds(1))), clock: clock
            ) { line in seen.update { $0.append(line) } }
        }
        let pid = await childPID(in: childPid)
        await seen.wait(until: { !$0.isEmpty }, "the progress line")
        await clock.waitForSleeper()
        clock.advance(by: .seconds(1))

        let failure = await linkFailure { _ = try await run.value("the stalled group to be ended") }
        #expect(failure?.reason == .stalled(seconds: 1))
        await expectEnded(pid)
    }

    @Test("a binary that can't launch fails as a tool that didn't start")
    func launchFailure() async {
        let failure = await linkFailure {
            _ = try await YtDlpRunner.run(
                ytDlpPath: "/nonexistent/yt-dlp", arguments: [], run: .download, watch: .wallClock(seconds: 5)
            )
        }
        #expect(failure?.reason == .toolFailedToStart)
    }
}

@Suite("yt-dlp link download")
final class YouTubeAudioDownloadTests {
    private static let link = URL(string: "https://youtu.be/dQw4w9WgXcQ")!

    private let scratch: URL

    /// A real audio file for fake downloads to copy into place: what a link download returns has to open.
    private var sample: URL { scratch.appendingPathComponent("sample.wav") }

    init() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("parola-link-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        try TestAudio.tone(seconds: 0.3, hz: 440, amplitude: 0.1, at: sample)
    }

    deinit {
        try? FileManager.default.removeItem(at: scratch)
    }

    private static func source(_ fake: URL, ffmpeg: URL? = nil) throws -> YouTubeAudioSource {
        try YouTubeAudioSource(
            url: link, features: .all, tool: YtDlpTool(path: fake.path), limits: tight(), clock: TestClock(),
            ffmpegPath: ffmpeg?.path
        )
    }

    @Test("the audio download asks for formats macOS reads and never needs ffmpeg itself")
    func arguments() {
        let arguments = YouTubeAudioSource.arguments(url: Self.link, outputTemplate: "/tmp/x/audio.%(ext)s")

        func value(after flag: String) -> String? {
            arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
        }
        #expect(value(after: "-f") == "bestaudio[ext=m4a]/bestaudio[ext=mp4]/bestaudio[ext=mp3]/best[ext=mp4]/bestaudio/best")
        #expect(!arguments.contains("-x"))
        #expect(!arguments.contains("--audio-format"))
        #expect(value(after: "--downloader") == "native")
        #expect(value(after: "--socket-timeout") == "30")
        #expect(value(after: "-o") == "/tmp/x/audio.%(ext)s")
        #expect(arguments.contains("--progress"))
        #expect(arguments.contains("--newline"))
        #expect(arguments.contains(YtDlpLine.progressTemplate))
        #expect(arguments.contains(YtDlpLine.processingTemplate))
        #expect(arguments.contains(YtDlpLine.metadataTemplate))
        #expect(arguments.contains(YtDlpLine.fileTemplate))
        #expect(!arguments.contains("--no-warnings"))
        #expect(arguments.last == Self.link.absoluteString)
    }

    @Test("a playlist lists its videos in order, each once and without the ones nobody can open, and downloads nothing")
    func playlist() async throws {
        let page = try #require(URL(string: "https://www.youtube.com/playlist?list=PL1"))
        let fake = try fakeYtDlp("""
        echo '[PAROLA_ITEM] {"url": "https://www.youtube.com/watch?v=a1", "title": "First", "playlist_title": "Talks"}'
        echo '[PAROLA_ITEM] {"url": "https://www.youtube.com/watch?v=b2", "title": "[Private video]", "playlist_title": "Talks"}'
        echo '[PAROLA_ITEM] {"url": "https://www.youtube.com/watch?v=c3", "title": "Third", "playlist_title": "Talks"}'
        echo '[PAROLA_ITEM] {"url": "https://www.youtube.com/watch?v=a1", "title": "First", "playlist_title": "Talks"}'
        echo 'ERROR: [youtube] d4: Video unavailable' >&2
        exit 1
        """, in: scratch)

        let playlist = try await LinkPlaylist.list(url: page, tool: YtDlpTool(path: fake.path), clock: TestClock())

        #expect(playlist.title == "Talks")
        #expect(playlist.videos.map(\.url.absoluteString) == ["https://www.youtube.com/watch?v=a1", "https://www.youtube.com/watch?v=c3"])
        #expect(playlist.videos.map(\.title) == ["First", "Third"])
        #expect(LinkPlaylist.arguments(url: page).contains("--flat-playlist"))
    }

    @Test("a channel is refused before anything runs, and a video opened from a playlist is that video")
    func channelsAndPlaylists() throws {
        for address in ["https://www.youtube.com/@someone", "https://youtube.com/@someone/videos", "https://www.youtube.com/channel/UC1", "https://m.youtube.com/c/some"] {
            let url = try #require(URL(string: address))
            #expect(url.isYouTubeChannel)
            #expect(throws: ParolaError.self) { try YouTubeAudioSource(url: url, features: .all, tool: nil, limits: tight()) }
        }
        let live = try #require(URL(string: "https://www.youtube.com/@someone/live"))
        #expect(!live.isYouTubeChannel, "the video the channel streams now")
        let inList = try #require(URL(string: "https://www.youtube.com/watch?v=a1&list=PL1"))
        #expect(!inList.isYouTubePlaylist && !inList.isYouTubeChannel)
        let list = try #require(URL(string: "https://www.youtube.com/playlist?list=PL1"))
        #expect(list.isYouTubePlaylist && !list.isYouTubeChannel)
    }

    @Test("Parola's marked lines parse, and anything else is left to yt-dlp's own output", arguments: [
        ("[PAROLA_P] 2048 8192", YtDlpLine.downloaded(bytes: 2048, total: 8192)),
        ("[PAROLA_P] 2048 8192.5\r", YtDlpLine.downloaded(bytes: 2048, total: 8192.5)),
        ("[PAROLA_P] 2048 NA", YtDlpLine.downloaded(bytes: 2048, total: nil)),
        ("[PAROLA_PP] started ExtractAudio", YtDlpLine.processing),
        ("[PAROLA_FILE] /tmp/parola-yt-1/audio.m4a", YtDlpLine.file("/tmp/parola-yt-1/audio.m4a")),
        (#"[PAROLA_META] {"title": "Caffè\t\"x\"", "webpage_url": "https://www.youtube.com/watch?v=abc", "id": "abc", "duration": 125.0}"#,
         YtDlpLine.metadata(LinkMetadata(
            title: "Caffè\t\"x\"", webpageURL: URL(string: "https://www.youtube.com/watch?v=abc"), id: "abc", duration: 125
         ))),
        (#"[PAROLA_META] {"title": "x", "id": "abc"}"#, YtDlpLine.metadata(LinkMetadata(title: "x", id: "abc"))),
    ])
    func parsesMarkedLines(raw: String, expected: YtDlpLine) {
        #expect(YtDlpLine(raw) == expected)
    }

    @Test("unmarked or broken lines aren't Parola's", arguments: [
        "[download] Destination: audio.webm", "[PAROLA_P] NA NA", "[PAROLA_FILE] ", "WARNING: [youtube] something",
    ])
    func ignoresOtherLines(raw: String) {
        #expect(YtDlpLine(raw) == nil)
    }

    @Test("progress becomes a fraction only when the size is known")
    func progressFraction() {
        #expect(YtDlpLine.downloaded(bytes: 50, total: 200).event == .downloading(fraction: 0.25))
        #expect(YtDlpLine.downloaded(bytes: 50, total: nil).event == .downloading(fraction: nil))
        #expect(YtDlpLine.downloaded(bytes: 300, total: 200).event == .downloading(fraction: 1))
        #expect(YtDlpLine.file("/tmp/a.m4a").event == nil)
    }

    @Test("the post-processing budget grows with the video's length")
    func processingBudget() {
        let limits = YtDlpRunner.ProgressLimits()
        #expect(limits.processing(mediaSeconds: 60) == .seconds(120))
        #expect(limits.processing(mediaSeconds: 7200) == .seconds(1800))
        #expect(limits.processing(mediaSeconds: nil) == .seconds(600))
    }

    /// stdout and stderr are read apart, so only the contract is pinned: progress never runs backwards past processing.
    @Test("a download through a fake yt-dlp reports its progress in order and returns the file with the video's details")
    func downloadReportsProgress() async throws {
        let fake = try fakeYtDlp("""
            while [ $# -gt 0 ]; do
              [ "$1" = "-o" ] && out="$2"
              shift
            done
            file=$(printf '%s' "$out" | sed 's/%(ext)s/m4a/')
            echo '[PAROLA_META] {"title": "A talk", "webpage_url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ", "id": "dQw4w9WgXcQ", "duration": 90}'
            echo "[PAROLA_P] 0 400"
            echo "[PAROLA_P] 200 400"
            echo "[PAROLA_P] 400 400"
            sleep 1
            echo "[PAROLA_PP] started ExtractAudio" >&2
            cp '\(sample.path)' "$file"
            echo "[PAROLA_FILE] $file"
            """)
        defer { try? FileManager.default.removeItem(at: fake) }
        let events = EventLog()
        let source = try Self.source(fake)

        let download = try await fetched(source) { events.append($0) }
        let media = try #require(download)
        defer { try? FileManager.default.removeItem(at: media.fileURL.deletingLastPathComponent()) }

        #expect(media.fileURL.lastPathComponent == "audio.m4a")
        #expect(FileManager.default.fileExists(atPath: media.fileURL.path))
        #expect(media.metadata.title == "A talk")
        #expect(media.metadata.webpageURL == URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"))
        #expect(media.metadata.id == "dQw4w9WgXcQ")
        #expect(media.metadata.duration == 90)
        let delivered = events.all
        let fractions = delivered.compactMap { if case .downloading(let fraction) = $0 { fraction } else { nil } }
        let processing = try #require(delivered.firstIndex(of: .processing))
        #expect(delivered.filter { $0 != .processing }.first == .metadata(media.metadata))
        #expect(fractions == fractions.sorted() && Set(fractions).isSubset(of: [0, 0.5, 1]))
        #expect(!delivered[(processing + 1)...].contains { if case .downloading = $0 { true } else { false } })
        #expect(delivered.filter { $0 == .processing }.count == 1)
    }

    private var writesAudio: String {
        """
        [ "$1" = "--version" ] && exit 1
        while [ $# -gt 0 ]; do
          [ "$1" = "-o" ] && out="$2"
          shift
        done
        file=$(printf '%s' "$out" | sed 's/%(ext)s/m4a/')
        cp '\(sample.path)' "$file"
        """
    }

    @Test("a finished download owns its folder until it's discarded")
    func finishedDownloadOwnsItsFolder() async throws {
        let fake = try fakeYtDlp(writesAudio + "\necho \"[PAROLA_FILE] $file\"")
        defer { try? FileManager.default.removeItem(at: fake) }
        let source = try Self.source(fake)

        let download = try await fetched(source)
        let media = try #require(download)

        #expect(media.workingDirectory == source.workingDir)
        #expect(media.fileURL.deletingLastPathComponent().path == source.workingDir.path)
        #expect(FileManager.default.fileExists(atPath: media.fileURL.path))
        media.discard()
        #expect(!FileManager.default.fileExists(atPath: source.workingDir.path))
    }

    @Test("a failed download leaves no folder behind")
    func failedDownloadCleansUp() async throws {
        let fake = try fakeYtDlp(writesAudio + "\necho 'ERROR: [youtube] x: Video unavailable' >&2\nexit 1")
        defer { try? FileManager.default.removeItem(at: fake) }
        let source = try Self.source(fake)

        let failure = await linkFailure { _ = try await fetched(source) }

        #expect(failure?.reason == .unavailable(.removed))
        #expect(!FileManager.default.fileExists(atPath: source.workingDir.path))
    }

    @Test("a cancelled download ends yt-dlp and leaves no folder behind")
    func cancelledDownloadCleansUp() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("parola-pid-\(UUID().uuidString)")
        let fake = try fakeYtDlp(writesAudio + "\necho $$ > '\(pidFile.path)'\nexec sleep 30")
        defer { try? FileManager.default.removeItem(at: fake) }
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let source = try Self.source(fake)

        let download = GuardedTask { try await source.fetch() }
        let pid = await childPID(in: pidFile)
        download.cancel()

        await expectCancelled(download)
        await expectEnded(pid)
        #expect(!FileManager.default.fileExists(atPath: source.workingDir.path))
    }

    @Test("the launch sweep removes day-old download folders and nothing else")
    func sweepRemovesStaleFolders() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("parola-sweep-\(UUID().uuidString)")
        let stale = root.appendingPathComponent("\(LinkDownloadFolders.prefix)stale")
        let fresh = root.appendingPathComponent("\(LinkDownloadFolders.prefix)fresh")
        let unrelated = root.appendingPathComponent("parola-other")
        for folder in [stale, fresh, unrelated] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let twoDaysAgo = now.addingTimeInterval(-2 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: stale.path)
        try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: unrelated.path)

        #expect(LinkDownloadFolders.removeStale(in: root, now: now) == 1)

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    @Test("no progress is delivered after the processing event, however the two pipes interleave")
    func progressNeverFollowsProcessing() async throws {
        let fake = try fakeYtDlp("""
            while [ $# -gt 0 ]; do
              [ "$1" = "-o" ] && out="$2"
              shift
            done
            file=$(printf '%s' "$out" | sed 's/%(ext)s/m4a/')
            i=0
            while [ $i -lt 200 ]; do
              echo "[PAROLA_P] $i 200"
              [ $i -eq 100 ] && echo "[PAROLA_PP] started ExtractAudio" >&2
              i=$((i + 1))
            done
            cp '\(sample.path)' "$file"
            echo "[PAROLA_FILE] $file"
            """)
        defer { try? FileManager.default.removeItem(at: fake) }

        for _ in 0..<5 {
            let events = EventLog()
            let source = try Self.source(fake)
            let download = try await fetched(source) { events.append($0) }
            let media = try #require(download)
            media.discard()

            let delivered = events.all
            let processing = try #require(delivered.firstIndex(of: .processing))
            #expect(!delivered[(processing + 1)...].contains { if case .downloading = $0 { true } else { false } })
        }
    }

    @Test("a download that ends without a file fails as no audio")
    func noFileIsNoAudio() async throws {
        let fake = try fakeYtDlp("echo '[PAROLA_P] 1 1'")
        defer { try? FileManager.default.removeItem(at: fake) }
        let source = try Self.source(fake)

        let failure = await linkFailure { _ = try await fetched(source) }
        #expect(failure == LinkDownloadFailure(reason: .noAudio, site: "YouTube"))
    }

    // MARK: - Downloads macOS can't read

    enum Unreadable: String, CaseIterable {
        /// AVURLAsset reads it and AVAudioFile doesn't, so AVFoundation converts it.
        case transportStream
        /// Nothing in AVFoundation reads it, so only ffmpeg can convert it.
        case webm
    }

    enum NoWorkingFFmpeg: String, CaseIterable {
        case missing
        case wontStart
    }

    private func transportStream() throws -> Data {
        try #require(Data(base64Encoded: """
        R0AAMKYA////////////////////////////////////////////////////////////////////////////////////////
        ////////////////////////////////////////////////////////////////////////////////////////////////
        ////////////////////////////////////AACwDQABwQAAAAHwACqxBLJHUAAwoQD/////////////////////////////
        ////////////////////////////////////////////////////////////////////////////////////////////////
        ////////////////////////////////////////////////////////////////////////////////////////AAKwEgAB
        wQAA4QDwAA/hAPAAtpvA2UdBABAAAAHAAfCAgAUhAAW/If/5XGABYAAA0EAH//lcYB5gAADon+LMw0HNms3Am/wZpJlcFkBb
        Mb9zhrQyQ+Z4JeiGP9cLx1MmtkcP7/FvTR/i2JwjxerHgAAAAAQHSIXYwB/X/gAD0vxgB3fxgB0eoH/6wOmaI5wVliLMnVsR
        A1Zble+fWuIZ++mqgJzEXAxRJJUxzMJ6iW/s3/TNBf4hdE0hiXE2Euwuo9gOT6hsfJPQf5zeO+uKb3viRwEAEcm0wdjSH2/T
        7yy4q+4VSoupjicEpKa5TuOzx9f3Ls90MznMUd6f1DxsptyO2Nn/wNMUHyCsjqua780Oiux7v3YiT6Jicgjoaehy9eFDiRxZ
        cxGol//5XGAdQAABOp++0xIs0LFWRUgbLEmxNoTIpCBdN9Kmqc3P0+3nym7cPbkIhmzwDlHpbb7/XQqH1IuCWXQ/XfCy+p1F
        ZWd6PasDMuiPWKVGXLyTQaM4fvWMEc1dc739v9erU4VHAQAyMQD/////////////////////////////////////////////
        //////////////////91g/w2IZxWi6AP84c2hC5wdLWenYExkOvHsagTUMDkNNMPVmMm0b/fIuZ7k5l3kocao1ll66RXOi27
        dbOTFwbGsYaGw2K7q/VX8GGvB473GJ6qcXe1ja0R/JnC9j1cxn9UeowY5s+5rwuOx02BhKZ1uvzeBQNSpLkpLI854hasFGtM
        Wb278A==
        """, options: .ignoreUnknownCharacters))
    }

    private func fixture(_ data: Data, named name: String) throws -> URL {
        let url = scratch.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func fakeDownload(named ext: String, copying bytes: URL) throws -> URL {
        try fakeYtDlp("""
            [ "$1" = "--version" ] && exit 1
            while [ $# -gt 0 ]; do
              [ "$1" = "-o" ] && out="$2"
              shift
            done
            file=$(printf '%s' "$out" | sed 's/%(ext)s/\(ext)/')
            cp '\(bytes.path)' "$file"
            echo "[PAROLA_FILE] $file"
            """, in: scratch)
    }

    /// Logs each call. Working: answers `-version` and copies the sample to the output. Broken: aborts, as a missing library does.
    private func fakeFFmpeg(works: Bool) throws -> (tool: URL, calls: URL) {
        let calls = scratch.appendingPathComponent("ffmpeg-calls-\(UUID().uuidString)")
        let tool = try fakeYtDlp(works ? """
            echo "$*" >> '\(calls.path)'
            [ "$1" = "-version" ] && exit 0
            for last; do :; done
            cp '\(sample.path)' "$last"
            """ : """
            echo "$*" >> '\(calls.path)'
            exit 134
            """, in: scratch)
        return (tool, calls)
    }

    private func recordedCalls(_ log: URL) -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    @Test("a download AVFoundation can't open comes back as a file it can", arguments: Unreadable.allCases)
    func unreadableDownloadIsConverted(kind: Unreadable) async throws {
        let ffmpeg = try fakeFFmpeg(works: true)
        let fake: URL
        switch kind {
        case .transportStream:
            fake = try fakeDownload(named: "ts", copying: fixture(transportStream(), named: "tiny.ts"))
        case .webm:
            fake = try fakeDownload(named: "webm", copying: fixture(Data("not audio".utf8), named: "fake.webm"))
        }
        let events = EventLog()
        let source = try Self.source(fake, ffmpeg: ffmpeg.tool)

        let download = try await fetched(source) { events.append($0) }
        let media = try #require(download)
        defer { media.discard() }

        #expect(media.fileURL.lastPathComponent == "audio.m4a")
        #expect(FileAudioSource(url: media.fileURL).synchronousDuration() != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: source.workingDir.path) == ["audio.m4a"])
        #expect(events.all.contains(.processing))
        let calls = recordedCalls(ffmpeg.calls)
        switch kind {
        case .transportStream:
            #expect(calls.isEmpty)
        case .webm:
            #expect(calls.count == 2 && calls[0] == "-version" && calls[1].contains("-i \(source.workingDir.path)/audio.webm"))
        }
    }

    @Test("with no ffmpeg that runs, an unreadable download fails in plain words and ffmpeg is never asked to convert",
          arguments: NoWorkingFFmpeg.allCases)
    func unreadableDownloadWithoutFFmpegFails(case situation: NoWorkingFFmpeg) async throws {
        let ffmpeg = try fakeFFmpeg(works: false)
        let fake = try fakeDownload(named: "webm", copying: fixture(Data("not audio".utf8), named: "fake.webm"))
        let source = try Self.source(fake, ffmpeg: situation == .wontStart ? ffmpeg.tool : nil)

        let failure = await linkFailure { _ = try await fetched(source) }

        #expect(failure == LinkDownloadFailure(reason: .needsFFmpeg, site: "YouTube"))
        #expect(!FileManager.default.fileExists(atPath: source.workingDir.path))
        #expect(recordedCalls(ffmpeg.calls).allSatisfy { $0 == "-version" })
    }
}

private final class EventLog: Sendable {
    private let events = OSAllocatedUnfairLock<[LinkFetchEvent]>(initialState: [])

    func append(_ event: LinkFetchEvent) { events.withLock { $0.append(event) } }
    var all: [LinkFetchEvent] { events.withLock { $0 } }
}
#endif

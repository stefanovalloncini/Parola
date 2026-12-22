import ArgumentParser
import Foundation
import os
import Testing
import ParolaCore
import ParolaMCP
@testable import parola

@Suite("parola app")
struct AppCommandTests {
    private final class Written: Sendable {
        private let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
        func append(_ line: String) { lines.withLock { $0.append(line) } }
        var all: [String] { lines.withLock { $0 } }
    }

    /// Hands out one queue snapshot per poll, then keeps answering with the last.
    private final class Script: Sendable {
        private let snapshots: OSAllocatedUnfairLock<[[BatchJobRow]]>
        init(_ snapshots: [[BatchJobRow]]) { self.snapshots = OSAllocatedUnfairLock(initialState: snapshots) }
        func next() -> [BatchJobRow] {
            snapshots.withLock { list in list.count > 1 ? list.removeFirst() : list.first ?? [] }
        }
        var atEnd: Bool { snapshots.withLock { $0.count <= 1 } }
    }

    private static let a = "/Lectures/a.wav"
    private static let b = "/Lectures/b.wav"
    private static let old = BatchJobRow(id: "old", path: "/Earlier/old.wav", status: "done", entryID: "E0")

    private static func follower(
        files: [String] = [a, b], held: Int = 0, expectedExports: Int? = 1, script: Script, lines: Written, bars: Written,
        isIdle: @escaping @Sendable () async throws -> Bool = { false }
    ) -> AppJobFollower {
        AppJobFollower(
            queued: QueuedFiles(files: files, before: ["old"]), held: held, expectedExports: expectedExports,
            poll: { script.next() },
            isIdle: isIdle,
            output: FollowOutput(
                bars: ProgressOutput(isTerminal: false) { bars.append($0) },
                emitter: MCPProgressEmitter(enabled: false),
                line: { lines.append($0) }
            ),
            interval: .milliseconds(1)
        )
    }

    @Test("--wait follows two jobs to done, with the transcribe bars, and reports each entry and export once they land")
    func followsTwoJobsToDone() async throws {
        let lines = Written()
        let bars = Written()
        let script = Script([
            [Self.old, .init(id: "A", path: Self.a, status: "transcribing"), .init(id: "B", path: Self.b, status: "pending")],
            [Self.old, .init(id: "A", path: Self.a, status: "transcribing", progress: 0.5, stage: "transcribing", remainingSeconds: 30),
             .init(id: "B", path: Self.b, status: "pending")],
            [Self.old, .init(id: "A", path: Self.a, status: "done", progress: 1), .init(id: "B", path: Self.b, status: "pending")],
            [Self.old, .init(id: "A", path: Self.a, status: "done", progress: 1, entryID: "E1", exported: ["/Out/a.srt"]),
             .init(id: "B", path: Self.b, status: "transcribing", progress: 1, stage: "transcribing")],
            [Self.old, .init(id: "A", path: Self.a, status: "done", progress: 1, entryID: "E1", exported: ["/Out/a.srt"]),
             .init(id: "B", path: Self.b, status: "done", progress: 1, entryID: "E2", exported: ["/Out/b.srt"], tookSeconds: 75)],
        ])
        let follower = Self.follower(script: script, lines: lines, bars: bars)

        let jobs = try await follower.follow(from: [Self.old, .init(id: "A", path: Self.a, status: "pending"), .init(id: "B", path: Self.b, status: "pending")])

        #expect(jobs.map(\.status) == [.done, .done])
        #expect(jobs.map(\.entryID) == ["E1", "E2"])
        #expect(jobs.map(\.exported) == [["/Out/a.srt"], ["/Out/b.srt"]])
        #expect(AppTranscribe.exitCode(for: jobs) == 0)
        #expect(lines.all == ["▶ a.wav", "✓ a.wav → /Out/a.srt", "▶ b.wav", "✓ b.wav → /Out/b.srt", "Transcribed in 1 min 15 s"])
        #expect(bars.all == ["transcribing 50% · about 30 s left\n", "transcribing 100%\n"])
    }

    @Test("a job that fails makes the run exit with 1 and says why")
    func oneFailure() async throws {
        let lines = Written()
        let script = Script([
            [.init(id: "A", path: Self.a, status: "done", entryID: "E1"),
             .init(id: "B", path: Self.b, status: "failed", error: "The file has no audio track.")],
        ])
        let follower = Self.follower(expectedExports: 0, script: script, lines: lines, bars: Written())

        let jobs = try await follower.follow(from: [.init(id: "A", path: Self.a, status: "pending"), .init(id: "B", path: Self.b, status: "pending")])

        #expect(jobs.map(\.status) == [.done, .failed])
        #expect(jobs[1].error == "The file has no audio track.")
        #expect(AppTranscribe.exitCode(for: jobs) == 1)
        #expect(lines.all == ["▶ a.wav", "✓ a.wav", "▶ b.wav", "✘ b.wav: The file has no audio track."])
        let summary = try #require(try JSONSerialization.jsonObject(with: Data(FollowedJob.summary(jobs).utf8)) as? [[String: Any]])
        #expect(summary.map { $0["status"] as? String } == ["done", "failed"])
        #expect(summary.map { $0["entryID"] as? String } == ["E1", nil])
    }

    @Test("a file sent to an online service names it when it starts and in the summary")
    func onlineServiceIsNamed() async throws {
        let lines = Written()
        let row = BatchJobRow(json: ["id": "A", "url": Self.a, "status": "done", "entryID": "E1", "service": "Work OpenAI", "online": true])
        let done = try #require(row)
        let follower = Self.follower(files: [Self.a], expectedExports: 0, script: Script([[done]]), lines: lines, bars: Written())

        let jobs = try await follower.follow(from: [.init(id: "A", path: Self.a, status: "pending")])

        #expect(lines.all == ["▶ a.wav · Work OpenAI", "✓ a.wav"])
        let summary = try JSONSerialization.jsonObject(with: Data(FollowedJob.summary(jobs).utf8)) as? [[String: Any]]
        #expect(summary?.first?["service"] as? String == "Work OpenAI")
    }

    @Test("a file Parola holds is followed once its row shows up; one that never had a row is reported skipped")
    func heldAndSkipped() async throws {
        let c = "/Lectures/c.wav"
        let script = Script([
            [],
            [.init(id: "A", path: Self.a, status: "transcribing")],
            [.init(id: "A", path: Self.a, status: "done", entryID: "E1")],
        ])
        let follower = Self.follower(files: [Self.a, c], held: 1, expectedExports: 0, script: script, lines: Written(), bars: Written())

        let jobs = try await follower.follow(from: [])

        #expect(jobs.map(\.status) == [.done, .skipped])
        #expect(AppTranscribe.exitCode(for: jobs) == 0)
        #expect(AppTranscribe.exitCode(for: [FollowedJob(file: c, status: .skipped)]) == 1)
        #expect(AppTranscribe.exitCode(for: [FollowedJob(file: c, status: .held)]) == 0)
    }

    @Test("a file the app refused makes the run exit with 1, with --wait or without")
    func refusedFileFails() {
        let notes = "/Lectures/notes.pdf"
        let sent = AppTranscribe.SentFiles(
            queued: QueuedFiles(files: [Self.a, notes], before: []),
            rows: [.init(id: "A", path: Self.a, status: "pending")], held: 0, refused: [notes]
        )
        #expect(sent.snapshot.map(\.status) == [.pending, .refused])
        let followed = sent.markingRefused([FollowedJob(file: Self.a, status: .done), FollowedJob(file: notes, status: .skipped)])
        #expect(followed.map(\.status) == [.done, .refused])
        #expect(AppTranscribe.exitCode(for: followed) == 1)
    }

    private struct StoppedWaiting: Error {}
    private struct StillWaiting: Error {}

    private static func following(_ follower: AppJobFollower, from rows: [BatchJobRow] = []) async throws -> [FollowedJob] {
        try await withThrowingTaskGroup(of: [FollowedJob].self) { group in
            group.addTask { try await follower.follow(from: rows) }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                throw StillWaiting()
            }
            defer { group.cancelAll() }
            return try #require(try await group.next())
        }
    }

    @Test("held files that never get a row are reported skipped once Parola is idle, and the call returns")
    func heldFilesEndWhenParolaIsIdle() async throws {
        let c = "/Lectures/c.wav"
        let script = Script([
            [],
            [.init(id: "A", path: Self.a, status: "transcribing")],
            [.init(id: "A", path: Self.a, status: "done", entryID: "E1")],
        ])
        let follower = Self.follower(files: [Self.a, c], held: 2, expectedExports: 0, script: script, lines: Written(), bars: Written(), isIdle: { script.atEnd })

        let jobs = try await Self.following(follower)

        #expect(jobs.map(\.status) == [.done, .skipped])
        #expect(jobs.map(\.file) == [Self.a, c])
        let summary = try JSONSerialization.jsonObject(with: Data(FollowedJob.summary(jobs).utf8)) as? [[String: Any]]
        #expect(summary?.map { $0["status"] as? String } == ["done", "skipped"])
        #expect(AppTranscribe.exitCode(for: jobs) == 0)
    }

    @Test("held files keep the call waiting while Parola is recording or running a file")
    func heldFilesKeepWaitingWhileBusy() async throws {
        let c = "/Lectures/c.wav"
        let script = Script([[.init(id: "A", path: Self.a, status: "done", entryID: "E1")]])
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let follower = Self.follower(files: [Self.a, c], held: 2, expectedExports: 0, script: script, lines: Written(), bars: Written(), isIdle: {
            let count = checks.withLock { value -> Int in value += 1; return value }
            if count >= 25 { throw StoppedWaiting() }
            return false
        })

        await #expect(throws: StoppedWaiting.self) { try await Self.following(follower, from: [.init(id: "A", path: Self.a, status: "pending")]) }
        #expect(checks.withLock { $0 } == 25)
    }

    @Test("Parola counts as busy while it records or transcribes, and idle otherwise")
    func busyStates() {
        #expect(AppTranscribe.isBusy(["phase": "transcribing"]))
        #expect(AppTranscribe.isBusy(["phase": "recording"]))
        for state in ["arming", "recording", "paused", "finishing", "transcribing"] {
            #expect(AppTranscribe.isBusy(["phase": "idle", "recording": ["state": state]]), "a take that is \(state)")
        }
        #expect(!AppTranscribe.isBusy(["phase": "idle", "recording": NSNull()]))
        #expect(!AppTranscribe.isBusy(["phase": "ready"]))
    }

    @Test("a take that landed or failed stays in getState and does not count as busy")
    func landedTakeIsIdle() {
        #expect(!AppTranscribe.isBusy(["phase": "ready", "recording": ["state": "done"]]))
        #expect(!AppTranscribe.isBusy(["phase": "failed", "recording": ["state": "failed"]]))
        #expect(!AppTranscribe.isBusy(["phase": "idle", "recording": ["source": "microphone"]]))
        #expect(AppTranscribe.isBusy(["phase": "transcribing", "recording": ["state": "done"]]))
    }

    @Test("files parked or being checked for duplicates count as busy, and an app that does not send the count is read as having none")
    func filesWaitingAreBusy() {
        #expect(AppTranscribe.isBusy(["phase": "ready", "recording": NSNull(), "batchFilesWaiting": 2]))
        #expect(!AppTranscribe.isBusy(["phase": "ready", "recording": NSNull(), "batchFilesWaiting": 0]))
        #expect(!AppTranscribe.isBusy(["phase": "ready", "recording": ["state": "done"]]))
    }

    @Test("a done job without its entry is reported once the settle limit passes; a row that leaves the queue is removed")
    func settleLimitAndRemoved() async throws {
        let lines = Written()
        let script = Script([[.init(id: "A", path: Self.a, status: "done")]])
        var follower = Self.follower(script: script, lines: lines, bars: Written())
        follower.settleLimit = .milliseconds(20)

        let jobs = try await follower.follow(from: [.init(id: "A", path: Self.a, status: "pending"), .init(id: "B", path: Self.b, status: "pending")])

        #expect(jobs.map(\.status) == [.done, .removed])
        #expect(jobs[0].entryID == nil)
        #expect(AppTranscribe.exitCode(for: jobs) == 1)
        #expect(lines.all.contains("⨯ b.wav: removed from the queue"))
    }

    @Test("the arguments come from the JSON given, from stdin for - or a pipe, and default to an empty object")
    func argumentsJSON() throws {
        let piped = { Data(#"{"limit": 2}"#.utf8) }
        let none: () -> Data? = { nil }

        #expect(try AppSend.argumentsJSON(#"{"id":"A"}"#, stdin: none) == Data(#"{"id":"A"}"#.utf8))
        #expect(try AppSend.argumentsJSON("-", stdin: piped) == Data(#"{"limit": 2}"#.utf8))
        #expect(try AppSend.argumentsJSON(nil, stdin: piped) == Data(#"{"limit": 2}"#.utf8))
        #expect(try AppSend.argumentsJSON(nil, stdin: none) == Data("{}".utf8))
        #expect(try AppSend.argumentsJSON(nil, stdin: { Data(" \n".utf8) }) == Data("{}".utf8))
        #expect(throws: ExitCode.self) { try AppSend.argumentsJSON("[1, 2]", stdin: none) }
    }

    @Test("a failed call says whether Parola is closed or its bridge is off, and passes the app's own refusal through")
    func failureMessages() {
        let unreachable = BridgeClient.BridgeNotRunning()
        #expect(AppCallFailure.message(for: unreachable, appRunning: false).hasPrefix("Parola isn't running. Open it, and turn on the MCP automation bridge in Settings → MCP & Automation"))
        #expect(AppCallFailure.message(for: unreachable, appRunning: true) == "Parola's automation bridge is off. Turn on the MCP automation bridge in Settings → MCP & Automation.")
        let stale = BridgeClient.BridgeNotRunning(detail: "The bridge files in Caches/Parola were left by a dead instance (pid 4).")
        #expect(AppCallFailure.message(for: stale, appRunning: true) == "Parola's automation bridge isn't reachable. The bridge files in Caches/Parola were left by a dead instance (pid 4).")
        #expect(AppCallFailure.message(for: BridgeClient.BridgeFailure(message: "[PERMISSION] Not allowed.", code: "PERMISSION"), appRunning: true) == "[PERMISSION] Not allowed.")
    }

    @Test("app runs a bridge command, transcribe is its own subcommand, and --list stands alone")
    func routing() throws {
        let call = try #require(try App.parseAsRoot(["getState", #"{"a":1}"#]) as? AppSend)
        #expect(call.command == "getState")
        #expect(call.arguments == #"{"a":1}"#)
        #expect(try App.parseAsRoot(["--list"]) is AppSend)
        #expect(try App.parseAsRoot(["send", "ping"]) is AppSend)
        #expect(throws: (any Error).self) { try App.parseAsRoot(["--list", "ping"]) }
        #expect(throws: (any Error).self) { try App.parseAsRoot([]) }

        let transcribe = try #require(try App.parseAsRoot(["transcribe", "a.wav", "b.wav", "-l", "en", "-f", "srt", "-f", "txt", "--output-dir", "/Out", "--wait"]) as? AppTranscribe)
        #expect(transcribe.files == ["a.wav", "b.wav"])
        #expect(transcribe.wait)
        #expect(transcribe.choices.language == "en")
        #expect(transcribe.choices.exportFormats == ["srt", "txt"])
        #expect(transcribe.choices.exportDir == "/Out")
        #expect(transcribe.choices.model == nil)
    }
}

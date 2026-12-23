import ArgumentParser
import Foundation
import os
import ParolaCore
import ParolaMCP
#if canImport(AppKit)
import AppKit
#endif

struct App: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "app",
        abstract: "Drive the running Parola app over its automation bridge.",
        discussion: """
        The bridge has to be on: Settings → MCP & Automation → MCP automation bridge. A command that records audio or \
        uses a file asks you in Parola first, once per launch. `parola app <command> [json]` is `parola app send`.
        """,
        subcommands: [AppSend.self, AppTranscribe.self],
        defaultSubcommand: AppSend.self
    )
}

struct AppSend: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "send",
        abstract: "Send one command to the running app and print its reply as JSON.",
        discussion: "`parola app --list` lists the commands; docs/test-bridge.md describes them."
    )

    @Flag(help: "List the commands the running app serves.")
    var list: Bool = false

    @Argument(help: "A command, such as ping, getState or getBatchJobs.")
    var command: String?

    @Argument(help: ArgumentHelp(
        "The command's arguments as a JSON object, such as '{\"limit\": 5}'. - reads them from stdin, as leaving them out does when stdin is a pipe or a file.",
        valueName: "json"
    ))
    var arguments: String?

    func validate() throws {
        if list, command != nil { throw ValidationError("--list takes no command.") }
        if !list, command == nil { throw ValidationError("Name a command, or pass --list to see them.") }
    }

    func run() async throws {
        let bridge = AppBridge()
        do {
            guard let command else {
                print(Self.listing(try await bridge.handshake()))
                return
            }
            let json = try Self.argumentsJSON(arguments, stdin: Self.stdinIfPiped(arguments))
            print(try await bridge.callText(command, argsJSON: json))
        } catch let exit as ExitCode {
            throw exit
        } catch {
            throw AppCallFailure.report(error)
        }
    }

    /// One command per line, each with its summary where there is one.
    static func listing(_ handshake: AppBridge.Handshake) -> String {
        let width = min(32, handshake.commands.map(\.count).max() ?? 0)
        return handshake.commands.map { command in
            guard let summary = handshake.summary(of: command) else { return command }
            return command.padding(toLength: max(width, command.count), withPad: " ", startingAt: 0) + "  " + summary
        }.joined(separator: "\n")
    }

    /// The argument when it is JSON, or stdin's bytes for `-` and for no argument beside a pipe or a file; `{}` otherwise.
    static func argumentsJSON(_ given: String?, stdin: () -> Data?) throws -> Data {
        let raw: Data
        if let given, given != "-" {
            raw = Data(given.utf8)
        } else if let piped = stdin() {
            raw = piped
        } else {
            return Data("{}".utf8)
        }
        if String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return Data("{}".utf8) }
        guard (try? JSONSerialization.jsonObject(with: raw)) is [String: Any] else {
            throw usageError("The arguments have to be a JSON object, such as '{\"limit\": 5}'.")
        }
        return raw
    }

    static func stdinIfPiped(_ given: String?) -> () -> Data? {
        {
            var info = stat()
            let piped = fstat(STDIN_FILENO, &info) == 0 && [S_IFIFO, S_IFREG].contains(info.st_mode & S_IFMT)
            guard given == "-" || piped else { return nil }
            return FileHandle.standardInput.readDataToEndOfFile()
        }
    }
}

/// What `parola app` says when a call fails: the app's own message, or how to reach the app, on stderr with exit code 1.
enum AppCallFailure {
    static func message(for error: any Error, appRunning: Bool) -> String {
        guard let unreachable = error as? BridgeClient.BridgeNotRunning else { return error.localizedDescription }
        guard appRunning else {
            return "Parola isn't running. Open it, and turn on the MCP automation bridge in Settings → MCP & Automation if it is off."
        }
        if let detail = unreachable.detail { return "Parola's automation bridge isn't reachable. \(detail)" }
        return "Parola's automation bridge is off. Turn on the MCP automation bridge in Settings → MCP & Automation."
    }

    /// `unreachable` goes in front of the message when the app never got the call.
    static func report(_ error: any Error, unreachable: String = "") -> ExitCode {
        let lead = error is BridgeClient.BridgeNotRunning ? unreachable : ""
        stderr("Error: \(lead)\(message(for: error, appRunning: appIsRunning()))")
        return .failure
    }

    private static func appIsRunning() -> Bool {
        #if canImport(AppKit)
        !NSRunningApplication.runningApplications(withBundleIdentifier: AppLauncher.defaultBundleID).isEmpty
        #else
        true
        #endif
    }
}

struct AppTranscribe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Queue files in the running Parola app, and with --wait follow them until they are done.",
        discussion: """
        The files join the app's Queue, run on this Mac and land in its library, as files dropped on its Add to Queue \
        half do. --language, --model, --format and --output-dir apply to these files only and leave the app's settings \
        alone. At the end, stdout gets a JSON array with each file's job id, status, library entry id and exported files. \
        Ctrl-C stops following and leaves the files in the queue.
        """
    )

    @Argument(help: "Audio or video files to queue.")
    var files: [String]

    @Option(name: .shortAndLong, help: "Language code for these files (en, it, fr, ...), or auto. Defaults to the language picked in the app.")
    var language: String?

    @Option(name: .shortAndLong, help: "Id of a model installed in the app, for these files. Defaults to the model picked in the app.")
    var model: String?

    @Option(name: [.customShort("f"), .customLong("format")], help: "A format to export these files in, once per format: txt | md | html | docx | pdf | csv | tsv | srt | vtt | json | jsonl | fcpxml | lrc | dote | avid. Defaults to the formats picked for the Queue.")
    var formats: [ExportFormat] = []

    @Option(name: .long, help: "Folder the exports go to. Defaults to beside each file.")
    var outputDir: String?

    @Flag(help: "Wait for the answer to Parola's question about automation using files, then follow the files with a progress bar until each is done. Exits with 1 when any of them failed or Parola refused one.")
    var wait: Bool = false

    @Flag(help: "Emit NDJSON progress on stderr and one MCP-shaped JSON content block on stdout.")
    var mcp: Bool = false

    static let consentWait: Duration = AppBridge.longestConsentWait

    func validate() throws {
        if files.isEmpty { throw ValidationError("Give at least one file.") }
    }

    func run() async throws {
        let paths = try queuedPaths()
        let notes = Notes(printing: !mcp)
        let output = FollowOutput.standard(mcp: mcp)
        let bridge = AppBridge(bridge: BridgeClient(timeout: 300))
        let choices = self.choices
        let consentWait = wait ? Self.consentWait : nil
        let sent: SentFiles
        do {
            sent = try await untilInterrupted {
                try await Self.send(paths, choices: choices, consentWait: consentWait, bridge: bridge) { notes.add($0) }
            }
        } catch is Interrupted {
            stderr("Stopped. Files Parola had already queued stay in its queue.")
            throw ExitCode(130)
        } catch {
            throw AppCallFailure.report(error)
        }
        if sent.held > 0 {
            notes.add("Parola holds \(sent.held) of these files until the recording or the transcription it is running ends.")
        }

        var jobs: [FollowedJob]
        if wait {
            let follower = AppJobFollower(
                queued: sent.queued, held: sent.held, expectedExports: formats.isEmpty ? nil : formats.count,
                poll: { BatchJobRow.rows(from: try await bridge.call("getBatchJobs")) },
                isIdle: { !Self.isBusy(try await bridge.call("getState") as? [String: Any] ?? [:]) }, output: output
            )
            do {
                jobs = try await untilInterrupted { try await follower.follow(from: sent.rows) }
            } catch is Interrupted {
                stderr("Stopped following. The files stay in Parola's queue; `parola app getBatchJobs` shows how they are doing.")
                throw ExitCode(130)
            } catch {
                throw AppCallFailure.report(error)
            }
        } else {
            jobs = sent.snapshot
        }

        jobs = sent.markingRefused(jobs)
        for job in jobs where job.status == .refused {
            output.line("⨯ \(URL(fileURLWithPath: job.file).lastPathComponent): refused; Parola can't open it")
        }
        for job in jobs where job.status == .skipped {
            output.line("⨯ \(URL(fileURLWithPath: job.file).lastPathComponent): not queued; Parola skips a file its library already holds and one it can't open")
        }
        let summary = FollowedJob.summary(jobs)
        let code = Self.exitCode(for: jobs)
        if mcp {
            output.emitter.result(text: summary, notes: notes.all, isError: code != 0)
        } else {
            print(summary)
        }
        if code != 0 { throw ExitCode(code) }
    }

    var choices: AppBridge.BatchChoices {
        AppBridge.BatchChoices(
            language: language,
            model: model,
            exportFormats: formats.isEmpty ? nil : formats.map(\.rawValue),
            exportDir: outputDir.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        )
    }

    /// Absolute paths, each once, checked here so a typo is said before Parola asks anything.
    func queuedPaths() throws -> [String] {
        var seen: Set<String> = []
        return try files.compactMap { raw in
            let url = URL(fileURLWithPath: raw).standardizedFileURL
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else {
                throw usageError("File not found: \(url.path)")
            }
            if isFolder.boolValue, !Transcribe.isPackage(url) {
                throw usageError("\(url.path) is a folder. Give the files in it.")
            }
            return seen.insert(url.path).inserted ? url.path : nil
        }
    }

    /// 1 when a file failed, was cancelled or left the queue, or when Parola neither queued nor held any of them.
    static func exitCode(for jobs: [FollowedJob]) -> Int32 {
        if jobs.contains(where: \.didNotFinish) { return 1 }
        if !jobs.contains(where: { $0.id != nil || $0.status == .held }) { return 1 }
        return 0
    }

    struct SentFiles: Sendable {
        let queued: QueuedFiles
        let rows: [BatchJobRow]
        let held: Int
        var refused: Set<String> = []

        func markingRefused(_ jobs: [FollowedJob]) -> [FollowedJob] {
            jobs.map { refused.contains($0.file) ? FollowedJob(file: $0.file, status: .refused) : $0 }
        }

        /// Where each file stands right after the call, for a run without --wait.
        var snapshot: [FollowedJob] {
            let byFile = queued.match(rows, duplicatesSkipped: 0).rows
            let unmatched = queued.files.filter { byFile[$0] == nil && !refused.contains($0) }
            return markingRefused(queued.files.map { file in
                guard let row = byFile[file] else {
                    return FollowedJob(file: file, status: held == unmatched.count ? .held : .skipped)
                }
                return FollowedJob(
                    file: file, id: row.id, status: FollowedJob.Status(rawValue: row.status) ?? .pending, service: row.service
                )
            })
        }
    }

    /// The queue's ids before the call, the call itself, and the queue after it, with how many files Parola holds back.
    /// Parola holds a call's new files, all of them, while a take or a single file's run is on and the queue has stopped;
    /// a file it skips as a duplicate or can't open gets no row either.
    static func send(
        _ paths: [String], choices: AppBridge.BatchChoices, consentWait: Duration?, bridge: AppBridge,
        note: @escaping @Sendable (String) -> Void
    ) async throws -> SentFiles {
        let before = Set(BatchJobRow.rows(from: try await bridge.call("getBatchJobs")).map(\.id))
        let reply = try await bridge.startBatch(paths: paths, choices: choices, consentWait: consentWait, note: note)
        let refusedPaths = Set(((reply as? [String: Any])?["refused"] as? [String] ?? []).map(QueuedFiles.resolved))
        let refused = Set(paths.filter { refusedPaths.contains(QueuedFiles.resolved($0)) })
        let rows = BatchJobRow.rows(from: try await bridge.call("getBatchJobs"))
        let queued = QueuedFiles(files: paths, before: before)
        guard queued.match(rows, duplicatesSkipped: 0).rows.isEmpty,
              let state = try? await bridge.call("getState") as? [String: Any], isBusy(state)
        else { return SentFiles(queued: queued, rows: rows, held: 0, refused: refused) }
        let duplicates = (try? await bridge.call("getDuplicateImport") as? [String: Any])?["batchDuplicatesSkipped"] as? Int ?? 0
        let held = max(0, queued.match(rows, duplicatesSkipped: duplicates).held - refused.count)
        return SentFiles(queued: queued, rows: rows, held: held, refused: refused)
    }

    /// A take that landed or failed stays in `recording` until the next one, so only its live states count.
    static func isBusy(_ state: [String: Any]) -> Bool {
        let liveTakeStates = ["arming", "recording", "paused", "finishing", "transcribing"]
        let takeState = (state["recording"] as? [String: Any])?["state"] as? String
        return ["transcribing", "recording"].contains(state["phase"] as? String)
            || takeState.map(liveTakeStates.contains) == true
            || (state["batchFilesWaiting"] as? Int ?? 0) > 0
    }

    /// One-line notes: on stderr as they come, or kept for the `--mcp` result block.
    final class Notes: Sendable {
        private let printing: Bool
        private let kept = OSAllocatedUnfairLock<[String]>(initialState: [])

        init(printing: Bool) { self.printing = printing }

        var all: [String] { kept.withLock { $0 } }

        func add(_ note: String) {
            if printing { stderr("note: \(note)") } else { kept.withLock { $0.append(note) } }
        }
    }
}

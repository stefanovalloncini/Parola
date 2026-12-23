import ArgumentParser
import Foundation
import os
import ParolaCore

func stderr(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
}

/// A mistake in what was typed, found once a command runs: the message and exit code 64. A ValidationError thrown from
/// `run()` would also print the top-level `parola <subcommand>` usage, which points nowhere useful.
func usageError(_ message: String) -> ExitCode {
    stderr("Error: \(message)")
    return .validationFailure
}

/// Checked before any work starts, so a mistyped `-o` doesn't throw away a finished transcript or a whole recording.
func requireOutputFolder(for output: String?) throws {
    guard let output else { return }
    let folder = URL(fileURLWithPath: output).deletingLastPathComponent()
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
        throw usageError("Folder not found: \(folder.path)")
    }
}

/// A model the catalog doesn't list and this Mac doesn't hold is a typo: said before anything reaches the network.
func requireKnownModel(_ id: String?) throws {
    guard let id, ModelCatalog.variant(id: id) == nil, !ModelStore.shared.isInstalled(id) else { return }
    if let close = ModelCatalog.closestMatch(for: id) {
        throw usageError("Unknown model \"\(id)\". Did you mean \"\(close.id)\"?")
    }
    throw usageError("Unknown model \"\(id)\". Run `parola models list` to see the models.")
}

/// Runs `body` with the process's stdout (fd 1) pointed at stderr, then restores it. FluidAudio's
/// Parakeet models make the CoreML runtime print `E5RT …` shape-inference chatter straight to fd 1
/// on the first inference; without this the noise lands in the transcript we print to stdout and
/// breaks machine-readable output (`parola transcribe -f json | jq` chokes on the leading text).
func withStdoutRedirectedToStderr<T>(_ body: () async throws -> T) async rethrows -> T {
    fflush(stdout)
    let savedStdout = dup(STDOUT_FILENO)
    dup2(STDERR_FILENO, STDOUT_FILENO)
    defer {
        fflush(stdout)
        dup2(savedStdout, STDOUT_FILENO)
        close(savedStdout)
    }
    return try await body()
}

/// The notice for a run about to proceed as English on an English-only model instead of silently
/// probing a language it can't act on. nil for a multilingual model. The CLI refuses an explicit
/// `-l` on the wrong language elsewhere; this only covers the auto-language case.
func englishOnlyAutoNoticeText(model: String) -> String? {
    guard let variant = ModelCatalog.variant(id: model),
          ModelCatalog.staticCapabilities(for: variant)?.supportedLanguages.isEnglishOnly == true
    else { return nil }
    return "\(variant.displayName) only transcribes English; transcribing as English. Pass -l to pick a multilingual model."
}

func printEnglishOnlyAutoNotice(model: String) {
    if let text = englishOnlyAutoNoticeText(model: model) {
        stderr(text)
    }
}

/// The library a command reads: the `--library` folder when one is given, the app's otherwise.
func libraryStore(at path: String?) -> LibraryStore {
    if let path { LibraryStore.sharedLibraryOverride = URL(fileURLWithPath: path, isDirectory: true) }
    return .shared
}

/// `libraryStore` for a command that only reads: a `--library` folder that isn't there is a typo, not an empty library.
func existingLibraryStore(at path: String?) throws -> LibraryStore {
    if let path {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
            throw usageError("There is no library folder at \(path).")
        }
    }
    return libraryStore(at: path)
}

func humanBytes(_ bytes: Int) -> String {
    Measurement(value: Double(bytes), unit: UnitInformationStorage.bytes)
        .formatted(.byteCount(style: .file))
}

extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }
}

/// Where the bars go: a terminal gets one line redrawn in place, a log or a pipe a whole line at each 10 %.
struct ProgressOutput: Sendable {
    let isTerminal: Bool
    let write: @Sendable (String) -> Void

    static let standardError = ProgressOutput(isTerminal: isatty(STDERR_FILENO) == 1) {
        FileHandle.standardError.write(Data($0.utf8))
    }
}

/// A bar on stderr, drawn once per whole percent and written under a lock, so the closing newline lands last.
final class ProgressReporter: Sendable {
    private struct State {
        var shown = -1
        var finished = false
    }

    private let label: String
    private let output: ProgressOutput
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(label: String, output: ProgressOutput = .standardError) {
        self.label = label
        self.output = output
    }

    /// `note` follows the percentage, such as the time left; a terminal line with one is cleared to its end, as notes vary in length.
    func update(_ fraction: Double, note: String? = nil) {
        guard fraction.isFinite else { return }
        let suffix = note.map { " · \($0)" } ?? ""
        state.withLock { state in
            let pct = max(0, min(100, Int(fraction * 100)))
            guard !state.finished else { return }
            if output.isTerminal {
                guard pct != state.shown else { return }
                state.shown = pct
                let bars = pct / 5
                let bar = String(repeating: "█", count: bars) + String(repeating: "·", count: 20 - bars)
                output.write("\r\(label) [\(bar)] \(pct)%\(suffix)\(note == nil ? "" : "\u{1B}[K")")
            } else {
                let tenth = pct / 10 * 10
                guard tenth > state.shown else { return }
                state.shown = tenth
                output.write("\(label) \(tenth)%\(suffix)\n")
            }
        }
    }

    func finish() {
        state.withLock { state in
            guard !state.finished else { return }
            state.finished = true
            if output.isTerminal, state.shown >= 0 { output.write("\n") }
        }
    }
}

func awaitStop(seconds: Double?) async {
    let stop = AsyncSignalStream(signal: SIGINT)
    let timer: Task<Void, Never>? = seconds.map { secs in
        Task {
            try? await Task.sleep(for: .seconds(secs), clock: ContinuousClock())
            stop.fire()
        }
    }
    await stop.wait()
    timer?.cancel()
    stop.close()
}

struct Interrupted: Error {}

/// Runs `body` until SIGINT/SIGTERM, which cancels it and waits for it to unwind before throwing `Interrupted`.
/// A value `body` still finishes with after the signal goes to `abandon`, so whatever it holds can be cleaned up.
func untilInterrupted<T: Sendable>(
    abandoning abandon: @escaping @Sendable (T) -> Void = { _ in },
    _ body: @escaping @Sendable () async throws -> T
) async throws -> T {
    let signals = [AsyncSignalStream(signal: SIGINT), AsyncSignalStream(signal: SIGTERM)]
    defer { for stream in signals { stream.close() } }
    return try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { try await body() }
        for stream in signals {
            group.addTask {
                await stream.wait()
                return nil
            }
        }
        // Wakes whichever waiter is still parked, or the group would wait on it forever.
        defer { for stream in signals { stream.fire() } }
        let first = try await group.next() ?? nil
        group.cancelAll()
        guard let first else {
            for stream in signals { stream.fire() }
            while let late = await group.nextResult() {
                if case .success(let value?) = late { abandon(value) }
            }
            throw Interrupted()
        }
        return first
    }
}

/// While alive, SIGINT or SIGTERM runs `cleanup` and ends the process with 130, the status a shell gives an interrupted command.
final class InterruptCleanup: Sendable {
    private let streams: [AsyncSignalStream]
    private let watchers: [Task<Void, Never>]

    /// `_exit`, not `exit`: the engines still run on other threads, and `exit` would tear down statics they use.
    init(_ cleanup: @escaping @Sendable () -> Void, ending: @escaping @Sendable (Int32) -> Void = { _exit($0) }) {
        let streams = [AsyncSignalStream(signal: SIGINT), AsyncSignalStream(signal: SIGTERM)]
        self.streams = streams
        watchers = streams.map { stream in
            Task.detached {
                await stream.wait()
                guard !Task.isCancelled else { return }
                cleanup()
                ending(130)
            }
        }
    }

    func stop() {
        for watcher in watchers { watcher.cancel() }
        for stream in streams {
            stream.fire()
            stream.close()
        }
    }
}

/// While alive, a first SIGINT runs `stop` and a second ends the process with 130, as `InterruptCleanup` does.
final class StopThenInterrupt: Sendable {
    private let stream: AsyncSignalStream
    private let watcher: Task<Void, Never>
    private let interrupted: OSAllocatedUnfairLock<Bool>

    init(stop: @escaping @Sendable () -> Void, ending: @escaping @Sendable (Int32) -> Void = { _exit($0) }) {
        let stream = AsyncSignalStream(signal: SIGINT)
        let interrupted = OSAllocatedUnfairLock(initialState: false)
        self.stream = stream
        self.interrupted = interrupted
        watcher = Task.detached {
            await stream.wait()
            guard !Task.isCancelled else { return }
            interrupted.withLock { $0 = true }
            stop()
            await stream.wait()
            guard !Task.isCancelled else { return }
            ending(130)
        }
    }

    var wasInterrupted: Bool { interrupted.withLock { $0 } }

    /// Lets go of SIGINT; whichever wait the watcher is parked in is woken so it can see the cancel.
    func end() {
        watcher.cancel()
        stream.fire()
        stream.fire()
        stream.close()
    }
}

/// Unchecked Sendable: `semaphore` and the `closed` lock synchronise themselves; `source` is `let` and thread-safe.
final class AsyncSignalStream: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let source: DispatchSourceSignal
    private let sig: Int32
    private let closed = OSAllocatedUnfairLock(initialState: false)

    init(signal sig: Int32) {
        self.sig = sig
        IgnoredSignals.hold(sig)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
        self.source = source
        source.setEventHandler { [semaphore] in semaphore.signal() }
        source.resume()
    }

    func wait() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                self.semaphore.wait()
                cont.resume()
            }
        }
    }

    func fire() {
        semaphore.signal()
    }

    /// Called by the owner when its wait ends, since `deinit` can run after the owner has returned; a second call does nothing.
    func close() {
        let first = closed.withLock { closed in
            defer { closed = true }
            return !closed
        }
        guard first else { return }
        source.cancel()
        IgnoredSignals.release(sig)
    }

    deinit {
        close()
    }
}

/// A signal is ignored, so only the dispatch sources hear it, while any stream for it is open; the last close gives it back.
enum IgnoredSignals {
    private static let holds = OSAllocatedUnfairLock<[Int32: Int]>(initialState: [:])

    static func hold(_ sig: Int32) {
        holds.withLock { holds in
            if holds[sig, default: 0] == 0 { signal(sig, SIG_IGN) }
            holds[sig, default: 0] += 1
        }
    }

    static func release(_ sig: Int32) {
        holds.withLock { holds in
            guard let count = holds[sig], count > 0 else { return }
            holds[sig] = count - 1
            if count == 1 { signal(sig, SIG_DFL) }
        }
    }
}

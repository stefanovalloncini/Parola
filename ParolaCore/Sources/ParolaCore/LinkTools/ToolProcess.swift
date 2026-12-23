#if os(macOS)
import Foundation

/// A run of a helper program (a `--version` probe, `ditto`, ffmpeg) with a time limit, ended with the task that started it.
enum ToolProcess {
    enum Ending: Equatable, Sendable {
        case exited(Int32)
        case timedOut
        case failedToStart
    }

    struct Result: Equatable, Sendable {
        var ending: Ending
        /// The first non-empty line of stdout, when the run asked for it.
        var firstLine: String?
    }

    static func run(
        _ path: String,
        _ arguments: [String],
        environment: [String: String]? = nil,
        budget: Duration,
        clock: any Clock<Duration> = ContinuousClock(),
        capturesFirstLine: Bool = false,
        output: FileHandle = .nullDevice,
        errors: FileHandle = .nullDevice
    ) async throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        process.standardError = errors
        var lines: PipeLines?
        if capturesFirstLine {
            let pipe = Pipe()
            process.standardOutput = pipe
            lines = PipeLines(pipe)
        } else {
            process.standardOutput = output
        }
        let exit: ExitSignal
        do {
            exit = try YouTubeProcess.start(process)
        } catch {
            lines?.stop()
            return Result(ending: .failedToStart, firstLine: nil)
        }

        let reader = lines.map { lines in
            Task<String?, Never> {
                var first: String?
                for await line in lines.stream where first == nil {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { first = trimmed }
                }
                return first
            }
        }

        enum Race { case exited, outOfTime, cancelled }
        let race = await withTaskGroup(of: Race.self) { group in
            group.addTask {
                await exit.wait()
                return .exited
            }
            group.addTask {
                do {
                    try await clock.sleep(for: budget)
                    return .outOfTime
                } catch {
                    return .cancelled
                }
            }
            let first = await group.next() ?? .exited
            if first != .exited { stop(process) }
            group.cancelAll()
            return first
        }

        // A child that inherited the pipe would hold it open past the exit, so the reader gets two seconds.
        var firstLine: String?
        if let reader {
            let drained = await AsyncTimeout.run(.seconds(2), clock: clock) { () async -> Bool in
                _ = await reader.value
                return true
            }
            if drained == nil { lines?.stop() }
            firstLine = await reader.value
        }
        switch race {
        case .exited: return Result(ending: .exited(process.terminationStatus), firstLine: firstLine)
        case .outOfTime: return Result(ending: .timedOut, firstLine: firstLine)
        case .cancelled: throw CancellationError()
        }
    }

    /// SIGTERM reaches the tool's whole process group, a PyInstaller build's worker included; five seconds on, SIGKILL does.
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(5)) {
            kill(-pid, SIGKILL)
        }
    }
}
#endif

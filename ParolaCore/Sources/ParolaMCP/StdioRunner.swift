import Darwin
import Foundation
import ParolaCore

/// Drives an `MCPServer` from line-delimited JSON-RPC over stdin/stdout.
public enum StdioRunner {
    public static func run(server: MCPServer) async {
        let protocolFD: Int32
        if let diverted = divertStdout() {
            protocolFD = diverted
        } else {
            protocolFD = STDOUT_FILENO
            log("could not move stdout aside; protocol frames stay on stdout")
        }
        let decoder = JSONDecoder()

        log("parola-mcp listening on stdio")
        Task { await sweepLeftovers() }

        installSignalHandlers()

        // Closing stdin unblocks the reader after a shutdown response is written from a spawned
        // task; the same trick the signal handlers use ends the line sequence and exits the loop.
        let dispatcher = RequestDispatcher(
            server: server,
            output: { Self.write($0, to: protocolFD) },
            onShutdown: { close(fileno(stdin)) }
        )

        do {
            for try await line in FileHandle.standardInput.bytes.lines {
                guard !Task.isCancelled, await !server.shouldExit else { break }
                if line.isEmpty { continue }
                guard let data = line.data(using: .utf8) else { continue }

                do {
                    let request = try decoder.decode(JSONRPCRequest.self, from: data)
                    await dispatcher.dispatch(request)
                } catch {
                    let envelopeID = Self.recoverRequestID(from: data)
                    await dispatcher.emit(JSONRPCResponse.failure(
                        id: envelopeID,
                        code: RPCErrorCode.parseError,
                        message: "Parse error: \(error.localizedDescription)"
                    ))
                }
            }
        } catch {
            // The line iterator throws EBADF once the signal handler closes stdin; treat as EOF.
        }

        ParolaLog.notice(.cli, "stdin closed, shutting down")
        await dispatcher.cancelAll()
        drainOutput()
        await ParolaLog.flush()
    }

    /// What a killed server's conversations left in the temporary folder; the app's and the command line's stay.
    static func sweepLeftovers(in temp: URL = FileManager.default.temporaryDirectory) async {
        await ConversationScratch.sweep(in: temp, prefix: ConversationScratch.mcpPrefix)
    }

    /// Second-pass parse so a malformed body still surfaces the envelope id, letting the client correlate the error.
    static func recoverRequestID(from data: Data) -> JSONRPCID? {
        struct Envelope: Decodable {
            let id: JSONRPCID?
        }
        return try? JSONDecoder().decode(Envelope.self, from: data).id
    }

    /// Keeps a private copy of `stdoutFD` for protocol frames and points `stdoutFD` at `stderrFD`, so whatever else prints lands on stderr; nil when a descriptor call fails.
    static func divertStdout(_ stdoutFD: Int32 = STDOUT_FILENO, to stderrFD: Int32 = STDERR_FILENO) -> Int32? {
        fflush(stdout)
        let protocolFD = fcntl(stdoutFD, F_DUPFD_CLOEXEC, 0)
        guard protocolFD >= 0 else { return nil }
        guard dup2(stderrFD, stdoutFD) >= 0 else {
            close(protocolFD)
            return nil
        }
        return protocolFD
    }

    private static let writer = DispatchQueue(label: "app.parola.mcp.stdout")

    /// Queued, not written inline: a client that stops draining the protocol pipe blocks it, and the caller is the dispatcher actor.
    static func write(_ message: JSONRPCMessage, to protocolFD: Int32) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        do {
            let line = try encoder.encode(message) + Data([0x0A])
            writer.async {
                do {
                    try FileHandle(fileDescriptor: protocolFD, closeOnDealloc: false).write(contentsOf: line)
                } catch {
                    log("write error: \(error)")
                }
            }
        } catch {
            log("encode error: \(error)")
        }
    }

    static func drainOutput() {
        writer.sync {}
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    /// Closes stdin on SIGINT/SIGTERM so the line sequence ends and the loop exits cleanly instead of aborting mid-write.
    private static func installSignalHandlers() {
        let handler: @convention(c) (Int32) -> Void = { _ in
            close(fileno(stdin))
        }
        signal(SIGINT, handler)
        signal(SIGTERM, handler)
        // A dead client closes stdout; writing to it raises SIGPIPE, which would crash instead of exit.
        signal(SIGPIPE, SIG_IGN)
    }
}

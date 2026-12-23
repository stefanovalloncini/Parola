#if os(macOS)
import Foundation

/// Connects programs to Parola's MCP server and removes them again.
///
/// Claude Code and Codex change their settings with their own commands, since they write those files while they run.
/// Cursor has no such command, so its file is edited here. Either way a dated copy of the file comes first, and an entry
/// that isn't Parola's is only ever replaced when the caller names the very entry it means.
public struct ProgramConnector: Sendable {
    private let places: ProgramPlaces
    private let server: String
    private let budget: Duration

    /// `server` is the path of `parola-mcp`; `budget` is how long a program's own command may take.
    public init(places: ProgramPlaces, server: String, budget: Duration = .seconds(10)) {
        self.places = places
        self.server = server
        self.budget = budget
    }

    public func connection(to program: MCPProgram) async throws -> ProgramConnection {
        guard let command = await find(program) else { return .notFound }
        guard let entry = try await entry(in: program, command: command) else { return .notConnected }
        return isOurs(entry) ? .connected(hasTimeLimit: entry.hasTimeLimit) : .other(entry)
    }

    /// Adds Parola's entry. `shown` is the foreign entry the person agreed to replace; any other one stays.
    public func connect(_ program: MCPProgram, replacing shown: MCPServerEntry? = nil) async throws {
        guard let command = await find(program) else { throw ProgramConnectionFailure.refused }
        if program == .cursor {
            return try await offActorThrowingIO { try connectInFile(places.settingsFile(of: program), replacing: shown) }
        }
        let current = try await entry(in: program, command: command)
        if let current {
            if isOurs(current) { return }
            guard current == shown else { throw ProgramConnectionFailure.changed }
        }
        let copy = try await keepCopy(of: program, holdsForeignEntry: current != nil)
        guard current != nil, let copy else { return try await add(to: program, command: command) }
        do {
            // `claude mcp add` refuses a name that is taken; `codex mcp add` writes over it.
            if program == .claudeCode { try await remove(from: program, command: command) }
            try await add(to: program, command: command)
        } catch {
            throw ProgramConnectionFailure.oldEntryMayBeGone(copy: copy)
        }
    }

    /// Takes Parola's entry out and leaves the rest. An entry that starts something else stays.
    public func disconnect(_ program: MCPProgram) async throws {
        guard let command = await find(program) else { throw ProgramConnectionFailure.refused }
        if program == .cursor {
            return try await offActorThrowingIO { try disconnectInFile(places.settingsFile(of: program)) }
        }
        guard let current = try await entry(in: program, command: command) else { return }
        guard isOurs(current) else { throw ProgramConnectionFailure.changed }
        try await keepCopy(of: program, holdsForeignEntry: false)
        try await remove(from: program, command: command)
    }

    // MARK: - The entry

    /// `parola-mcp` alone is what Connect writes; `parola mcp` is the same server as the documentation starts it.
    private func isOurs(_ entry: MCPServerEntry) -> Bool {
        guard !entry.hasExtras, entry.url == nil else { return false }
        if entry.command == server { return entry.arguments.isEmpty }
        let tool = URL(fileURLWithPath: server).deletingLastPathComponent().appending(path: "parola", directoryHint: .notDirectory)
        return entry.command == tool.path && entry.arguments == ["mcp"]
    }

    private func find(_ program: MCPProgram) async -> String? {
        await offActorIO { places.find(program) }
    }

    private func entry(in program: MCPProgram, command: String) async throws -> MCPServerEntry? {
        guard program == .codex else {
            return try await offActorThrowingIO {
                try places.settingsFile(of: program).read(followingLinks: program != .cursor).flatMap { try MCPServersJSON($0).entry }
            }
        }
        let answer = try await run(command, ["mcp", "get", MCPServersJSON.name, "--json"])
        switch answer.ending {
        case .exited(0):
            guard let server = try? JSONSerialization.jsonObject(with: answer.output) as? [String: Any],
                  let entry = MCPServerEntry(codex: server)
            else { throw ProgramConnectionFailure.unanswered }
            return entry
        case .exited where answer.errors.contains("No MCP server named"):
            return nil
        case .timedOut:
            throw ProgramConnectionFailure.timedOut
        case .exited, .failedToStart:
            throw ProgramConnectionFailure.unanswered
        }
    }

    // MARK: - Cursor's file

    private func connectInFile(_ file: ProgramSettingsFile, replacing shown: MCPServerEntry?) throws {
        let old = try file.read()
        let list = try MCPServersJSON(old ?? Data())
        if let current = list.entry {
            if isOurs(current) { return }
            guard current == shown else { throw ProgramConnectionFailure.changed }
        }
        let new = try list.connecting(server)
        if let old { try file.keepCopy(of: old, holdsForeignEntry: list.entry != nil) } else { try file.makeFolder() }
        try file.replace(old, with: new)
    }

    /// When nothing has changed since Connect, the bytes from before it come back, or no file if there was none.
    private func disconnectInFile(_ file: ProgramSettingsFile) throws {
        guard let old = try file.read() else { return }
        let list = try MCPServersJSON(old)
        guard let current = list.entry else { return }
        guard isOurs(current) else { throw ProgramConnectionFailure.changed }
        var new: Data? = try list.disconnecting()
        if let before = file.copies().lazy.compactMap({ try? Data(contentsOf: $0) }).first(where: { connected($0) == old }) {
            new = before
        } else if connected(Data()) == old {
            new = nil
        }
        try file.keepCopy(of: old)
        try file.replace(old, with: new)
    }

    /// What Connect makes of settings without a `parola` entry.
    private func connected(_ data: Data) -> Data? {
        guard let list = try? MCPServersJSON(data), list.entry == nil else { return nil }
        return try? list.connecting(server)
    }

    // MARK: - A program's own command

    private struct Answer: Sendable {
        var ending: ToolProcess.Ending
        var output: Data
        var errors: String

        var failure: ProgramConnectionFailure { ending == .timedOut ? .timedOut : .refused }
    }

    private func add(to program: MCPProgram, command: String) async throws {
        let scope = program == .claudeCode ? ["--transport", "stdio", "--scope", "user"] : []
        let answer = try await run(command, ["mcp", "add"] + scope + [MCPServersJSON.name, "--", server])
        guard let added = try? await entry(in: program, command: command), isOurs(added) else { throw answer.failure }
    }

    private func remove(from program: MCPProgram, command: String) async throws {
        let scope = program == .claudeCode ? ["--scope", "user"] : []
        let answer = try await run(command, ["mcp", "remove", MCPServersJSON.name] + scope)
        // Settings that can't be read now don't show the change either, and it is too late to say they were left alone.
        do {
            if try await entry(in: program, command: command) == nil { return }
        } catch {}
        throw answer.failure
    }

    /// Nil when there is no file to copy yet.
    @discardableResult
    private func keepCopy(of program: MCPProgram, holdsForeignEntry: Bool) async throws -> URL? {
        try await offActorThrowingIO {
            let file = places.settingsFile(of: program)
            return try file.read(followingLinks: true).map { try file.keepCopy(of: $0, holdsForeignEntry: holdsForeignEntry) }
        }
    }

    /// Runs the command itself, with no shell in between.
    private func run(_ command: String, _ arguments: [String]) async throws -> Answer {
        let folder = FileManager.default.temporaryDirectory.appending(path: "parola-program-\(UUID().uuidString)", directoryHint: .isDirectory)
        let output = folder.appending(path: "output", directoryHint: .notDirectory)
        let errors = folder.appending(path: "errors", directoryHint: .notDirectory)
        // What a program prints about an entry can hold its keys, so only this account can read it, and not for long.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        for file in [output, errors] { try Data().write(to: file) }
        let result = try await ToolProcess.run(
            command, arguments, environment: places.environment(running: command), budget: budget,
            output: FileHandle(forWritingTo: output), errors: FileHandle(forWritingTo: errors)
        )
        return Answer(
            ending: result.ending,
            output: (try? Data(contentsOf: output)) ?? Data(),
            errors: (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
        )
    }
}
#endif

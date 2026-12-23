#if os(macOS)
import Foundation

/// A program that can use Parola's MCP server and that Parola knows how to connect.
public enum MCPProgram: String, CaseIterable, Identifiable, Sendable, LogSafe {
    case claudeCode
    case cursor
    case codex

    public var id: Self { self }
    public var logToken: String { rawValue }

    /// The file its own servers are listed in, inside the home folder.
    public var settingsPath: String {
        switch self {
        case .claudeCode: ".claude.json"
        case .cursor: ".cursor/mcp.json"
        case .codex: ".codex/config.toml"
        }
    }
}

/// What a server entry in a program's settings starts.
public struct MCPServerEntry: Equatable, Sendable {
    public var command: String?
    public var arguments: [String]
    public var url: String?
    /// It carries something Parola's own entry never has, such as environment variables.
    public var hasExtras: Bool

    public init(command: String?, arguments: [String] = [], url: String? = nil, hasExtras: Bool = false) {
        self.command = command
        self.arguments = arguments
        self.url = url
        self.hasExtras = hasExtras
    }

    /// Reads a decoded JSON value; one that isn't an object is an entry with nothing but extras.
    init(json value: Any?) {
        let object = value as? [String: Any]
        let listed = object?["args"] as? [String]
        self.init(command: object?["command"] as? String, arguments: listed ?? [], url: object?["url"] as? String)
        hasExtras = object == nil || (object?["args"] != nil && listed == nil) || (object ?? [:]).contains { key, value in
            switch key {
            case "command", "args", "url": false
            case "type": value as? String != "stdio"
            default: !Self.isEmpty(value)
            }
        }
    }

    /// The command line or the address, for showing on one line.
    public var summary: String {
        let started = ([command].compactMap { $0 } + arguments).joined(separator: " ")
        return started.isEmpty ? url ?? "…" : started
    }

    private static func isEmpty(_ value: Any) -> Bool {
        value is NSNull || (value as? [Any])?.isEmpty == true || (value as? [String: Any])?.isEmpty == true
    }
}

/// Where a program stands with Parola.
public enum ProgramConnection: Equatable, Sendable {
    /// The program, or the command that changes its settings, isn't on this Mac.
    case notFound
    case notConnected
    case connected
    /// Its settings have a `parola` entry that starts something other than this copy of Parola.
    case other(MCPServerEntry)
}

/// Why a program's settings were left alone.
public enum ProgramConnectionFailure: String, Error, Sendable, LogSafe {
    /// They don't parse, list two entries under one name, or are far bigger than settings should be.
    case unreadable
    /// The file is a link, or not a plain file.
    case link
    /// They were changed by someone else while Parola was working on them.
    case changed
    case cannotWrite
    /// The program's own command gave no answer in time.
    case timedOut
    /// The program's own command ran, and the change isn't in its settings.
    case refused

    public var logToken: String { rawValue }
}
#endif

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
    /// It carries something Parola's own entry never has, such as environment variables, or it is switched off.
    public var hasExtras: Bool
    /// It sets how long one call may take, as Settings advises for Codex, so that alone doesn't make it someone else's.
    var hasTimeLimit = false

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

    /// Reads what `codex mcp get --json` prints: what the server starts, and beside it a switch and limits, null when unset.
    init?(codex server: [String: Any]) {
        guard let transport = server["transport"] else { return nil }
        self.init(json: transport)
        let limits = ["enabled_tools", "disabled_tools", "startup_timeout_sec"].compactMap { server[$0] }
        if server["enabled"] as? Bool == false || limits.contains(where: { !($0 is NSNull) }) { hasExtras = true }
        hasTimeLimit = server["tool_timeout_sec"] is NSNumber
    }

    /// It keeps Parola's server inside chosen folders, a limit Parola's own entry doesn't have.
    public var isLimitedToFolders: Bool {
        arguments.contains { $0 == "--allow" || $0.hasPrefix("--allow=") || $0.contains("--allow ") }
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
    /// `hasTimeLimit` when the entry also sets how long one call may take, which goes when the entry does.
    case connected(hasTimeLimit: Bool)
    /// Its settings have a `parola` entry that starts something other than this copy of Parola.
    case other(MCPServerEntry)
}

/// Why a program's settings couldn't be read, or why a change to them didn't happen or can't be vouched for.
public enum ProgramConnectionFailure: Error, Equatable, Sendable, LogSafe {
    /// They don't parse, list two entries under one name, or are far bigger than settings should be.
    case unreadable
    /// The file is a link, or not a plain file.
    case link
    /// They were changed by someone else while Parola was working on them.
    case changed
    case cannotWrite
    /// The program's own command gave no answer in time.
    case timedOut
    /// The program's own command couldn't say what its settings hold. Nothing was asked of it but that.
    case unanswered
    /// The program's own command was to make the change, and its settings don't show it.
    case refused
    /// Replace went wrong once the entry that was there could be gone. `copy` is the file from before.
    case oldEntryMayBeGone(copy: URL)

    public var logToken: String {
        switch self {
        case .unreadable: "unreadable"
        case .link: "link"
        case .changed: "changed"
        case .cannotWrite: "cannotWrite"
        case .timedOut: "timedOut"
        case .unanswered: "unanswered"
        case .refused: "refused"
        case .oldEntryMayBeGone: "oldEntryMayBeGone"
        }
    }
}
#endif

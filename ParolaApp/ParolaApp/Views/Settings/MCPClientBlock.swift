import Foundation

/// The lines that connect a program to parola-mcp, in the form that program's own settings file takes.
enum MCPClientBlock: CaseIterable, Identifiable {
    case claudeCode
    case codex

    var id: Self { self }

    var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        }
    }

    var note: String {
        switch self {
        case .claudeCode:
            String(localized: "Paste this into .mcp.json in your project's folder. Programs with an mcpServers list in their settings take the same block.")
        case .codex:
            String(localized: "Paste this at the end of ~/.codex/config.toml.")
        }
    }

    func text(command path: String) -> String {
        let command = Self.quoted(path)
        switch self {
        case .claudeCode:
            return """
            {
              "mcpServers": {
                "parola": {
                  "command": \(command),
                  "args": [],
                  "env": {}
                }
              }
            }
            """
        case .codex:
            return """
            [mcp_servers.parola]
            command = \(command)
            """
        }
    }

    /// JSON and TOML escape a backslash and a double quote the same way.
    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

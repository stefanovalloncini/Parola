import Foundation
import ParolaCore

/// The lines that connect a program to parola-mcp by hand, in the form that program's own settings file takes.
extension MCPProgram {
    var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .cursor: "Cursor"
        case .codex: "Codex"
        }
    }

    var note: String {
        switch self {
        case .claudeCode:
            String(localized: "Paste this into .mcp.json in your project's folder. Programs with an mcpServers list in their settings take the same block.")
        case .cursor:
            String(localized: "Paste this into ~/.cursor/mcp.json. If the file already lists servers, add only the parola part.")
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
        case .cursor:
            return """
            {
              "mcpServers": {
                "parola": {
                  "type": "stdio",
                  "command": \(command),
                  "args": []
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

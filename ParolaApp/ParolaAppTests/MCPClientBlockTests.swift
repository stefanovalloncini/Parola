import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("Settings blocks for other programs")
struct MCPClientBlockTests {
    private static let path = #"/Applications/My "Apps" \ Tools/Parola.app/Contents/Helpers/parola-mcp"#

    @Test("Claude Code's block is JSON whose mcpServers list starts parola-mcp at its path")
    func claudeCode() throws {
        let block = MCPProgram.claudeCode.text(command: Self.path)
        let root = try #require(try JSONSerialization.jsonObject(with: Data(block.utf8)) as? [String: Any])
        let servers = try #require(root["mcpServers"] as? [String: Any])
        let parola = try #require(servers["parola"] as? [String: Any])
        #expect(parola["command"] as? String == Self.path)
        #expect(parola["args"] as? [String] == [])
    }

    @Test("Cursor's block is the settings file Connect writes when there is none")
    func cursor() throws {
        let block = MCPProgram.cursor.text(command: Self.path)
        let root = try #require(try JSONSerialization.jsonObject(with: Data(block.utf8)) as? [String: Any])
        let servers = try #require(root["mcpServers"] as? [String: Any])
        let parola = try #require(servers["parola"] as? [String: Any])
        #expect(parola["type"] as? String == "stdio")
        #expect(parola["command"] as? String == Self.path)
        #expect(parola["args"] as? [String] == [])
    }

    @Test("Codex's block is the TOML table its config.toml takes, the path escaped")
    func codex() {
        #expect(MCPProgram.codex.text(command: Self.path) == #"""
        [mcp_servers.parola]
        command = "/Applications/My \"Apps\" \\ Tools/Parola.app/Contents/Helpers/parola-mcp"
        """#)
    }
}

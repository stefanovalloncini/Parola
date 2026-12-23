#if os(macOS)
import Foundation
import Testing
@testable import ParolaCore

/// Every file here is inside a made-up home folder, and only commands put there can run.
@Suite("Connecting other programs to Parola", .timeLimit(.minutes(1)))
struct ProgramConnectorTests {
    private static let server = "/Applications/Parola.app/Contents/Helpers/parola-mcp"

    private final class Home {
        let url = FileManager.default.temporaryDirectory.appending(path: "parola-programs-\(UUID().uuidString)", directoryHint: .isDirectory)
        let connector: ProgramConnector

        init(budget: Duration = .seconds(20)) throws {
            connector = ProgramConnector(places: .confined(to: url), server: ProgramConnectorTests.server, budget: budget)
            try FileManager.default.createDirectory(at: url.appending(path: ".cursor"), withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        func file(_ program: MCPProgram) -> URL { url.appending(path: program.settingsPath, directoryHint: .notDirectory) }

        func write(_ text: String, for program: MCPProgram = .cursor, permissions: Int = 0o600) throws {
            let file = file(program)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
        }

        func text(_ program: MCPProgram = .cursor) -> String? { try? String(contentsOf: file(program), encoding: .utf8) }

        func copies(_ program: MCPProgram = .cursor) -> [URL] {
            ProgramSettingsFile(url: file(program), largest: 1 << 20).copies()
        }

        func copiedTexts(_ program: MCPProgram = .cursor) -> [String] {
            copies(program).compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        }

        func connectFailure(_ program: MCPProgram, replacing shown: MCPServerEntry? = nil) async -> ProgramConnectionFailure? {
            do {
                try await connector.connect(program, replacing: shown)
                return nil
            } catch {
                return error as? ProgramConnectionFailure
            }
        }

        func disconnectFailure(_ program: MCPProgram) async -> ProgramConnectionFailure? {
            do {
                try await connector.disconnect(program)
                return nil
            } catch {
                return error as? ProgramConnectionFailure
            }
        }

        /// A stand-in for a program's command: it notes each call in `calls` before it does `body`.
        func install(_ command: String, _ body: String) throws {
            let folder = url.appending(path: ".local/bin", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let script = folder.appending(path: command)
            try Data("#!/bin/sh\necho \"$*\" >> \"$HOME/calls\"\n\(body)\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }

        func calls() -> [String] {
            let text = (try? String(contentsOf: url.appending(path: "calls"), encoding: .utf8)) ?? ""
            return text.split(separator: "\n").map(String.init)
        }
    }

    private static let busy = """
    // My servers
    {
        "theme" :  "dark", /* keep */
        "mcpServers": {
            "files" : { "command": "npx", "args": [ "-y", "files // not a comment" ], },   // the "parola" of files
            "web":{"url":"https://example.com/mcp"} // last one

        },
        "numbers": [1.50, 2e3,],
    }

    """

    // MARK: - Cursor's file

    @Test("connecting keeps every other byte, comments and odd spacing included, and removing gives the first bytes back")
    func keepsEveryOtherByte() async throws {
        let home = try Home()
        try home.write(Self.busy)

        try await home.connector.connect(.cursor)

        let entry = """

                "parola": {
                    "type": "stdio",
                    "command": "\(Self.server)",
                    "args": []
                }
        """
        let web = #""web":{"url":"https://example.com/mcp"}"#
        let expected = Self.busy
            .replacingOccurrences(of: web, with: web + ",")
            .replacingOccurrences(of: "// last one", with: "// last one" + entry)
        #expect(home.text() == expected)
        #expect(try await home.connector.connection(to: .cursor) == .connected)

        for copy in home.copies() { try FileManager.default.removeItem(at: copy) }
        try await home.connector.disconnect(.cursor)
        #expect(home.text() == Self.busy)
        #expect(try await home.connector.connection(to: .cursor) == .notConnected)
    }

    @Test("connect, then remove, gives back the very bytes", arguments: [
        "{}", "{ }\n", "{\n}\n", #"{"mcpServers": {}}"#, #"{"mcpServers":{"a":{"command":"b"}}}"#,
        "{\n\t\"mcpServers\": {\n\t}\n}", "{\r\n  \"mcpServers\": {\r\n    \"a\": {} // one\r\n  }\r\n}\r\n",
        "{\n  \"mcpServers\": {\n    // none yet\n  }\n}\n", "{\n  \"mcpServers\": {\n    \"a\": {},\n  },\n}\n",
        "{\n  \"mcpServers\": {\"a\": {}}\n}\n", "{\n  \"other\": true\n}\n",
    ])
    func roundTrip(_ before: String) async throws {
        let home = try Home()
        try home.write(before)
        try await home.connector.connect(.cursor)
        #expect(try await home.connector.connection(to: .cursor) == .connected)
        try await home.connector.disconnect(.cursor)
        #expect(home.text() == before)
    }

    @Test("removing takes out the entry wherever it stands, and nothing it leaves ends up inside a comment")
    func removesFromAnyPlace() throws {
        let entry = #""parola": {"command": "x"}"#
        let cases = [
            ("{\"mcpServers\": {\n  // ours\n  \(entry), \"b\": {}\n}}", "{\"mcpServers\": {\n  // ours\n \"b\": {}\n}}"),
            ("{\"mcpServers\": {\"a\": {}, // a's\n\(entry)}}", "{\"mcpServers\": {\"a\": {} // a's\n}}"),
            ("{\"mcpServers\": {\n  \(entry),\n  \"b\": {}\n}}", "{\"mcpServers\": {\n  \"b\": {}\n}}"),
            ("{\"mcpServers\": {\"a\": {}, \(entry) /* x */ , \"b\": {}}}", "{\"mcpServers\": {\"a\": {}, /* x */  \"b\": {}}}"),
        ]
        for (before, after) in cases {
            let left = try MCPServersJSON(Data(before.utf8)).disconnecting()
            #expect(String(decoding: left, as: UTF8.self) == after)
        }
    }

    @Test("with no settings file, connecting makes one and removing takes it away again")
    func noFile() async throws {
        let home = try Home()
        try await home.connector.connect(.cursor)
        #expect(home.text() == """
        {
          "mcpServers": {
            "parola": {
              "type": "stdio",
              "command": "\(Self.server)",
              "args": []
            }
          }
        }

        """)
        try await home.connector.disconnect(.cursor)
        #expect(home.text() == nil)
    }

    @Test("a file that can't be read for certain stays as it is, with no copy made", arguments: [
        #"{"mcpServers": {"a": {}"#, #"{"mcpServers": []}"#, #"{"mcpServers": {}, "mcpServers": {}}"#, "[]", "", "{,}", "{} {}",
        #"{"mcpServers": {"parola": {}, "parola": {}}}"#, "{\"a\": 1 /* open", "{\"a\": \"open}",
    ])
    func leavesABrokenFile(_ broken: String) async throws {
        let home = try Home()
        try home.write(broken)
        #expect(await home.connectFailure(.cursor) == .unreadable)
        #expect(await home.disconnectFailure(.cursor) == .unreadable)
        #expect(home.text() == broken)
        #expect(home.copies().isEmpty)
    }

    @Test("a link is refused and still leads where it did")
    func refusesALink() async throws {
        let home = try Home()
        let target = home.url.appending(path: "dotfiles.json")
        try Data("{}".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: home.file(.cursor), withDestinationURL: target)
        #expect(await home.connectFailure(.cursor) == .link)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: home.file(.cursor).path) == target.path)
        #expect(try String(contentsOf: target, encoding: .utf8) == "{}")
    }

    @Test("a parola entry that starts something else stays until the person who saw it says replace", arguments: [
        #"{"command": "node", "args": ["server.js"]}"#,
        #"{"command": "/Applications/Parola.app/Contents/Helpers/parola", "args": ["mcp", "--allow", "/tmp"]}"#,
        #"{"command": "/Applications/Parola.app/Contents/Helpers/parola-mcp", "env": {"KEY": "1"}}"#,
        #"{"url": "https://example.com"}"#,
    ])
    func keepsAForeignEntry(_ foreign: String) async throws {
        let home = try Home()
        let before = "{\n  \"mcpServers\": {\n    \"parola\": \(foreign),\n    \"b\": {}\n  }\n}\n"
        try home.write(before)
        guard case .other(let shown) = try await home.connector.connection(to: .cursor) else {
            Issue.record("the entry was taken for Parola's own")
            return
        }
        #expect(await home.connectFailure(.cursor) == .changed)
        #expect(await home.connectFailure(.cursor, replacing: MCPServerEntry(command: "another")) == .changed)
        #expect(await home.disconnectFailure(.cursor) == .changed)
        #expect(home.text() == before)

        try await home.connector.connect(.cursor, replacing: shown)
        #expect(try await home.connector.connection(to: .cursor) == .connected)
        #expect(home.copiedTexts() == [before])
        #expect(home.text()?.contains("\"b\": {}") == true)
    }

    @Test("each change is copied first, the last three copies stay, and permissions carry over")
    func keepsCopies() async throws {
        let home = try Home()
        let mine = home.file(.cursor).deletingLastPathComponent().appending(path: "mcp.json.parola-mine")
        try Data("mine".utf8).write(to: mine)
        var written: [String] = []
        for round in 0..<5 {
            let text = "{\"round\": \(round)}"
            try home.write(text, permissions: 0o640)
            try await home.connector.connect(.cursor)
            written.append(text)
            #expect(home.copiedTexts().first == text)
        }
        #expect(home.copiedTexts() == Array(written.suffix(3).reversed()))
        for file in home.copies() + [home.file(.cursor)] {
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(mode == 0o640)
        }
        #expect(try String(contentsOf: mine, encoding: .utf8) == "mine")
        let names = try FileManager.default.contentsOfDirectory(atPath: home.file(.cursor).deletingLastPathComponent().path)
        #expect(names.count == 5, "a staged file was left behind: \(names)")
    }

    @Test("a file that changed after it was read is not written over")
    func stopsAtAChange() throws {
        let home = try Home()
        try home.write("theirs")
        let file = ProgramSettingsFile(url: home.file(.cursor), largest: 1 << 20)
        #expect(throws: ProgramConnectionFailure.changed) { try file.replace(Data("ours".utf8), with: Data("new".utf8)) }
        #expect(throws: ProgramConnectionFailure.changed) { try file.replace(nil, with: Data("new".utf8)) }
        #expect(throws: ProgramConnectionFailure.changed) { try file.replace(Data("ours".utf8), with: nil) }
        #expect(home.text() == "theirs")
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: home.file(.cursor).path)
        #expect(throws: ProgramConnectionFailure.cannotWrite) { try file.replace(Data("theirs".utf8), with: Data("new".utf8)) }
        #expect(home.text() == "theirs")
    }

    // MARK: - Programs with a command of their own

    private static let claude = #"""
    [ -z "$CLAUDE_CONFIG_DIR" ] || exit 9
    case "$2" in
    add) printf '{"mcpServers":{"parola":{"type":"stdio","command":"%s","args":[],"env":{}}}}' "$9" > "$HOME/.claude.json" ;;
    remove) printf '{"mcpServers":{}}' > "$HOME/.claude.json" ;;
    esac
    """#

    @Test("Claude Code's own command makes the change, for all projects, after a copy of the file")
    func claudeCode() async throws {
        let home = try Home()
        #expect(try await home.connector.connection(to: .claudeCode) == .notFound)
        try home.install("claude", Self.claude)
        let before = #"{"projects":{"/p":{"mcpServers":{"parola":{"command":"x"}}}}}"#
        try home.write(before, for: .claudeCode)
        #expect(try await home.connector.connection(to: .claudeCode) == .notConnected)

        try await home.connector.connect(.claudeCode)
        #expect(try await home.connector.connection(to: .claudeCode) == .connected)
        #expect(home.copiedTexts(.claudeCode) == [before])
        try await home.connector.disconnect(.claudeCode)
        #expect(home.calls() == [
            "mcp add --transport stdio --scope user parola -- \(Self.server)",
            "mcp remove parola --scope user",
        ])
    }

    @Test("a foreign entry in Claude Code is only removed for the one that replaces it")
    func claudeCodeReplaces() async throws {
        let home = try Home()
        try home.install("claude", Self.claude)
        try home.write(#"{"mcpServers":{"parola":{"command":"node"}}}"#, for: .claudeCode)
        #expect(await home.connectFailure(.claudeCode) == .changed)
        #expect(await home.disconnectFailure(.claudeCode) == .changed)
        #expect(home.calls().isEmpty)
        try await home.connector.connect(.claudeCode, replacing: MCPServerEntry(command: "node"))
        #expect(try await home.connector.connection(to: .claudeCode) == .connected)
        let verbs = home.calls().map { String($0.prefix(10)) }
        #expect(verbs == ["mcp remove", "mcp add --"])
    }

    @Test("a command that says it worked and changed nothing is a failure, and so is one that never answers")
    func commandsThatFail() async throws {
        let silent = try Home()
        try silent.install("claude", "exit 0")
        #expect(await silent.connectFailure(.claudeCode) == .refused)
        let stuck = try Home(budget: .seconds(1))
        try stuck.install("claude", "exec sleep 30")
        #expect(await stuck.connectFailure(.claudeCode) == .timedOut)
    }

    private static let codex = #"""
    case "$2" in
    get) if [ -f "$HOME/entry" ]; then cat "$HOME/entry"; else echo "Error: No MCP server named 'parola' found." >&2; exit 1; fi ;;
    add) printf '{"name":"parola","enabled":true,"transport":{"type":"stdio","command":"%s","args":[],"env":null,"env_vars":[],"cwd":null}}' "$5" > "$HOME/entry" ;;
    remove) rm "$HOME/entry" ;;
    esac
    """#

    @Test("Codex's own command reads and makes the change, after a copy of the file")
    func codex() async throws {
        let home = try Home()
        try home.install("codex", Self.codex)
        try home.write("# mine\nmodel = \"x\"\n", for: .codex)
        #expect(try await home.connector.connection(to: .codex) == .notConnected)
        try await home.connector.connect(.codex)
        #expect(try await home.connector.connection(to: .codex) == .connected)
        #expect(home.copiedTexts(.codex) == ["# mine\nmodel = \"x\"\n"])
        try await home.connector.disconnect(.codex)
        #expect(try await home.connector.connection(to: .codex) == .notConnected)
        let changes = home.calls().filter { !$0.hasPrefix("mcp get") }
        #expect(changes == ["mcp add parola -- \(Self.server)", "mcp remove parola"])
    }

    @Test("Codex, whose add writes over an entry, is never asked to add while a foreign one or a broken file is there")
    func codexForeign() async throws {
        let home = try Home()
        try home.install("codex", Self.codex)
        let foreign = #"{"transport":{"type":"stdio","command":"node","args":["s.js"],"env":{"K":"1"}}}"#
        try Data(foreign.utf8).write(to: home.url.appending(path: "entry"))
        let shown = MCPServerEntry(command: "node", arguments: ["s.js"], hasExtras: true)
        #expect(try await home.connector.connection(to: .codex) == .other(shown))
        #expect(await home.connectFailure(.codex) == .changed)
        try home.install("codex", "echo 'Error: config.toml:3: expected a value' >&2; exit 1")
        #expect(await home.connectFailure(.codex) == .unreadable)
        #expect(home.calls().allSatisfy { $0.hasPrefix("mcp get") })
    }
}
#endif

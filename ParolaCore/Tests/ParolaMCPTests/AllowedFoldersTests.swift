import Foundation
import Testing
import ParolaCore
@testable import ParolaMCP

@Suite("mcp --allow")
struct AllowedFoldersTests {
    /// `in` is allowed; `in-twin` and `out` are not. `in/leak` and `in/leak.wav` lead to `out`.
    private struct Tree {
        let root: String
        let allowed: AllowedFolders

        init() throws {
            let fm = FileManager.default
            let made = fm.temporaryDirectory.appending(path: "parola-mcp-allow-\(UUID().uuidString)")
            for folder in ["in", "in-twin", "out"] {
                try fm.createDirectory(at: made.appending(path: folder), withIntermediateDirectories: true)
                try Data("audio".utf8).write(to: made.appending(path: "\(folder)/talk.wav"))
            }
            root = try AllowedFolders([made.path]).list
            try fm.createSymbolicLink(atPath: root + "/in/leak", withDestinationPath: root + "/out")
            try fm.createSymbolicLink(atPath: root + "/in/leak.wav", withDestinationPath: root + "/out/talk.wav")
            try fm.createSymbolicLink(atPath: root + "/in/nowhere.txt", withDestinationPath: root + "/out/new.txt")
            allowed = try AllowedFolders([root + "/in"])
        }

        func remove() { try? FileManager.default.removeItem(atPath: root) }
    }

    @Test("a path inside resolves, whether or not the file is there yet")
    func inside() throws {
        let tree = try Tree()
        defer { tree.remove() }
        #expect(try tree.allowed.resolve(tree.root + "/in/talk.wav") == tree.root + "/in/talk.wav")
        #expect(try tree.allowed.resolve(tree.root + "/in/new/deep/talk.srt") == tree.root + "/in/new/deep/talk.srt")
        #expect(try tree.allowed.resolve(tree.root + "/out/../in/talk.wav") == tree.root + "/in/talk.wav")
    }

    @Test("a path that ends up outside is refused, and the refusal lists the folders", arguments: [
        "/out/talk.wav",
        "/in-twin/talk.wav",
        "/in/../out/talk.wav",
        "/in/new/../../out/talk.wav",
        "/in/leak.wav",
        "/in/leak/talk.wav",
        "/in/leak/new.txt",
        "/in/nowhere.txt",
    ])
    func outside(path: String) throws {
        let tree = try Tree()
        defer { tree.remove() }
        let refusal = try #require(throws: MCPToolError.self) { try tree.allowed.resolve(tree.root + path) }
        #expect(refusal.message.contains("outside the folders"))
        #expect(refusal.message.hasSuffix(tree.root + "/in"))
    }

    @Test("every tool that takes a file refuses one outside, and nothing reaches the app")
    func toolsHoldTheLine() async throws {
        let tree = try Tree()
        defer { tree.remove() }
        let bridge = RecordingBridge()
        let server = MCPServer(libraryStore: scratchLibraryStore(), bridge: bridge, features: .all, allowed: tree.allowed)
        let (inside, outside) = (tree.root + "/in/talk.wav", tree.root + "/out/talk.wav")

        let calls: [(String, [String: Any])] = [
            ("parola_transcribe", ["path": outside]),
            ("parola_transcribe", ["tracks": [["path": inside], ["path": outside, "speaker": "B"]]]),
            ("parola_transcribe", ["path": inside, "output_path": tree.root + "/out/new.txt"]),
            ("parola_summarize", ["path": outside]),
            ("parola_transcribe_file", ["path": outside]),
            ("parola_app_transcribe_file", ["path": outside]),
            ("parola_start_batch", ["paths": [inside, outside]]),
            ("parola_app_start_batch", ["paths": [inside, outside]]),
            ("parola_add_batch_files", ["paths": [inside], "exportDir": tree.root + "/out"]),
        ]
        for (tool, args) in calls {
            let text = try await refusal(tool, args, from: server)
            #expect(text?.contains("outside the folders") == true, "\(tool) \(args): \(text ?? "ran")")
        }
        #expect(try await refusal("parola_start_batch", ["paths": [tree.root + "/in"]], from: server)?.contains("is a folder") == true)
        #expect(try await refusal("parola_app_dispatch", ["command": "getState"], from: server)?.contains("--allow") == true)
        #expect(await bridge.sent.isEmpty)

        #expect(try await refusal("parola_start_batch", ["paths": [tree.root + "/out/../in/talk.wav"]], from: server) == nil)
        #expect(await bridge.sent == [inside])
    }

    private static let editingTools = [
        "parola_rename_entry", "parola_set_entry_labels", "parola_move_entry", "parola_add_entry_note", "parola_add_word", "parola_remove_word",
        "parola_select_model",
    ]
    private static let olderEdits = ["parola_app_restore_entry", "parola_app_summarize_latest_entry"]
    private static let olderDeletesAndSettings = [
        "parola_app_delete_entry", "parola_app_purge_entry", "parola_app_delete_model", "parola_app_set_setting", "parola_app_select_model",
        "parola_app_set_language", "parola_app_set_theme", "parola_app_set_translate", "parola_app_set_use_streaming",
    ]

    @Test("without --allow-edits no tool changes the library, the words or a setting, under any name, and nothing reaches the app")
    func editsAreRefused() async throws {
        let tree = try Tree()
        defer { tree.remove() }
        let bridge = RecordingBridge()
        let server = MCPServer(libraryStore: scratchLibraryStore(), bridge: bridge, features: .all, allowed: tree.allowed, words: { [] })

        for tool in Self.editingTools + Self.olderEdits {
            let text = try await refusal(tool, ["id": "x"], from: server)
            #expect(text?.hasPrefix("\(tool) is off while the server runs with --allow") == true && text?.contains("--allow-edits") == true, "\(tool)")
        }
        for tool in Self.olderDeletesAndSettings + ["parola_app_dispatch"] {
            let text = try await refusal(tool, ["id": "x", "command": "purgeEntry"], from: server)
            #expect(text?.contains("is off while the server runs with --allow") == true, "\(tool)")
        }
        #expect(await bridge.sent.isEmpty)
        #expect(try await refusal("parola_list_words", [:], from: server) == nil)
        #expect(Set(TypedToolRegistry.all.filter { $0.edits != nil }.map(\.name)) == Set(Self.editingTools))
    }

    @Test("--allow-edits lets the edits through, and deleting, settings and any-command calls stay off")
    func editsPassWhenAllowed() async throws {
        let tree = try Tree()
        defer { tree.remove() }
        let bridge = RecordingBridge()
        let allowed = try AllowedFolders([tree.root + "/in"], allowsEdits: true)
        let server = MCPServer(libraryStore: scratchLibraryStore(), bridge: bridge, features: .all, allowed: allowed)

        for tool in Self.olderDeletesAndSettings + ["parola_app_dispatch"] {
            #expect(try await refusal(tool, ["id": "x", "command": "purgeEntry"], from: server) != nil, "\(tool)")
        }
        #expect(await bridge.sent.isEmpty)
        for tool in Self.editingTools + Self.olderEdits {
            #expect(try await refusal(tool, ["id": "x"], from: server) == nil, "\(tool)")
        }
        #expect(await bridge.sent == [
            "renameEntry", "setEntryLabels", "moveEntryToFolder", "addEntryNote", "addWord", "removeWord", "selectModel", "restoreEntry",
            "summarizeLatestEntry",
        ])
        #expect(try await refusal("parola_transcribe_file", ["path": tree.root + "/out/talk.wav"], from: server) != nil)
    }

    /// The error text of a refused call; nil for one that ran.
    private func refusal(_ tool: String, _ args: [String: Any], from server: MCPServer) async throws -> String? {
        let request = JSONRPCRequest(
            jsonrpc: "2.0", id: .int(1), method: "tools/call",
            params: AnyDecodable(["name": tool, "arguments": args] as [String: Any])
        )
        let response = try #require(try await server.handle(request))
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? [String: Any])
        let result = try #require(json["result"] as? [String: Any])
        guard result["isError"] as? Bool == true else { return nil }
        return (result["content"] as? [[String: Any]])?.first?["text"] as? String
    }
}

/// Keeps the `paths` of every call that got through.
private actor RecordingBridge: BridgeProtocol {
    private(set) var sent: [String] = []

    func call(_ cmd: String, argsJSON: Data) async throws -> String {
        let args = try JSONSerialization.jsonObject(with: argsJSON) as? [String: Any]
        sent += args?["paths"] as? [String] ?? [cmd]
        return "{}"
    }
}

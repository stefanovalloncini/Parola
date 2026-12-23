import ArgumentParser
import Foundation
import os
import Testing
import ParolaCore
import ParolaDictation
import ParolaMCP
@testable import parola

@Suite("parola words and parola snippets")
struct WordsCommandTests {
    /// Keeps the commands it was sent; answers as the app does, or not at all when it is closed.
    private final class FakeApp: BridgeProtocol {
        let isOpen: Bool
        private let sent = OSAllocatedUnfairLock<[String]>(initialState: [])
        init(isOpen: Bool = true) { self.isOpen = isOpen }
        var calls: [String] { sent.withLock { $0 } }

        func call(_ cmd: String, argsJSON: Data) async throws -> String {
            guard isOpen else { throw BridgeClient.BridgeNotRunning() }
            let args = try JSONSerialization.jsonObject(with: argsJSON) as? [String: String] ?? [:]
            sent.withLock { $0.append(cmd + " " + args.sorted { $0.key < $1.key }.map(\.value).joined(separator: "|")) }
            let word = #"{"id":"1","heard":"h","written":"w","appliesTo":"both","enabled":true,"starred":false,"regex":false,"used":0}"#
            return #"{"added": true, "word": \#(word)}"#
        }
    }

    private let words = [
        FindReplaceRule(find: "post gress", replace: "Postgres"),
        FindReplaceRule(find: "Acme", replace: "ACME", appliesTo: .dictation),
        FindReplaceRule(find: "acme", replace: "Acme Inc.", appliesTo: .transcripts),
    ]

    @Test("a change is sent to the app that holds the list, by id, and only when it names one entry")
    func changesGoThroughTheApp() async throws {
        let app = FakeApp()
        let bridge = AppBridge(bridge: app)
        _ = try await Words.Add.parse(["cube cuttle", "kubectl", "--applies-to", "dictation"]).add(over: bridge)
        _ = try await Words.Remove.parse(["Post Gress"]).remove(from: words, over: bridge)
        _ = try await Words.Remove.parse([words[2].id.uuidString]).remove(from: words, over: bridge)
        let snippet = Snippet(trigger: "my address", replacement: "12 Main Street")
        _ = try await Snippets.Remove.parse(["My address"]).remove(from: [snippet], over: bridge)
        let expected = [
            "addWord dictation|cube cuttle|kubectl", "removeWord \(words[0].id)", "removeWord \(words[2].id)", "removeSnippet \(snippet.id)",
        ]
        #expect(app.calls == expected)

        for name in ["acme", "nope", UUID().uuidString] {
            await #expect(throws: ExitCode.self) { try await Words.Remove.parse([name]).remove(from: words, over: bridge) }
        }
        #expect(app.calls == expected)
    }

    @Test("with the app closed a change fails instead of writing the app's settings")
    func closedAppChangesNothing() async throws {
        let bridge = AppBridge(bridge: FakeApp(isOpen: false))
        await #expect(throws: ExitCode.self) {
            try await ListEdit.report { try await Words.Add.parse(["a", "b"]).add(over: bridge) }
        }
    }
}

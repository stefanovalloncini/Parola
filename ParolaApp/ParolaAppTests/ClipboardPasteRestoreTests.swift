import AppKit
import Carbon.HIToolbox
import Testing
@testable import Parola

@MainActor
@Suite("Clipboard paste restore")
struct ClipboardPasteRestoreTests {
    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("paste-restore-test-\(UUID())"))
    }

    private func inserter(on pasteboard: NSPasteboard, posts: PostCounter) -> ClipboardPasteInserter {
        ClipboardPasteInserter(
            trustCheck: { true },
            pasteboardName: pasteboard.name,
            restoreDelay: .milliseconds(150),
            postPaste: { posts.count += 1 }
        )
    }

    @MainActor
    final class PostCounter { var count = 0 }

    @Test("a paste puts the earlier clipboard back")
    func restoresAfterOnePaste() async throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("user clip", forType: .string)
        let posts = PostCounter()
        try await inserter(on: pasteboard, posts: posts).insert("first")
        #expect(pasteboard.string(forType: .string) == "first")
        await waitUntil { pasteboard.string(forType: .string) == "user clip" }
        #expect(posts.count == 1)
    }

    @Test("a second paste inside the restore window still restores the user's clipboard, not the first dictation")
    func backToBackPastesKeepTheOriginal() async throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("user clip", forType: .string)
        let posts = PostCounter()
        let inserter = inserter(on: pasteboard, posts: posts)
        try await inserter.insert("first")
        try await inserter.insert("second")
        #expect(pasteboard.string(forType: .string) == "second")
        await waitUntil { pasteboard.string(forType: .string) == "user clip" }
        #expect(posts.count == 2)
    }

    @Test("a take pasted right behind another waits until the app has read the first, with something on the clipboard or nothing", arguments: ["user clip", nil])
    func backToBackPastesAreBothRead(clip: String?) async throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        if let clip { pasteboard.setString(clip, forType: .string) }
        let name = pasteboard.name
        let read = ReadTexts()
        let inserter = ClipboardPasteInserter(trustCheck: { true }, pasteboardName: name, restoreDelay: .milliseconds(150), postPaste: {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                read.texts.append(NSPasteboard(name: name).string(forType: .string))
            }
        })
        try await inserter.insert("first")
        try await inserter.insert("second")
        await waitUntil { read.texts.count == 2 }
        #expect(read.texts == ["first", "second"])
        if let clip { await waitUntil { pasteboard.string(forType: .string) == clip } }
    }

    @MainActor
    final class ReadTexts { var texts: [String?] = [] }

    @Test("a clipboard the user changed after the paste is left alone")
    func changedClipboardIsKept() async throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("user clip", forType: .string)
        let posts = PostCounter()
        let inserter = inserter(on: pasteboard, posts: posts)
        try await inserter.insert("first")
        pasteboard.clearContents()
        pasteboard.setString("copied meanwhile", forType: .string)
        try await inserter.insert("second")
        await settle(for: .milliseconds(400))
        #expect(pasteboard.string(forType: .string) == "copied meanwhile")
    }

    @Test("a copied password is never put back, and the dictated text is marked so clipboard managers skip it")
    func concealedClipboardIsNotRestored() async throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let secret = NSPasteboardItem()
        secret.setString("hunter2", forType: .string)
        secret.setData(Data(), forType: PasteboardSnapshot.concealedType)
        pasteboard.clearContents()
        pasteboard.writeObjects([secret])
        #expect(PasteboardSnapshot.capture(from: pasteboard).isEmpty)

        try await inserter(on: pasteboard, posts: PostCounter()).insert("dictated")
        #expect(PendingPasteRestores.takeReusablePrior(on: pasteboard.name) == nil, "no restore is scheduled")
        #expect(pasteboard.string(forType: .string) == "dictated")
        let types = pasteboard.types ?? []
        for marker in ClipboardPasteInserter.transientMarkers {
            #expect(types.contains(marker))
        }
    }

    @Test("⌘V goes to the key that types v in the current layout")
    func pasteKeyFollowsTheLayout() {
        let ansiV = CGKeyCode(kVK_ANSI_V)
        let period = CGKeyCode(kVK_ANSI_Period)
        #expect(PasteKeyCode.resolve { $0 == ansiV ? "v" : "x" } == ansiV)
        #expect(PasteKeyCode.resolve { $0 == period ? "v" : ($0 == ansiV ? "k" : nil) } == period)
        #expect(PasteKeyCode.resolve { _ in nil } == ansiV)
    }
}

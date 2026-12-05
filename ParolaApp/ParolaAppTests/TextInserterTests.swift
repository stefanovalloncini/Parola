import AppKit
import Foundation
import Testing
@testable import Parola
import ParolaDictation
import os

@Suite("Text inserters", .serialized)
struct TextInserterTests {
    // The general pasteboard is shared with every other test and process on the Mac.
    @MainActor
    private func makePasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("text-inserter-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setString("earlier clip", forType: .string)
        return pasteboard
    }

    @MainActor
    @Test("untrusted paste leaves the text on the clipboard and throws")
    func untrustedPaste() async throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let inserter = ClipboardPasteInserter(trustCheck: { false }, pasteboardName: pasteboard.name)
        var thrown: Error?
        do {
            try await inserter.insert("dictated text")
        } catch {
            thrown = error
        }
        #expect(thrown is TextInsertionError)
        #expect(pasteboard.string(forType: .string) == "dictated text")
        // Outlasts the 300 ms after which a trusted paste puts the earlier clip back; nothing schedules one here.
        try await Task.sleep(for: .milliseconds(450))
        #expect(pasteboard.string(forType: .string) == "dictated text")
    }

    @MainActor
    @Test("untrusted keystrokes fall back to the clipboard and throw")
    func untrustedKeystrokes() async throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let inserter = KeystrokeTextInserter(trustCheck: { false }, pasteboardName: pasteboard.name)
        var thrown: Error?
        do {
            try await inserter.insert("typed text")
        } catch {
            thrown = error
        }
        #expect(thrown is TextInsertionError)
        #expect(pasteboard.string(forType: .string) == "typed text")
    }

    @Test("the error explains the clipboard recovery")
    func errorCopy() {
        let message = TextInsertionError.accessibilityDenied.localizedDescription
        #expect(message.contains("⌘V"))
    }

    @Test("utf16 batches never split a surrogate pair")
    func batchesKeepScalarsWhole() {
        let text = "1234567😀"
        let batches = KeystrokeTextInserter.utf16Batches(of: text, maxUnits: 8)
        for batch in batches {
            if let last = batch.last {
                #expect(!(0xD800...0xDBFF).contains(last), "batch ends with an unpaired high surrogate")
            }
        }
        #expect(batches.flatMap(\.self) == Array(text.utf16))
    }

    @Test("utf16 batches respect the size cap and round-trip in order")
    func batchesCapAndRoundTrip() {
        let ascii = String(repeating: "a", count: 20)
        #expect(KeystrokeTextInserter.utf16Batches(of: ascii, maxUnits: 8).map(\.count) == [8, 8, 4])

        let emoji = String(repeating: "👍", count: 5)
        let batches = KeystrokeTextInserter.utf16Batches(of: emoji, maxUnits: 8)
        #expect(batches.allSatisfy { $0.count <= 8 && $0.count % 2 == 0 })
        #expect(batches.flatMap(\.self) == Array(emoji.utf16))

        #expect(KeystrokeTextInserter.utf16Batches(of: "", maxUnits: 8).isEmpty)
    }

    @MainActor
    @Test("with no text field focused, nothing is pasted and the text stays on the clipboard")
    func noTextFieldKeepsTheClipboard() async throws {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let posts = OSAllocatedUnfairLock(initialState: 0)
        var inserter = TargetedTextInserter(
            base: ClipboardPasteInserter(trustCheck: { true }, pasteboardName: pasteboard.name, postPaste: { posts.withLock { $0 += 1 } }),
            target: DictationTarget(processID: 41, bundleID: "com.apple.finder"),
            historyKeepsText: true
        )
        inserter.frontmostProcessID = { 41 }
        inserter.focusRefusesText = { _ in true }
        inserter.pasteboardName = pasteboard.name

        await #expect(throws: TextInsertionError.noTextField(inHistory: true)) { try await inserter.insert("dictated text") }

        #expect(posts.withLock { $0 } == 0)
        #expect(PendingPasteRestores.takeReusablePrior(on: pasteboard.name) == nil)
        #expect(pasteboard.string(forType: .string) == "dictated text")
        let message = try #require(TextInsertionError.noTextField(inHistory: true).errorDescription)
        #expect(TextInsertionError.leavesTextOnClipboard(message))
    }

    @Test("typed into a terminal, line breaks become one space each, so a take never runs a line")
    func terminalLineBreaks() {
        let text = "First line.\nSecond line.\r\n\n  Third  \u{2028}end"
        #expect(KeystrokeTextInserter.typedText(text, flattensLineBreaks: true) == "First line. Second line. Third end")
        #expect(KeystrokeTextInserter.typedText(text, flattensLineBreaks: false) == text)
        #expect(KeystrokeTextInserter.typedText("one line", flattensLineBreaks: true) == "one line")
    }
}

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

    @MainActor
    @Test("the ⌘C fallback reads the copied selection and puts back the clipboard the user had")
    func copyFallbackRestoresTheClipboard() async {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        var copier = SelectionCopier(pasteboardName: pasteboard.name, postCopy: {
            pasteboard.clearContents()
            pasteboard.setString("selected words", forType: .string)
        })
        copier.modifiersDown = { false }
        #expect(await copier.copySelection() == "selected words")
        #expect(pasteboard.string(forType: .string) == "earlier clip")

        var nothing = SelectionCopier(pasteboardName: pasteboard.name, postCopy: {}, wait: .milliseconds(60))
        nothing.modifiersDown = { false }
        #expect(await nothing.copySelection() == nil)
        #expect(pasteboard.string(forType: .string) == "earlier clip")
    }

    @MainActor
    @Test("a copied password is never handed on as what the user has copied")
    func copiedPasswordStaysOnTheClipboard() {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        #expect(PendingPasteRestores.userText(on: pasteboard.name) == "earlier clip")
        pasteboard.clearContents()
        pasteboard.setString("hunter2", forType: .string)
        pasteboard.setString("", forType: PasteboardSnapshot.concealedType)
        #expect(PendingPasteRestores.userText(on: pasteboard.name) == nil)
    }

    @MainActor
    @Test("an edit copies with ⌘C only when Accessibility can't tell, and never reads a secure field")
    func editSelectionReaderOrder() async {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let copies = OSAllocatedUnfairLock(initialState: 0)
        var copier = SelectionCopier(pasteboardName: pasteboard.name, postCopy: {
            copies.withLock { $0 += 1 }
            pasteboard.clearContents()
            pasteboard.setString("copied", forType: .string)
        })
        copier.modifiersDown = { false }
        func read(_ answer: AXSelection) async -> EditSelection {
            await EditSelectionReader(accessibility: { answer }, copier: copier).read()
        }
        #expect(await read(.text("ax")) == .text("ax"))
        #expect(await read(.none) == .none)
        #expect(await read(.secure) == .secure)
        #expect(copies.withLock { $0 } == 0)
        #expect(await read(.unknown) == .text("copied"))
        #expect(copies.withLock { $0 } == 1)
        #expect(pasteboard.string(forType: .string) == "earlier clip")
    }

    private static let privateMarks = [PasteboardSnapshot.concealedType] + ClipboardPasteInserter.transientMarkers

    /// A reader over a clipboard on which ⌘C puts a marked secret.
    @MainActor
    private func readingSecret(marked mark: NSPasteboard.PasteboardType, on pasteboard: NSPasteboard, with reader: EditSelectionReader) async -> EditSelection {
        var reader = reader
        reader.accessibility = { .unknown }
        reader.copier.pasteboardName = pasteboard.name
        reader.copier.modifiersDown = { false }
        reader.copier.isFrontmost = { _ in true }
        reader.copier.postCopy = {
            let secret = NSPasteboardItem()
            secret.setString("a password", forType: .string)
            secret.setData(Data(), forType: mark)
            pasteboard.clearContents()
            pasteboard.writeObjects([secret])
        }
        return await reader.read()
    }

    @MainActor
    @Test("an edit never reads what ⌘C brought when it is marked as a password or as put there by an app", arguments: privateMarks)
    func editLeavesMarkedCopies(mark: NSPasteboard.PasteboardType) async {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        #expect(await readingSecret(marked: mark, on: pasteboard, with: EditSelectionReader(targetProcessID: 1)) == .unreadable)
        #expect(pasteboard.string(forType: .string) == "earlier clip")
    }

    @MainActor
    @Test("a question never reads what ⌘C brought when it is marked as a password or as put there by an app", arguments: privateMarks)
    func questionLeavesMarkedCopies(mark: NSPasteboard.PasteboardType) async {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        #expect(await readingSecret(marked: mark, on: pasteboard, with: .forQuestion(in: 1)) == .unreadable)
        #expect(pasteboard.string(forType: .string) == "earlier clip")
    }

    @MainActor
    @Test("something the person copies just after a ⌘C that brought nothing stays on the clipboard")
    func ownCopyIsLeftAlone() async {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        var copier = SelectionCopier(pasteboardName: pasteboard.name, postCopy: {}, wait: .milliseconds(120), lateWatch: .milliseconds(200))
        copier.modifiersDown = { false }
        copier.sinceInput = { 0 }
        #expect(await copier.copySelection() == nil)
        pasteboard.clearContents()
        pasteboard.setString("the person's own copy", forType: .string)
        await settle(for: .milliseconds(300))
        #expect(pasteboard.string(forType: .string) == "the person's own copy")
    }

    @MainActor
    @Test("a question takes neither a copied file nor a whole copied line for a selection")
    func questionIgnoresWhatNobodySelected() {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        func looksSelected(_ text: String) -> Bool {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return SelectionCopier.looksSelected(pasteboard)
        }
        #expect(!looksSelected("let budget = 10\n"))
        #expect(looksSelected("budget"))
        #expect(looksSelected("one line\nand another\n"))
        pasteboard.clearContents()
        pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/report.pdf") as NSURL])
        #expect(!SelectionCopier.looksSelected(pasteboard))
    }

    @MainActor
    @Test("a copy that comes too late reads as unreadable, never as nothing selected, and the clipboard is still put back")
    func lateCopyIsUnreadableAndRestored() async {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let landed = OSAllocatedUnfairLock(initialState: false)
        var copier = SelectionCopier(pasteboardName: pasteboard.name, postCopy: {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                pasteboard.clearContents()
                pasteboard.setString("late selection", forType: .string)
                landed.withLock { $0 = true }
            }
        }, wait: .milliseconds(40))
        copier.modifiersDown = { false }
        copier.sinceInput = { .infinity }
        let reader = EditSelectionReader(accessibility: { .unknown }, copier: copier)
        #expect(await reader.read() == .unreadable)
        await waitUntil { landed.withLock { $0 } && pasteboard.string(forType: .string) == "earlier clip" }
    }

    @MainActor
    @Test("⌘C waits for the trigger's keys to come up and goes only to the app the edit is for")
    func copyWaitsForKeysAndTheTarget() async {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let copies = OSAllocatedUnfairLock(initialState: 0)
        let held = OSAllocatedUnfairLock(initialState: true)
        var copier = SelectionCopier(pasteboardName: pasteboard.name, postCopy: {
            copies.withLock { $0 += 1 }
            pasteboard.clearContents()
            pasteboard.setString("copied", forType: .string)
        }, modifierWait: .milliseconds(60))
        copier.modifiersDown = { held.withLock { $0 } }
        copier.isFrontmost = { $0 == 42 }
        #expect(await copier.copySelection(from: 42) == nil)
        #expect(copies.withLock { $0 } == 0, "a key still held: no ⌘C")

        held.withLock { $0 = false }
        #expect(await copier.copySelection(from: 7) == nil)
        #expect(copies.withLock { $0 } == 0, "another app in front: no ⌘C")

        let release = Task.detached {
            try? await Task.sleep(for: .milliseconds(20))
            held.withLock { $0 = false }
        }
        held.withLock { $0 = true }
        copier.modifierWait = .seconds(2)
        #expect(await copier.copySelection(from: 42) == "copied")
        await release.value
        #expect(pasteboard.string(forType: .string) == "earlier clip")
    }

    @MainActor
    @Test("an edit's text goes on the clipboard instead when the selection changed after it was read")
    func selectionCheckedBeforeInsert() async {
        let pasteboard = makePasteboard()
        defer { pasteboard.releaseGlobally() }
        #expect(!SelectionCheckingInserter.changed(from: "old", to: .text("old")))
        #expect(SelectionCheckingInserter.changed(from: "old", to: .text("other")))
        #expect(SelectionCheckingInserter.changed(from: "old", to: .none))
        #expect(SelectionCheckingInserter.changed(from: nil, to: .text("new pick")))
        #expect(!SelectionCheckingInserter.changed(from: nil, to: .none))
        #expect(!SelectionCheckingInserter.changed(from: "old", to: .unknown))

        let store = CapturedInsertionStore()
        let box = EditSelectionBox()
        box.set("old")
        let inserter = SelectionCheckingInserter(
            base: CapturingTextInserter(store: store), read: box, current: { .text("moved") }, pasteboardName: pasteboard.name
        )
        var thrown: (any Error)?
        do { try await inserter.insert("edited") } catch { thrown = error }
        #expect(thrown as? TextInsertionError == .selectionChanged)
        #expect(pasteboard.string(forType: .string) == "edited")
        #expect(store.all().isEmpty)
    }
}

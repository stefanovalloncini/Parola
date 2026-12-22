import Foundation
import Testing
@testable import ParolaCore
@testable import ParolaDictation

struct StubClipboard: ClipboardReader {
    let value: String?
    func currentText() async -> String? { value }
}

struct StubSelectionSource: DictationContextSource {
    let value: String?
    func currentSelection() async -> String? { value }
    func clipboardContents() async -> String? { nil }
    func windowOCR() async -> String? { nil }
}

@Suite("SnippetExpander")
struct SnippetExpanderTests {
    @Test("replaces a trigger with its replacement on word boundaries")
    func wordBoundedReplace() async {
        let expander = SnippetExpander(snippets: [
            Snippet(trigger: "my email", replacement: "stefano@example.com")
        ])
        let out = await expander.process("Send him my email please")
        #expect(out == "Send him stefano@example.com please")
    }

    @Test("does not replace substring matches across word boundaries")
    func noSubstringMatch() async {
        let expander = SnippetExpander(snippets: [
            Snippet(trigger: "cat", replacement: "🐈")
        ])
        let out = await expander.process("a catalog of cats and one cat")
        #expect(out == "a catalog of cats and one 🐈")
    }

    @Test("expands a trigger that ends with punctuation")
    func punctuationEndedTrigger() async {
        let expander = SnippetExpander(snippets: [
            Snippet(trigger: "brb!", replacement: "be right back!")
        ])
        let out = await expander.process("ok brb! now")
        #expect(out == "ok be right back! now")
    }

    @Test("expands a symbol-only trigger")
    func symbolTrigger() async {
        let expander = SnippetExpander(snippets: [
            Snippet(trigger: ":)", replacement: "🙂")
        ])
        let out = await expander.process("hi :) there")
        #expect(out == "hi 🙂 there")
    }

    @Test("is case-insensitive")
    func caseInsensitive() async {
        let expander = SnippetExpander(snippets: [
            Snippet(trigger: "my email", replacement: "stefano@example.com")
        ])
        let out = await expander.process("Send My Email please")
        #expect(out == "Send stefano@example.com please")
    }

    @Test("ignores disabled snippets")
    func disabledIgnored() async {
        let expander = SnippetExpander(snippets: [
            Snippet(trigger: "my email", replacement: "stefano@example.com", enabled: false)
        ])
        let out = await expander.process("Send him my email please")
        #expect(out == "Send him my email please")
    }

    @Test("expands {{ISODATE}} placeholder")
    func isoDatePlaceholder() async {
        let fixed = Date(timeIntervalSince1970: 1_715_000_000)
        let expander = SnippetExpander(
            snippets: [Snippet(trigger: "today", replacement: "{{ISODATE}}")],
            now: { fixed }
        )
        let out = await expander.process("Schedule for today")
        #expect(out == "Schedule for 2024-05-06")
    }

    @Test("expands {{CLIPBOARD}} placeholder")
    func clipboardPlaceholder() async {
        let expander = SnippetExpander(
            snippets: [Snippet(trigger: "paste", replacement: "{{CLIPBOARD}}")],
            clipboard: StubClipboard(value: "hello world")
        )
        let out = await expander.process("Just paste here")
        #expect(out == "Just hello world here")
    }

    @Test("CompositePostProcessor chains expanders")
    func compositeChains() async {
        let first = SnippetExpander(snippets: [Snippet(trigger: "me", replacement: "Stefano")])
        let second = SnippetExpander(snippets: [Snippet(trigger: "Stefano", replacement: "S.")])
        let composite = CompositePostProcessor([first, second])
        let out = await composite.process("hello me")
        #expect(out == "hello S.")
    }

    @Test("expands {{SELECTION}} from the selection source")
    func selectionPlaceholder() async {
        let expander = SnippetExpander(
            snippets: [Snippet(trigger: "quote", replacement: "> {{SELECTION}}")],
            selectionSource: StubSelectionSource(value: "hi there")
        )
        let out = await expander.process("Please quote here")
        #expect(out == "Please > hi there here")
    }

    @Test("{{SELECTION}} is empty when the take's app has none")
    func selectionOfAnotherAppIsEmpty() async {
        let expander = SnippetExpander(
            snippets: [Snippet(trigger: "quote", replacement: "[{{SELECTION}}]")],
            selectionSource: StubSelectionSource(value: nil)
        )
        #expect(await expander.process("quote") == "[]")
    }

    @Test("expands {{APP}} to the take's app name")
    func appPlaceholder() async {
        let expander = SnippetExpander(
            snippets: [Snippet(trigger: "where", replacement: "writing in {{APP}}")],
            appName: "Notes"
        )
        #expect(await expander.process("typed where now") == "typed writing in Notes now")
        #expect(await SnippetExpander(snippets: expander.snippets).process("where") == "writing in ")
    }

    @Test("targeting swaps the app name and the selection source for one take")
    func targetingOneTake() async {
        let base = SnippetExpander(
            snippets: [Snippet(trigger: "ctx", replacement: "{{APP}}:{{SELECTION}}")],
            selectionSource: StubSelectionSource(value: "base")
        )
        let take = base.targeting(appName: "Mail", selectionSource: StubSelectionSource(value: "mine"))
        #expect(await take.process("ctx") == "Mail:mine")
        #expect(await base.process("ctx") == ":base")
    }

    @Test("{{DATE}} and {{TIME}} use the injected clock")
    func dateAndTimePlaceholders() async {
        let fixed = Date(timeIntervalSince1970: 1_715_000_000)
        let expander = SnippetExpander(
            snippets: [Snippet(trigger: "stamp", replacement: "{{DATE}}|{{TIME}}")],
            now: { fixed }
        )
        let out = await expander.process("stamp")
        let date = DateFormatter()
        date.dateStyle = .long
        date.timeStyle = .none
        let time = DateFormatter()
        time.dateStyle = .none
        time.timeStyle = .short
        #expect(out == "\(date.string(from: fixed))|\(time.string(from: fixed))")
    }

    @Test("{{NAME}} and {{FIRSTNAME}} are the user's, and empty without one")
    func namePlaceholders() async {
        let snippets = [Snippet(trigger: "sig", replacement: "{{FIRSTNAME}}|{{NAME}}")]
        #expect(await SnippetExpander(snippets: snippets, userName: "Anna Bianchi").process("sig") == "Anna|Anna Bianchi")
        #expect(await SnippetExpander(snippets: snippets, userName: "Anna").process("sig") == "Anna|Anna")
        #expect(await SnippetExpander(snippets: snippets).process("sig") == "|")
    }

    @Test("a snippet's text sets off no other snippet, and neither does the mark that holds its place")
    func snippetTextTriggersNothing() async {
        let expander = SnippetExpander(snippets: [
            Snippet(trigger: "sig", replacement: "Best, Anna"),
            Snippet(trigger: "best", replacement: "BEST"),
            Snippet(trigger: "1", replacement: "one"),
        ])
        #expect(await expander.process("the best 1 sig") == "the BEST one Best, Anna")
    }

    @Test("{{CURSOR}} expands to nothing")
    func cursorPlaceholder() async {
        let expander = SnippetExpander(snippets: [
            Snippet(trigger: "sig", replacement: "Best,\n{{CURSOR}}\nStefano")
        ])
        #expect(await expander.process("typed sig here") == "typed Best,\n\nStefano here")
    }

    @Test("a placeholder is read only when its snippet fires")
    func placeholdersReadLazily() async {
        let counter = ReadCounter()
        let expander = SnippetExpander(
            snippets: [Snippet(trigger: "paste", replacement: "{{CLIPBOARD}}")],
            clipboard: CountingClipboard(counter: counter)
        )
        _ = await expander.process("nothing to expand")
        #expect(await counter.reads == 0)
        _ = await expander.process("paste")
        #expect(await counter.reads == 1)
    }

    @Test("snippet JSON with the retired expandAtInsert key still imports and drops the key")
    func snippetDecodesLegacy() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","trigger":"x","replacement":"y","enabled":true,"expandAtInsert":true}"#
        let decoded = try JSONDecoder().decode(Snippet.self, from: Data(json.utf8))
        #expect(decoded.trigger == "x")
        #expect(decoded.enabled)
        let encoded = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)
        #expect(!encoded.contains("expandAtInsert"))
    }

    @Test("snippet JSON without enabled defaults to enabled")
    func snippetDecodesWithoutEnabled() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","trigger":"x","replacement":"y"}"#
        #expect(try JSONDecoder().decode(Snippet.self, from: Data(json.utf8)).enabled)
    }
}

actor ReadCounter {
    private(set) var reads = 0
    func bump() { reads += 1 }
}

struct CountingClipboard: ClipboardReader {
    let counter: ReadCounter
    func currentText() async -> String? {
        await counter.bump()
        return "clip"
    }
}

private struct HangingSelection: DictationContextSource {
    func currentSelection() async -> String? {
        await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
        return "never"
    }
    func clipboardContents() async -> String? { nil }
    func windowOCR() async -> String? { nil }
}

private struct SpySelection: DictationContextSource {
    let counter: ReadCounter
    var value: String? = "chosen"
    func currentSelection() async -> String? {
        await counter.bump()
        return value
    }
    func clipboardContents() async -> String? { nil }
    func windowOCR() async -> String? { nil }
}

@Suite("SnippetExpander reads")
struct SnippetExpanderReadTests {
    @Test("a selection read that never returns expands to nothing at the deadline", .timeLimit(.minutes(1)))
    func hungSelectionIsBounded() async {
        let clock = TestClock()
        let expander = SnippetExpander(
            snippets: [Snippet(trigger: "quote", replacement: "[{{SELECTION}}]")],
            selectionSource: HangingSelection(),
            selectionTimeout: .milliseconds(1500),
            clock: clock
        )
        let out = await AsyncTimeout.run(.seconds(10)) { () -> String in
            async let expanded = expander.process("quote")
            await clock.waitForSleeper()
            clock.advance(by: .milliseconds(1500))
            return await expanded
        }
        #expect(out == "[]", "process must return at the deadline, not wait on the reader")
    }

    @Test("a firing snippet reads neither the clipboard nor the selection unless it uses them")
    func placeholdersAreReadOnlyWhenUsed() async {
        let clipboardReads = ReadCounter()
        let selectionReads = ReadCounter()
        let expander = SnippetExpander(
            snippets: [Snippet(trigger: "today", replacement: "{{DATE}} in {{APP}}")],
            clipboard: CountingClipboard(counter: clipboardReads),
            selectionSource: SpySelection(counter: selectionReads),
            appName: "Notes"
        )
        _ = await expander.process("today")
        #expect(await clipboardReads.reads == 0)
        #expect(await selectionReads.reads == 0)
    }

    @Test("a snippet that uses only the selection does not read the clipboard")
    func selectionOnlyDoesNotReadClipboard() async {
        let clipboardReads = ReadCounter()
        let expander = SnippetExpander(
            snippets: [Snippet(trigger: "quote", replacement: "{{SELECTION}}")],
            clipboard: CountingClipboard(counter: clipboardReads),
            selectionSource: SpySelection(counter: ReadCounter())
        )
        #expect(await expander.process("quote") == "chosen")
        #expect(await clipboardReads.reads == 0)
    }

    @Test("a snippet that uses only the clipboard does not read the selection")
    func clipboardOnlyDoesNotReadSelection() async {
        let selectionReads = ReadCounter()
        let expander = SnippetExpander(
            snippets: [Snippet(trigger: "paste", replacement: "{{CLIPBOARD}}")],
            clipboard: StubClipboard(value: "clip"),
            selectionSource: SpySelection(counter: selectionReads)
        )
        #expect(await expander.process("paste") == "clip")
        #expect(await selectionReads.reads == 0)
    }

    @Test("clipboard and selection text is inserted verbatim and triggers nothing")
    func readValuesAreNotExpanded() async {
        let selectionReads = ReadCounter()
        let expander = SnippetExpander(
            snippets: [
                Snippet(trigger: "paste", replacement: "{{CLIPBOARD}}"),
                Snippet(trigger: "sig", replacement: "Best, Stefano"),
            ],
            clipboard: StubClipboard(value: "see {{SELECTION}} and sig {{APP}}"),
            selectionSource: SpySelection(counter: selectionReads),
            appName: "Notes"
        )
        let out = await expander.process("paste")
        #expect(out == "see {{SELECTION}} and sig {{APP}}")
        #expect(await selectionReads.reads == 0)
    }

    @Test("a take with no selection source reads nothing for {{SELECTION}}")
    func noSourceNoSelection() async {
        let expander = SnippetExpander(snippets: [Snippet(trigger: "q", replacement: "<{{SELECTION}}>")])
        #expect(await expander.process("q") == "<>")
    }

    @Test("a file imported again after a trigger was edited adds that snippet under an id of its own")
    func importKeepsIDsApart() {
        let original = Snippet(trigger: "sig", replacement: "Best, Anna")
        var list = [original]
        #expect(list.missing(from: [original]).isEmpty)
        list[0].trigger = "sign off"
        let added = list.missing(from: [original])
        #expect(added.map(\.trigger) == ["sig"])
        #expect(added.first?.id != original.id)
    }
}

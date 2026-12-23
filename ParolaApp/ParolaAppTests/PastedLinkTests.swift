import AppKit
import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// A pasteboard of its own, so no test reads or writes the user's clipboard.
private func withPrivatePasteboard<Result>(_ body: (NSPasteboard) throws -> Result) rethrows -> Result {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("PastedLinkTests-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    return try body(pasteboard)
}

@Suite("Pasted links")
struct PastedLinkTests {
    @Test("a pasted link Parola can fetch opens the link flow")
    func webAddress() {
        #expect(PastedLink.url(from: "https://youtu.be/abc123")?.host() == "youtu.be")
        #expect(PastedLink.url(from: "  https://vimeo.com/76979871\n")?.path() == "/76979871")
    }

    @Test("a link straight to an audio or video file opens the link flow")
    func directMediaLink() {
        #expect(PastedLink.url(from: "https://example.com/talk.mp4")?.path() == "/talk.mp4")
        #expect(PastedLink.url(from: "http://127.0.0.1:8000/clip.m4a")?.path() == "/clip.m4a")
    }

    @Test("an ordinary web page on a site Parola doesn't know opens nothing")
    func unsupportedSite() {
        #expect(PastedLink.url(from: "https://example.com/talk") == nil)
        #expect(PastedLink.url(from: "http://example.com/talk.mp4") == nil, "plain http is only for this Mac and its network")
        #expect(PastedLink.url(from: "https://www.youtube.com/") == nil, "a channel's front page is no video")
    }

    @Test("words, files, other schemes and two links don't")
    func notALink() {
        #expect(PastedLink.url(from: "hello world") == nil)
        #expect(PastedLink.url(from: "file:///Users/me/a.m4a") == nil)
        #expect(PastedLink.url(from: "ftp://example.com/a") == nil)
        #expect(PastedLink.url(from: "https://a.com https://b.com") == nil)
        #expect(PastedLink.url(from: "") == nil)
    }

    private func withPasteboard(_ fill: (NSPasteboard) -> Void) -> URL? {
        withPrivatePasteboard { pasteboard in
            fill(pasteboard)
            return PastedLink.links(on: pasteboard).first
        }
    }

    @Test("a link copied from a browser arrives as a URL item")
    func urlItem() {
        let link = withPasteboard { $0.writeObjects([URL(string: "https://youtu.be/abc123")! as NSURL]) }
        #expect(link?.absoluteString == "https://youtu.be/abc123")
    }

    @Test("a link copied as text is read from the string")
    func linkAsText() {
        let link = withPasteboard { $0.setString(" https://vimeo.com/42\n", forType: .string) }
        #expect(link?.absoluteString == "https://vimeo.com/42")
    }

    @Test("a copied word, a copied file or a page Parola can't fetch opens nothing")
    func notLinksOnThePasteboard() {
        #expect(withPasteboard { $0.setString("meeting notes", forType: .string) } == nil)
        #expect(withPasteboard { $0.writeObjects([URL(fileURLWithPath: "/tmp/a.m4a") as NSURL]) } == nil)
        #expect(withPasteboard { $0.setString("https://example.com/talk", forType: .string) } == nil)
        #expect(withPasteboard { _ in } == nil)
    }

    @Test("a pasted text with several links hands over all of them, and one link among other words opens nothing")
    func severalLinks() {
        let several = PastedLink.links(from: "Two talks:\nhttps://youtu.be/a1\nhttps://vimeo.com/42, thanks")
        #expect(several.map(\.absoluteString) == ["https://youtu.be/a1", "https://vimeo.com/42"])
        #expect(PastedLink.links(from: "see https://youtu.be/a1").isEmpty)
        #expect(PastedLink.links(from: "https://example.com/a https://example.com/b").isEmpty)
    }

    @Test("Paste is offered for text or a URL on the pasteboard, judged by type alone")
    func pasteOfferedByType() {
        #expect(withPrivatePasteboard { pasteboard in
            pasteboard.setString("meeting notes", forType: .string)
            return PastedLink.mayHoldLink(on: pasteboard)
        })
        #expect(withPrivatePasteboard { pasteboard in
            pasteboard.writeObjects([URL(string: "https://youtu.be/abc123")! as NSURL])
            return PastedLink.mayHoldLink(on: pasteboard)
        })
        #expect(!withPrivatePasteboard { pasteboard in
            pasteboard.setData(Data([0x89, 0x50, 0x4E, 0x47]), forType: .png)
            return PastedLink.mayHoldLink(on: pasteboard)
        })
        #expect(!withPrivatePasteboard { PastedLink.mayHoldLink(on: $0) })
    }
}

@MainActor
@Suite("The link sheet")
struct LinkSheetTests {
    private func makeModel(
        features: Set<ParolaFeature> = Set(ParolaFeature.allCases),
        clipboard: NSPasteboard
    ) -> AppModel {
        let model = AppModel(bootstrap: AppBootstrap(
            mode: .test,
            library: makeTempLibraryURL("linksheet"),
            defaultsOverride: temporaryDefaults(),
            sideEffects: [],
            filePicker: SystemFilePicker(),
            enabledFeaturesOverride: features
        ))
        model.linkPasteboard = clipboard
        return model
    }

    private func withClipboard(holding text: String?, _ body: (NSPasteboard) -> Void) {
        withPrivatePasteboard { pasteboard in
            if let text { pasteboard.setString(text, forType: .string) }
            body(pasteboard)
        }
    }

    private let link = URL(string: "https://youtu.be/abc123")!

    @Test("a pasted link opens the sheet with the link filled in, once")
    func prefilledOnce() {
        withClipboard(holding: nil) { clipboard in
            let model = makeModel(clipboard: clipboard)

            model.openLinkSheet(prefill: link)

            #expect(model.youtubeSheetOpen)
            #expect(model.linkQueue.takePrefill().first == link)
            #expect(model.linkQueue.takePrefill().first == nil, "a later open must start empty")
        }
    }

    @Test("opening the sheet without a link drops one left from before")
    func emptyOpenClearsAStalePrefill() {
        withClipboard(holding: nil) { clipboard in
            let model = makeModel(clipboard: clipboard)
            model.openLinkSheet(prefill: link)
            model.youtubeSheetOpen = false

            model.openLinkSheet(prefill: nil)

            #expect(model.youtubeSheetOpen)
            #expect(model.linkQueue.takePrefill().first == nil)
        }
    }

    @Test("opened from the menu, the sheet takes a link already on the clipboard")
    func clipboardLinkPrefills() {
        withClipboard(holding: "https://youtu.be/abc") { clipboard in
            let model = makeModel(clipboard: clipboard)

            model.openLinkSheet(prefill: nil)

            #expect(model.youtubeSheetOpen)
            #expect(model.linkQueue.takePrefill().first?.absoluteString == "https://youtu.be/abc")
        }
    }

    @Test("a word or a page Parola can't fetch leaves the field empty", arguments: [
        "hello world", "https://example.com/talk",
    ])
    func clipboardWordLeavesItEmpty(clipboardText: String) {
        withClipboard(holding: clipboardText) { clipboard in
            let model = makeModel(clipboard: clipboard)

            model.openLinkSheet(prefill: nil)

            #expect(model.youtubeSheetOpen)
            #expect(model.linkQueue.takePrefill().first == nil)
        }
    }

    @Test("⌘V's link is the one the sheet opens with, whatever else the clipboard holds")
    func pastedLinkWins() {
        withClipboard(holding: "https://vimeo.com/42") { clipboard in
            let model = makeModel(clipboard: clipboard)

            model.openLinkSheet(prefill: link)

            #expect(model.linkQueue.takePrefill().first == link)
        }
    }

    @Test("a build without links opens no link sheet")
    func gatedOff() {
        withClipboard(holding: "https://youtu.be/abc") { clipboard in
            let model = makeModel(features: Set(ParolaFeature.allCases).subtracting([.youtube]), clipboard: clipboard)

            model.openLinkSheet(prefill: nil)

            #expect(!model.youtubeSheetOpen)
            #expect(model.linkQueue.takePrefill().first == nil)
        }
    }
}

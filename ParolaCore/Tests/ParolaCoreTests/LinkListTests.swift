import Foundation
import Testing
@testable import ParolaCore

@Suite("Links in a text")
struct LinkListTests {
    private func addresses(_ text: String) -> [String] {
        LinkList(text).links.map(\.absoluteString)
    }

    @Test("links come out in order, one per line or side by side")
    func linesAndSpaces() {
        let text = "https://youtu.be/a1\r\nhttps://vimeo.com/42  https://example.com/talk.mp4\n\n\thttps://youtu.be/b2\n"
        #expect(addresses(text) == ["https://youtu.be/a1", "https://vimeo.com/42", "https://example.com/talk.mp4", "https://youtu.be/b2"])
        #expect(LinkList(text).others.isEmpty)
    }

    @Test("punctuation around a link is dropped, and what belongs to it stays")
    func punctuation() {
        #expect(addresses("See https://youtu.be/a1, https://youtu.be/b2. (https://youtu.be/c3)!") == [
            "https://youtu.be/a1", "https://youtu.be/b2", "https://youtu.be/c3",
        ])
        #expect(addresses("<https://youtu.be/a1>,\"https://youtu.be/b2\"") == ["https://youtu.be/a1", "https://youtu.be/b2"])
        #expect(addresses("[Talk](https://youtu.be/a1)") == ["https://youtu.be/a1"])
        #expect(addresses("https://en.wikipedia.org/wiki/Talk_(film)") == ["https://en.wikipedia.org/wiki/Talk_(film)"])
        #expect(addresses("https://a.com/x,https://b.com/y") == ["https://a.com/x", "https://b.com/y"])
        #expect(addresses("https://web.archive.org/web/2020/https://a.com/x") == ["https://web.archive.org/web/2020/https://a.com/x"])
        #expect(addresses("https://a.com/x?u=1,2&t=30s") == ["https://a.com/x?u=1,2&t=30s"])
    }

    @Test("an address ends at a quote or an angle bracket, and one that is all the text keeps its last character")
    func wholeAddress() {
        #expect(addresses("<a href=\"https://youtu.be/a1\">Talk</a>") == ["https://youtu.be/a1"])
        #expect(addresses("see `https://youtu.be/a1` or https://youtu.be/b2\u{200B}") == ["https://youtu.be/a1", "https://youtu.be/b2"])
        #expect(addresses(" https://en.wikipedia.org/wiki/Apple_Inc.\n") == ["https://en.wikipedia.org/wiki/Apple_Inc."])
        #expect(addresses("https://youtu.be/a1\u{200B}") == ["https://youtu.be/a1"])
    }

    @Test("a megabyte without a space is read at once, and a link before it is still found", arguments: ["h", "あ", ")", "https://"])
    func longTextIsQuick(filler: String) {
        let long = String(repeating: filler, count: 1_200_000 / filler.utf8.count)
        var alone = LinkList()
        var after = LinkList()
        let took = ContinuousClock().measure {
            alone = LinkList(long)
            after = LinkList("https://youtu.be/a1 " + long)
        }
        #expect(took < .seconds(10))
        #expect(alone.links.isEmpty)
        #expect(after.links.map(\.absoluteString) == ["https://youtu.be/a1"])
    }

    @Test("two spellings of one page count once, and the first is kept")
    func duplicates() {
        let list = LinkList("https://youtu.be/a1\nhttps://www.youtube.com/watch?v=a1&si=xyz\nhttps://youtu.be/b2\nhttps://youtu.be/b2")
        #expect(list.links.map(\.absoluteString) == ["https://youtu.be/a1", "https://youtu.be/b2"])
        #expect(list.repeats == 2)
    }

    @Test("what isn't a link is named, a phrase at a time, and list marks aren't")
    func others() {
        let list = LinkList("""
        Watch these today:
        1. https://youtu.be/a1 (the long one)
        - https://youtu.be/b2
        www.example.com/c3
        file:///Users/me/a.m4a
        """)
        #expect(list.links.count == 2)
        #expect(list.others == ["Watch these today:", "(the long one)", "www.example.com/c3", "file:///Users/me/a.m4a"])
        #expect(LinkList("").links.isEmpty)
        #expect(LinkList("https://").links.isEmpty)
    }
}

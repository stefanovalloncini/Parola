import Foundation
import Testing
@testable import Parola

@Suite("parola:// links")
struct ParolaLinkTests {
    private func parse(_ text: String) -> ParolaLink? {
        URL(string: text).flatMap { ParolaLink(url: $0, scheme: "parola") }
    }

    @Test("each route reads its own parameters and ignores the rest")
    func routes() {
        #expect(parse("parola://search?q=budget%20review&x=1") == .search(query: "budget review"))
        #expect(parse("parola://search") == .search(query: nil))
        #expect(parse("parola://settings?pane=dictation") == .settings(pane: "dictation"))
        #expect(parse("parola://settings") == .settings(pane: nil))
        #expect(parse("parola://record?title=Standup%20notes") == .record(title: "Standup notes"))
        #expect(parse("parola://record?title=%20") == .record(title: nil))
        #expect(parse("parola://meeting?title=Weekly") == .meeting(title: "Weekly"))
        #expect(parse("parola://open?entry=a1&tab=summary") == .open(entry: "a1", seconds: nil, tab: .summary))
        #expect(parse("parola://open?entry=a1&tab=summary&t=12") == .open(entry: "a1", seconds: 12, tab: nil))
        #expect(parse("parola://open?entry=a1&tab=nope") == .open(entry: "a1", seconds: nil, tab: nil))
        #expect(parse("parola://open") == nil)
        #expect(parse("parola://elsewhere?entry=a1") == nil)
        #expect(parse("other://record") == nil)
    }
}

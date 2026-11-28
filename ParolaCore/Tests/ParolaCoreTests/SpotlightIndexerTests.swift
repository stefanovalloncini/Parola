import CoreSpotlight
import Foundation
import Testing
@testable import ParolaCore

@Suite("Spotlight indexer attributes")
struct SpotlightIndexerTests {
    @Test("an item carries the whole text beside the title, the short description and the date")
    func carriesTheText() {
        let text = String(repeating: "word ", count: 100)
        let date = Date(timeIntervalSince1970: 1_700_000_000)

        let attributes = SpotlightIndexer.attributes(title: "Minutes", text: text, createdAt: date)

        #expect(attributes.title == "Minutes")
        #expect(attributes.textContent == text)
        #expect(attributes.contentDescription == String(text.prefix(200)))
        #expect(attributes.contentCreationDate == date)
    }

    @Test("a long transcript is cut at the cap on characters, never inside one")
    func capsOnCharacters() {
        let family = "👨‍👩‍👧‍👦"
        let text = String(repeating: family, count: SpotlightIndexer.maxTextCharacters + 5)

        let attributes = SpotlightIndexer.attributes(title: "Long", text: text, createdAt: .now)

        #expect(attributes.textContent?.count == SpotlightIndexer.maxTextCharacters)
        #expect(attributes.textContent?.hasSuffix(family) == true)
        #expect(attributes.contentDescription?.count == 200)
    }
}

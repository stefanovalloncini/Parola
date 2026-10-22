import Foundation
import Testing
@testable import ParolaCore

@Suite("Segment remap rules")
struct SegmentRemapTests {

    private func translation(_ segments: [Int: String]) -> TranscriptTranslation {
        TranscriptTranslation(
            targetLanguage: "en",
            segments: segments,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            provider: "mock"
        )
    }

    @Test("a split keeps the favorite on the first half")
    func favoritesSplit() {
        #expect(SegmentRemap.split(id: 4, firstID: 20).favorites([4, 9]) == [9, 20])
        #expect(SegmentRemap.split(id: 4, firstID: 20).favorites([9]) == [9])
    }

    @Test("a merge keeps the favorite if either segment had it")
    func favoritesMerge() {
        let merge = SegmentRemap.merge(id: 4, nextID: 5)
        #expect(merge.favorites([5]) == [4])
        #expect(merge.favorites([4]) == [4])
        #expect(merge.favorites([8]) == [8])
    }

    @Test("a delete drops the favorite")
    func favoritesDelete() {
        #expect(SegmentRemap.delete(id: 4).favorites([4, 8]) == [8])
    }

    @Test("a split keeps the note on the first half")
    func notesSplit() {
        #expect(SegmentRemap.split(id: 0, firstID: 20).notes([0: "keep", 1: "other"]) == [20: "keep", 1: "other"])
        #expect(SegmentRemap.split(id: 0, firstID: 20).notes([1: "other"]) == [1: "other"])
    }

    @Test("a merge keeps the survivor's note and appends the absorbed one")
    func notesMerge() {
        let merge = SegmentRemap.merge(id: 0, nextID: 1)
        #expect(merge.notes([0: "first", 1: "second"]) == [0: "first\n\nsecond"])
        #expect(merge.notes([1: "second"]) == [0: "second"])
        #expect(merge.notes([0: "first"]) == [0: "first"])
        #expect(merge.notes([2: "elsewhere"]) == [2: "elsewhere"])
    }

    @Test("a delete drops the note")
    func notesDelete() {
        #expect(SegmentRemap.delete(id: 0).notes([0: "gone", 1: "kept"]) == [1: "kept"])
    }

    @Test("a split moves the translation to the first half and leaves the second empty")
    func translationSplit() throws {
        let remapped = try #require(SegmentRemap.split(id: 4, firstID: 20).translation(translation([4: "four", 9: "nine"])))

        #expect(remapped.segments == [20: "four", 9: "nine"])
        #expect(remapped.targetLanguage == "en")
    }

    @Test("a split of an untranslated segment changes nothing")
    func translationSplitUntranslated() throws {
        let remapped = try #require(SegmentRemap.split(id: 4, firstID: 20).translation(translation([9: "nine"])))

        #expect(remapped.segments == [9: "nine"])
    }

    @Test("a merge joins both translations with a single space")
    func translationMerge() {
        let merge = SegmentRemap.merge(id: 4, nextID: 5)
        #expect(merge.translation(translation([4: "four", 5: "five"]))?.segments == [4: "four five"])
        #expect(merge.translation(translation([4: "four"]))?.segments == [4: "four"])
        #expect(merge.translation(translation([5: "five"]))?.segments == [4: "five"])
        #expect(merge.translation(translation([8: "eight"]))?.segments == [8: "eight"])
    }

    @Test("a delete drops the segment's translation")
    func translationDelete() {
        #expect(SegmentRemap.delete(id: 4).translation(translation([4: "four", 8: "eight"]))?.segments == [8: "eight"])
    }

    @Test("no translation stays none")
    func noTranslation() {
        #expect(SegmentRemap.delete(id: 4).translation(nil) == nil)
    }
}

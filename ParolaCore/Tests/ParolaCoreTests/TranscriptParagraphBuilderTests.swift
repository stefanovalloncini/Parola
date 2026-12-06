import Foundation
import Testing
@testable import ParolaCore

@Suite("Transcript paragraph builder")
struct TranscriptParagraphBuilderTests {
    typealias Builder = TranscriptParagraphBuilder

    private static func segment(
        _ id: Int, _ text: String, _ start: Double, _ end: Double, _ speaker: String? = nil, breaks: Bool? = nil
    ) -> TranscriptSegment {
        TranscriptSegment(id: id, start: start, end: end, text: text, speaker: speaker, paragraphBreak: breaks)
    }

    /// Paragraphs as "<opening><ids>" joined by " | ": t turn, c chapter, v voice, k cap, p pause, - none.
    static func layout(_ paragraphs: [Builder.Paragraph]) -> String {
        paragraphs.map { paragraph in
            let mark: String
            switch paragraph.opening {
            case .turn: mark = "t"
            case .chapter: mark = "c"
            case .voice: mark = "v"
            case .cap: mark = "k"
            case .pause: mark = "p"
            case nil: mark = "-"
            }
            return mark + paragraph.segmentIDs.map(String.init).joined(separator: ",")
        }.joined(separator: " | ")
    }

    private static func layout(_ segments: [TranscriptSegment], _ options: Builder.Options) -> String {
        layout(Builder.paragraphs(segments: segments, options: options))
    }

    static func fixture(seed: UInt64, count: Int, speakers: [String?]) -> [TranscriptSegment] {
        var state = seed
        func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
        let words = ["so", "we", "went", "there", "and", "then", "it", "rained"]
        var time = 0.0
        return (0..<count).map { id in
            time += [0.1, 0.4, 1.6, 3.0][next(4)]
            let start = time
            time += Double(1 + next(5))
            let length = 1 + next(6)
            var text = (0..<length).map { _ in words[next(words.count)] }.joined(separator: " ")
            if next(3) == 0 { text += "." }
            if next(17) == 0 { text = "  " }
            let speaker = speakers[next(4) == 0 ? next(speakers.count) : id / 7 % speakers.count]
            return segment(id, text, start, time, speaker)
        }
    }

    static let fixtures: [(name: String, segments: [TranscriptSegment], options: Builder.Options)] = [
        ("two voices", fixture(seed: 1, count: 30, speakers: ["Ann", "Bo"]), .init(showsSpeakers: true)),
        ("one voice", fixture(seed: 2, count: 40, speakers: [nil]), .init(showsSpeakers: false)),
        ("one voice, chapters", fixture(seed: 3, count: 40, speakers: ["Ann"]), .init(showsSpeakers: false, chapterOpenings: [5, 22])),
        ("three voices, chapters", fixture(seed: 4, count: 40, speakers: ["Ann", "Bo", nil]), .init(showsSpeakers: true, chapterOpenings: [0, 9, 30])),
        ("small caps", fixture(seed: 5, count: 60, speakers: ["Ann", "Ann", "Bo"]), .init(showsSpeakers: true, softCap: 4, hardCap: 6)),
        ("one voice, small caps", fixture(seed: 6, count: 60, speakers: [nil]), .init(showsSpeakers: false, softCap: 3, hardCap: 5)),
    ]

    static let expected = [
        "t0 | p1,2,3,4 | p5 | p6 | t7,8 | p9 | t10 | t11,12,13 | t14 | p16 | p18,19 | t20,21 | p22,23,24,25 | p26 | p27 | t28 | p29",
        "v0,1,2 | v3 | v5 | v6,7 | v8 | v9 | v11 | v12,13 | v14,15 | v16 | v17 | v18 | v19,20 | v21 | v23,24,25,26 | v27,28 | v29 | v30 | v31,32 | v33 | v34,35 | v37,38 | v39",
        "v0,1 | v2,3,4 | c5 | v6 | v7 | v8 | v10,11 | v12,13 | v14 | v15,16 | v17 | v18 | v19,20,21 | c22,23 | v24,25 | v26 | v27 | v28,29 | v30,31,32 | v33 | v34 | v35,36,37 | v38",
        "t0 | p1 | p2,3,4 | p6,7 | p8 | c9 | t10,11,12 | p13,14,15,16,17 | p18,19 | p20 | t21 | p23,24 | p25,26,27 | t29 | c30,31,32 | p33,34 | p35 | p36,37 | p38",
        "t0 | p1,2 | p3 | t4 | t5,6,7 | p9 | k11 | p12 | p13 | t14,15 | p16 | p17 | k19,20 | t21,22 | p23 | p24,25 | k26 | p27 | p28 | p29,30 | k31 | p32 | p33 | p34 | t35,36 | t37 | t38 | p39,40 | t41,42 | p43 | p45 | k46,47,48,49,50 | k51,52 | p53 | p54 | k55 | t56,57,58 | p59",
        "v0 | v1,2,3 | v4,5,6 | v7 | v8,9 | v10,11 | v12 | v14 | v15 | v16,17,18 | k19 | v20 | v21 | v23 | v24,25,26 | v27,28 | v29 | v30 | v31,32,33 | v34 | v35,36 | v37,38 | v39 | v40 | v41,42 | v43 | v44 | v45 | v49 | v50 | v51,52 | v53 | v55 | v56 | v57 | v58,59",
    ]

    @Test("keeps the fixed grouping of the fixtures", arguments: 0..<6)
    func parity(_ index: Int) {
        let fixture = Self.fixtures[index]
        #expect(Self.layout(fixture.segments, fixture.options) == Self.expected[index])
    }

    @Test("a stored break opens a paragraph where no rule would")
    func forcedBreak() {
        let segments = [Self.segment(0, "one", 0, 1, "Ann"), Self.segment(1, "two", 1, 2, "Ann", breaks: true), Self.segment(2, "three", 2, 3, "Ann")]
        #expect(Self.layout(segments, .init(showsSpeakers: false)) == "v0 | v1,2")
        #expect(Self.layout(segments, .init(showsSpeakers: true)) == "t0 | p1,2")
        #expect(TranscriptParagraphRule.plainText(segments: segments, includeSpeakerLabels: false) == "one\n\ntwo three")
    }

    @Test("a suppressed break keeps a pause inside the paragraph but not a speaker change")
    func suppressedBreak() {
        let paused = [Self.segment(0, "one.", 0, 1, "Ann"), Self.segment(1, "two", 5, 6, "Ann", breaks: false)]
        #expect(Self.layout(paused, .init(showsSpeakers: false)) == "v0,1")
        #expect(Self.layout(paused, .init(showsSpeakers: true)) == "t0,1")
        #expect(TranscriptParagraphRule.plainText(segments: paused, includeSpeakerLabels: false) == "one. two")
        let turned = [Self.segment(0, "one.", 0, 1, "Ann"), Self.segment(1, "two", 1, 2, "Bo", breaks: false)]
        #expect(Self.layout(turned, .init(showsSpeakers: true)) == "t0 | t1")
    }

    @Test("old files load without a stored break, and nil is not written")
    func codable() throws {
        let old = Data(#"{"id":3,"start":1,"end":2,"text":"hi"}"#.utf8)
        #expect(try JSONDecoder().decode(TranscriptSegment.self, from: old).paragraphBreak == nil)
        let plain = try JSONEncoder().encode(Self.segment(3, "hi", 1, 2))
        #expect(!String(decoding: plain, as: UTF8.self).contains("paragraphBreak"))
        for value in [true, false] {
            let segment = Self.segment(3, "hi", 1, 2, breaks: value)
            #expect(try JSONDecoder().decode(TranscriptSegment.self, from: JSONEncoder().encode(segment)) == segment)
        }
    }

    @Test("split, merge and delete keep stored breaks where they belong")
    func surgery() throws {
        let words = ["a", "b"].enumerated().map { WordTiming(id: "0-\($0)", word: $1, start: Double($0), end: Double($0) + 1, probability: 1) }
        var first = Self.segment(0, "a b", 0, 2, breaks: true)
        first.words = words
        let segments = [first, Self.segment(1, "c", 2, 3, breaks: false), Self.segment(2, "d", 3, 4)]
        let split = try #require(SegmentSurgery.split(segments: segments, id: 0, atWordIndex: 1))
        #expect(split.segments.prefix(2).map(\.paragraphBreak) == [true, nil])
        let merged = try #require(SegmentSurgery.mergeWithNext(segments: segments, id: 0))
        #expect(merged.segments[0].paragraphBreak == true)
        let deleted = try #require(SegmentSurgery.delete(segments: segments, id: 0))
        #expect(deleted.segments.map(\.paragraphBreak) == [false, nil])
        let carried = try #require(SegmentSurgery.delete(segments: segments, id: 1))
        #expect(carried.segments.map(\.paragraphBreak) == [true, false])
    }
}

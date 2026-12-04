import Foundation
import os
import Testing
@preconcurrency import WhisperKit
@testable import ParolaCore

private let rate = WhisperKit.sampleRate

private func line(_ start: Float, _ end: Float, _ text: String, seek: Int = 0) -> TranscriptionSegment {
    TranscriptionSegment(seek: seek, start: start, end: end, text: text, temperature: 0, avgLogprob: -0.4)
}

private let opening = line(0, 4, " Here is the plan for the new form.")
private let looping = [
    line(4, 8.5, " So the rule is, if the value is set, if the value is set,"),
    line(8.5, 12, " if the value is set, if the value is set and it is required."),
]
private let thrice = [
    line(4, 8.5, " So the rule is, if the value is set, if the value is set,"),
    line(8.5, 12, " if the value is set and it is required."),
]
private let closing = line(12, 14, " Then we close the ticket.")
private let said = " So the rule is, if the value is set we store it in the main table, and when it is missing we keep the old one, which is required."

@Suite("Phrase loops")
struct PhraseLoopsTests {
    private let options = WhisperKitTranscriber.decodingOptions(
        for: TranscriptionOptions(), pin: (language: "en", detectLanguage: false)
    )

    @Test("a phrase written three times running, or a long one twice, reads as a loop; a word said again does not")
    func loopsAreFound() {
        let rule = ["if", "the", "value", "is", "set"]
        #expect(PhraseLoops.loops(in: looping) == [PhraseLoops.Loop(lines: 0...1, extraWords: 15, phrases: [rule])])
        let report = " the report went out to every office on the first floor today."
        let twice = Array(repeating: line(0, 5, report), count: 2)
        let reportKeys = report.split(separator: " ").map { $0.lowercased().filter(\.isLetter) }
        #expect(PhraseLoops.loops(in: twice) == [PhraseLoops.Loop(lines: 0...1, extraWords: 12, phrases: [reportKeys])])
        #expect(PhraseLoops.loops(in: [line(0, 3, " Can you hear me? Can you hear me? Can you hear me?")]).count == 1)
        for spoken in [" No, no, no, no, no.", " Sì, sì, sì, sì, sì, va bene.", " e non è stato evidente e non è stato evidente che",
                       " Point, good point, good point."] {
            #expect(PhraseLoops.loops(in: [line(0, 3, spoken)]).isEmpty)
        }
    }

    @Test("a loop's lines are decoded again on their own and the second decode takes their place when it doesn't loop")
    func loopIsDecodedAgain() async throws {
        let heard = OSAllocatedUnfairLock(initialState: [Int]())
        let samples = [Float](repeating: 0, count: 30 * rate)
        let out = try await PhraseLoops.redecoded([opening] + looping + [closing], in: samples, options: options) { window, asked in
            heard.withLock { $0.append(window.count) }
            #expect(asked.temperatureFallbackCount == 0)
            #expect(asked.clipTimestamps.isEmpty)
            return [TranscriptionSegment(start: 0, end: 8, text: said, avgLogprob: -0.5)]
        }
        #expect(out.map(\.text) == [opening.text, said, closing.text])
        #expect(out.map(\.start) == [0, 4, 12])
        let decoded = heard.withLock { $0 }
        #expect(decoded == [8 * rate])
    }

    @Test("the lines stay when the second decode writes the phrase as often, none of it, is unsure, or writes too little")
    func loopStaysWithoutEvidence() async throws {
        let samples = [Float](repeating: 0, count: 30 * rate)
        let lines = [opening] + thrice + [closing]
        let again: [[TranscriptionSegment]] = [
            thrice.map { var shifted = $0; shifted.start -= 4; shifted.end -= 4; return shifted },
            [TranscriptionSegment(start: 0, end: 8, text: said, avgLogprob: -1.6)],
            [TranscriptionSegment(start: 0, end: 8, text: " The weather was nice and we walked along the river for hours today.", avgLogprob: -0.4)],
            [TranscriptionSegment(start: 0, end: 8, text: " So the rule is.", avgLogprob: -0.3)],
            [TranscriptionSegment(start: 0, end: 8, text: " Thank you.", avgLogprob: -0.3)],
            [TranscriptionSegment(start: 0, end: 8, text: " So the rule is, if the value is set, if the value is set and it is required.", avgLogprob: -0.3)],
            [],
        ]
        for decoded in again {
            let out = try await PhraseLoops.redecoded(lines, in: samples, options: options) { _, _ in decoded }
            #expect(out.map(\.text) == lines.map(\.text))
        }
    }

    @Test("a phrase written as often as a runaway loop, broken over a window's lines, is cut to one copy when the second decode can't stand in")
    func runawayLoopOverLinesIsCut() async throws {
        let samples = [Float](repeating: 0, count: 30 * rate)
        let lines = [opening] + looping + [closing]
        let again: [[TranscriptionSegment]] = [
            looping.map { var shifted = $0; shifted.start -= 4; shifted.end -= 4; return shifted },
            [TranscriptionSegment(start: 0, end: 8, text: said, avgLogprob: -1.6)],
            [TranscriptionSegment(start: 0, end: 8, text: " So the rule is, if the value is set, if the value is set and", avgLogprob: -0.3)],
            [],
        ]
        for decoded in again {
            let out = try await PhraseLoops.redecoded(lines, in: samples, options: options) { _, _ in decoded }
            let texts = out.map { $0.text.trimmingCharacters(in: .whitespaces) }
            #expect(texts == ["Here is the plan for the new form.", "So the rule is, if the value is set", "and it is required.", "Then we close the ticket."])
            #expect(out.map(\.start) == [0, 4, 8.5, 12])
        }
    }

    @Test("a phrase said three times that the second decode writes once stays as said")
    func saidRepetitionStays() async throws {
        let samples = [Float](repeating: 0, count: 10 * rate)
        let cheer = [line(0, 3, " Come on, come on, come on!")]
        #expect(PhraseLoops.loops(in: cheer).count == 1)
        for once in [" Come on!", " Come on, come on!"] {
            let out = try await PhraseLoops.redecoded(cheer, in: samples, options: options) { _, _ in
                [TranscriptionSegment(start: 0, end: 3, text: once, avgLogprob: -0.2)]
            }
            #expect(out.map(\.text) == cheer.map(\.text))
        }
    }

    @Test("a loop that closed its window is decoded on to the next line, and windows never join into one loop")
    func closingLoopReachesTheNextLine() async throws {
        let heard = OSAllocatedUnfairLock(initialState: [Int]())
        let samples = [Float](repeating: 0, count: 40 * rate)
        let next = line(20, 23, " After that we look at the totals.", seek: 20 * rate)
        let out = try await PhraseLoops.redecoded([opening] + looping + [next], in: samples, options: options) { window, _ in
            heard.withLock { $0.append(window.count) }
            return [TranscriptionSegment(start: 0, end: 15, text: said, avgLogprob: -0.5)]
        }
        #expect(out.map(\.text) == [opening.text, said, next.text])
        let decoded = heard.withLock { $0 }
        #expect(decoded == [16 * rate])

        let split = [line(0, 4, " if the value is set, if the value is set,"), line(4, 6, " if the value is set.", seek: 4 * rate)]
        let none = try await PhraseLoops.redecoded(split, in: samples, options: options) { _, _ in
            Issue.record("two windows are not one loop")
            return []
        }
        #expect(none.map(\.text) == split.map(\.text))
    }

    @Test("a file run decodes its loops again before the lines land")
    func fileRunDecodesLoopsAgain() async throws {
        let samples = BlankFallbackFixture.speech.samples(seconds: 16)
        let result = TranscriptionResult(
            text: "", segments: [opening] + looping + [closing], language: "en", timings: TranscriptionTimings()
        )
        let segments = try await WhisperKitTranscriber.segments(
            of: [result], in: samples, options: options,
            energies: ProbeAudioExtractor.measure(samples: samples, sampleRate: Double(rate))
        ) { window, _ in
            [TranscriptionSegment(start: 0, end: Float(window.count) / Float(rate), text: said, avgLogprob: -0.5)]
        }
        let landed = [opening.text, said, closing.text].map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(segments.map(\.text) == landed)
    }
}

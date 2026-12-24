import Foundation
import Testing
@preconcurrency import SpeakerKit
@testable import ParolaCore

@Suite("Diarization keeps every word")
struct DiarizationMatchTests {
    private func voices(until end: Double, rng: inout SplitMix64) -> [SpeakerSegment] {
        var voices: [SpeakerSegment] = []
        var time = 0.0
        while time < end {
            let length = Double(Int.random(in: 1...60, using: &rng)) / 10
            voices.append(SpeakerSegment(
                speaker: .speakerId(Int.random(in: 0..<4, using: &rng)), startTime: Float(time), endTime: Float(time + length), frameRate: 100
            ))
            time += length + Double(Int.random(in: -20...20, using: &rng)) / 10
        }
        return voices.sorted { $0.startTime < $1.startTime }
    }

    private func lines(count: Int, timed: Bool, rng: inout SplitMix64) -> [TranscriptSegment] {
        let vocabulary = ["l'altro", "ieri", "sì.", "perché?", "abbiamo", "\"no\"", "—", "3,5", "今日は。いい天気。", "va", "bene!"]
        var time = 0.0
        return (0..<count).map { id in
            let words = (0..<Int.random(in: 1...25, using: &rng)).map { index -> WordTiming in
                let length = Double(Int.random(in: 0...6, using: &rng)) / 10
                defer { time += length + Double(Int.random(in: 0...3, using: &rng)) / 10 }
                return WordTiming(
                    id: "\(id)-\(index)", word: vocabulary[Int.random(in: 0..<vocabulary.count, using: &rng)],
                    start: time, end: time + length, probability: 1
                )
            }
            return TranscriptSegment(
                id: id, start: words[0].start, end: words[words.count - 1].end, text: words.map(\.word).joined(separator: " "),
                words: timed ? words : nil
            )
        }
    }

    @Test("whatever the voices, no cut loses, repeats or moves a word, and no two lines share an id", arguments: [true, false])
    func cutsKeepTheText(timed: Bool) {
        var rng = SplitMix64(seed: 0xB16B00)
        for _ in 0..<20 {
            let before = lines(count: 60, timed: timed, rng: &rng)
            let heard = DiarizationResult(
                speakerCount: 4, totalFrames: 0, frameRate: 100, segments: voices(until: (before.last?.end ?? 0) + 5, rng: &rng)
            )
            let after = DiarizationService.merge(
                transcript: Transcript(segments: before, language: "it", modelName: "tiny"), diarization: heard
            ).segments
            #expect(after.count > before.count)
            #expect(after.map(\.text).joined().filter { !$0.isWhitespace } == before.map(\.text).joined().filter { !$0.isWhitespace })
            #expect(after.flatMap { $0.words ?? [] }.map(\.word) == before.flatMap { $0.words ?? [] }.map(\.word))
            #expect(Set(after.map(\.id)).count == after.count)
            #expect(after.allSatisfy { $0.speaker != nil && $0.start <= $0.end })
        }
    }
}

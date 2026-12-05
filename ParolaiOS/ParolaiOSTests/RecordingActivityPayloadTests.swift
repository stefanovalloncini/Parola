import Foundation
import Testing
@testable import Parola

@Suite("Live Activity payload")
struct RecordingActivityPayloadTests {
    @Test("a short line is shown whole")
    func shortLine() {
        #expect(RecordingActivityPayload.line("  Hello there  ") == "Hello there")
        #expect(RecordingActivityPayload.line("   ") == nil)
        #expect(RecordingActivityPayload.line(nil) == nil)
    }

    @Test("a long line drops its oldest words first")
    func longLineKeepsTheEnd() throws {
        let words = (1...60).map { "word\($0)" }
        let line = try #require(RecordingActivityPayload.line(words.joined(separator: " ")))
        #expect(line.count <= RecordingActivityPayload.lineCharacters)
        #expect(line.hasPrefix("…"))
        #expect(line.hasSuffix("word60"))
        #expect(!line.contains("word1 "))
    }

    @Test("a single word longer than the line keeps its end")
    func longWord() throws {
        let word = String(repeating: "a", count: 200) + "z"
        let line = try #require(RecordingActivityPayload.line(word))
        #expect(line.count == RecordingActivityPayload.lineCharacters)
        #expect(line.hasPrefix("…"))
        #expect(line.hasSuffix("z"))
    }

    @Test("levels come down to a fixed count, keeping each stretch's loudest")
    func downsampling() {
        var samples = [Float](repeating: 0, count: 400)
        samples[5] = 1
        let levels = RecordingActivityPayload.levels(samples)
        #expect(levels.count == RecordingActivityPayload.levelCount)
        #expect(levels[0] == 255)
        #expect(levels.dropFirst().allSatisfy { $0 == 0 })
    }

    @Test("fewer samples than bars fill from the right")
    func shortHistory() {
        let levels = RecordingActivityPayload.levels([1, 1])
        #expect(levels.count == RecordingActivityPayload.levelCount)
        #expect(levels.suffix(2) == [255, 255])
        #expect(levels.dropLast(2).allSatisfy { $0 == 0 })
    }

    @Test("the fullest state stays far under the Live Activity size limit")
    func sizeBound() throws {
        var state = RecordingActivityPlan.state(stage: .recording, isPaused: true, elapsed: 3_600, note: String(repeating: "n", count: 80), now: .now)
        state.line = RecordingActivityPayload.line(String(repeating: "日本語のテキスト ", count: 200))
        state.levels = RecordingActivityPayload.levels([Float](repeating: 1, count: 1_000))
        let bytes = try JSONEncoder().encode(state).count
        #expect(bytes < 1_024, "\(bytes) bytes")
    }
}

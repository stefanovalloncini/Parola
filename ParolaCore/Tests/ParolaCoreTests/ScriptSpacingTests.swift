import Foundation
import Testing
@testable import ParolaCore

@Suite("Spacing between stretches of speech")
struct ScriptSpacingTests {
    private func transcript(_ texts: [String]) -> Transcript {
        Transcript(
            segments: texts.enumerated().map { TranscriptSegment(id: $0.offset, start: Double($0.offset), end: Double($0.offset) + 1, text: $0.element) },
            language: "zh", modelName: "tiny"
        )
    }

    @Test("Chinese and Japanese join without a space, and any other neighbour keeps it")
    func joinsByScript() {
        #expect(ScriptSpacing.joined(["今天天气很好。", "", "我们走吧"]) == "今天天气很好。我们走吧")
        #expect(ScriptSpacing.joined(["今日は", "「いい」", "天気!", "です"]) == "今日は「いい」天気!です")
        #expect(ScriptSpacing.joined(["สวัสดีครับ", "ขอบคุณ"]) == "สวัสดีครับ ขอบคุณ")
        #expect(ScriptSpacing.joined(["我们用", "Swift", "写代码"]) == "我们用 Swift 写代码")
        #expect(ScriptSpacing.joined(["Hello.", "\"World\""]) == "Hello. \"World\"")
        #expect(ScriptSpacing.joined(["안녕하세요", "반갑습니다"]) == "안녕하세요 반갑습니다")
    }

    @Test("a transcript reads, copies and measures the same, and an export keeps the spaces a segment wrote itself")
    func transcriptAgrees() throws {
        let chinese = transcript(["今天 天气", "很好。", "OK", "我们走吧"])
        #expect(chinese.text == "今天 天气很好。 OK 我们走吧")
        #expect(TranscriptParagraphRule.plainText(of: chinese) == chinese.text)
        #expect(chinese.textHasAtLeast(characters: chinese.text.count))
        #expect(!chinese.textHasAtLeast(characters: chinese.text.count + 1))
        #expect(try TranscriptTextStats.compute(segments: chinese.segments).charCount == chinese.text.count)
        #expect(ExportPieces.split(chinese.segments, translation: [:], byWord: false).segments.map(\.text) == ["今天 天气很好。", "OK 我们走吧"])
    }

    @Test("one stray space doesn't shorten a cut through Chinese, and a mark stays with its word")
    func cutsThroughChinese() {
        let text = String(repeating: "我们", count: 20) + " " + String(repeating: "天气", count: 20)
        #expect(StreamingText.tail(of: text, maxChars: 60).count == 60)
        #expect(StreamingText.head(of: text, maxChars: 60).count == 60)
        #expect(LibrarySearchIndex.excerpt(from: text, maxLength: 60)?.count == 61)
        #expect(StreamingText.head(of: "今天天气很好。我们", maxChars: 6) == "今天天气很")
        #expect(StreamingText.head(of: "say hello world", maxChars: 11) == "say hello")
    }

    @Test("the live tail of a script without spaces is as long as asked")
    func liveTail() {
        var builder = StreamingPartialBuilder(tailBudget: 12)
        for index in 0..<30 { builder.add(seek: index, text: "好\(index % 2 == 0 ? "的" : "吧")") }
        #expect(builder.text.count == 60)
        let tail = builder.tail(maxChars: 12)
        #expect(tail.count == 12)
        #expect(builder.text.hasSuffix(tail))
        #expect(StreamingText.tail(of: "我们今天都用 Swift", maxChars: 10) == "今天都用 Swift")
    }
}

import AppKit
import Foundation
import SwiftUI
import Testing
import ParolaCore
@testable import Parola

@MainActor
@Suite("Karaoke word highlighting")
struct KaraokeTextTests {
    private func word(_ id: String, _ text: String) -> WordTiming {
        WordTiming(id: id, word: text, start: 0, end: 0, probability: 1)
    }

    @Test("joins plain words with single spaces, no trailing space")
    func joinsPlainWords() {
        let words = [word("0-0", "ciao"), word("0-1", "mondo")]
        let attr = SegmentCard.karaokeLine(words: words).text
        #expect(String(attr.characters) == "ciao mondo")
    }

    @Test("keeps an apostrophe elision tail attached")
    func keepsApostropheElision() {
        let words = [word("0-0", "l"), word("0-1", "'altro"), word("0-2", "che")]
        let attr = SegmentCard.karaokeLine(words: words).text
        #expect(String(attr.characters) == "l'altro che")
    }

    @Test("keeps a typographic apostrophe elision tail attached")
    func keepsTypographicElision() {
        let words = [word("0-0", "c"), word("0-1", "\u{2019}\u{00E8}")]
        let attr = SegmentCard.karaokeLine(words: words).text
        #expect(String(attr.characters) == "c\u{2019}\u{00E8}")
    }

    @Test("a trailing-apostrophe word still spaces before the next word")
    func trailingApostropheWordSpacesNormally() {
        let words = [word("0-0", "un"), word("0-1", "po'"), word("0-2", "qua")]
        let attr = SegmentCard.karaokeLine(words: words).text
        #expect(String(attr.characters) == "un po' qua")
    }

    @Test("each word's wash covers the word itself and none of the spaces, an elided tail included")
    func wordRangesCoverTheWords() {
        let words = [word("0-0", "ciao"), word("0-1", "l"), word("0-2", "'altro")]
        let line = SegmentCard.karaokeLine(words: words)
        let string = String(line.text.characters) as NSString
        #expect(words.map { line.ranges[$0.id].map(string.substring(with:)) } == ["ciao", "l", "'altro"])
    }

    private func timedWord(_ id: String, _ text: String, start: Double, end: Double) -> WordTiming {
        WordTiming(id: id, word: text, start: start, end: end, probability: 1)
    }

    @Test("every word run links to its start time, separators carry no link")
    func wordRunsCarrySeekLinks() {
        let words = [
            timedWord("0-0", "ciao", start: 1.5, end: 2.0),
            timedWord("0-1", "mondo", start: 2.0, end: 2.75),
        ]
        let attr = SegmentCard.karaokeLine(words: words).text
        let links = attr.runs.compactMap(\.link)
        #expect(links == [
            URL(string: "parola-seek-time://1.5"),
            URL(string: "parola-seek-time://2.0"),
        ])
        let unlinked = attr.runs.filter { $0.link == nil }
        #expect(unlinked.count == 1)
    }

    @Test("word runs keep an explicit foreground and no underline despite the link")
    func wordRunsStyledAgainstLinkTint() {
        let words = [
            timedWord("0-0", "ciao", start: 0, end: 0.5),
            timedWord("0-1", "mondo", start: 0.5, end: 1.0),
        ]
        let attr = SegmentCard.karaokeLine(words: words).text
        for run in attr.runs where run.link != nil {
            #expect(run.foregroundColor != nil)
            #expect(run.underlineStyle == nil)
        }
        #expect(attr.runs.filter { $0.link != nil }.count == 2)
    }

    @Test("the line carries no wash and no font of its own: the wash is drawn over it, at the regular weight")
    func lineCarriesNoWash() {
        let words = [
            timedWord("0-0", "ciao", start: 0, end: 0.5),
            timedWord("0-1", "mondo", start: 0.5, end: 1.0),
        ]
        let attr = SegmentCard.karaokeLine(words: words).text
        #expect(attr.runs.allSatisfy { $0.backgroundColor == nil && $0.font == nil })
    }

    @Test("a semibold word re-wraps a paragraph that the regular weight keeps, which is why the highlight does not change weight")
    func semiboldWordReflows() {
        let text = "Quick note before I forget. For the launch video, open on the empty desk, then the record button, then the words appearing as I speak."
        func lineCount(emphasising word: String?, width: CGFloat) -> Int {
            let regular = NSFont.systemFont(ofSize: 17)
            let storage = NSMutableAttributedString(string: text, attributes: [.font: regular])
            if let word {
                storage.addAttribute(.font, value: NSFont.systemFont(ofSize: 17, weight: .semibold), range: (text as NSString).range(of: word))
            }
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            let textStorage = NSTextStorage(attributedString: storage)
            textStorage.addLayoutManager(layout)
            layout.ensureLayout(for: container)
            var lines = 0
            layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, _, _ in lines += 1 }
            return lines
        }
        #expect(lineCount(emphasising: nil, width: 361) == 3)
        #expect(lineCount(emphasising: "video,", width: 361) == 4)
    }

    // MARK: - Synthetic karaoke

    private func cumulative(_ tokens: [String]) -> [Int] {
        var running = 0
        return tokens.map {
            running += $0.count
            return running
        }
    }

    @Test("tokenizing drops the whitespace between words")
    func syntheticTokensDropWhitespace() {
        #expect(SegmentCard.syntheticKaraokeTokens("  ciao \n mondo  ") == ["ciao", "mondo"])
        #expect(SegmentCard.syntheticKaraokeTokens("   ").isEmpty)
    }

    @Test("the spoken token walks from the first to the last across the segment")
    func syntheticIndexWalksTokens() {
        let counts = cumulative(["uno", "due", "tre"])
        #expect(SegmentCard.syntheticKaraokeIndex(cumulativeChars: counts, progress: 0) == 0)
        #expect(SegmentCard.syntheticKaraokeIndex(cumulativeChars: counts, progress: 0.5) == 1)
        #expect(SegmentCard.syntheticKaraokeIndex(cumulativeChars: counts, progress: 1) == 2)
    }

    @Test("progress outside 0…1 clamps to the first and last token")
    func syntheticIndexClamps() {
        let counts = cumulative(["uno", "due", "tre"])
        #expect(SegmentCard.syntheticKaraokeIndex(cumulativeChars: counts, progress: -3) == 0)
        #expect(SegmentCard.syntheticKaraokeIndex(cumulativeChars: counts, progress: 9) == 2)
    }

    @Test("the rendered line keeps the words spaced with no trailing space, and no wash or font of its own")
    func syntheticTextJoinsWords() {
        let line = SegmentCard.syntheticKaraokeLine(tokens: ["uno", "due", "tre"])
        #expect(String(line.text.characters) == "uno due tre")
        #expect(line.text.runs.allSatisfy { $0.backgroundColor == nil && $0.font == nil })
    }

    @Test("a token's wash takes the space after it, the last token's none, and the counts walk the tokens")
    func syntheticRangesCoverEachToken() {
        let line = SegmentCard.syntheticKaraokeLine(tokens: ["uno", "però", "tre"])
        let string = String(line.text.characters) as NSString
        #expect(line.ranges.map(string.substring(with:)) == ["uno ", "però ", "tre"])
        #expect(line.cumulativeChars == cumulative(["uno", "però", "tre"]))
    }

    // MARK: - The wash in the text view

    @Test("the wash follows the clock as a drawing-only mark, one line tall on the first line and the last, and leaves with karaoke")
    func washFollowsTheClock() throws {
        let style = TranscriptTextStyle(step: TranscriptTextStep(0), serif: false, color: .black)
        let line = SegmentCard.syntheticKaraokeLine(tokens: Array(repeating: "same", count: 40))
        let clock = TranscriptPlayback()
        let view = TranscriptNSTextView.make()
        view.appearance = NSAppearance(named: .aqua)
        view.show(line.text, style: style)
        view.frame = NSRect(x: 0, y: 0, width: 240, height: view.height(forWidth: 240))
        view.follow(TranscriptKaraoke(clock: clock, wash: Color(red: 1, green: 0, blue: 0)) { clock in
            line.ranges[min(Int(clock.watchedTime), line.ranges.count - 1)]
        })
        let layout = try #require(view.layoutManager)
        let storage = try #require(view.textStorage)
        let lineHeight = layout.defaultLineHeight(for: style.font)
        #expect(view.bounds.height > 3 * lineHeight)
        for (time, token) in [(0.0, 0), (39.0, 39)] {
            clock.currentTime = time
            var run = NSRange()
            #expect(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: line.ranges[token].location, effectiveRange: &run) != nil)
            #expect(run == line.ranges[token])
            #expect(storage.attribute(.backgroundColor, at: line.ranges[token].location, effectiveRange: nil) == nil)
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let scale = CGFloat(rep.pixelsHigh) / view.bounds.height
            let boxes = TranscriptTextMenuTests.washedRowRuns(rep).map { CGFloat($0) / scale }
            #expect(boxes.count == 1)
            #expect(boxes.allSatisfy { abs($0 - lineHeight) <= 1.5 }, "boxes \(boxes) pt, line \(lineHeight) pt")
        }
        view.follow(nil)
        clock.currentTime = 0
        #expect(layout.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil) == nil)
    }

    @Test("the card's own wash colour keeps to the line too, in light and dark", arguments: [NSAppearance.Name.aqua, .darkAqua])
    func themeWashKeepsToTheLine(_ appearanceName: NSAppearance.Name) throws {
        let style = TranscriptTextStyle(step: TranscriptTextStep(0), serif: false, color: DS.Color.primaryText)
        let line = SegmentCard.syntheticKaraokeLine(tokens: Array(repeating: "same", count: 40))
        let clock = TranscriptPlayback()
        let view = TranscriptNSTextView.make()
        let appearance = try #require(NSAppearance(named: appearanceName))
        view.appearance = appearance
        view.show(line.text, style: style)
        view.frame = NSRect(x: 0, y: 0, width: 240, height: view.height(forWidth: 240))
        let lineHeight = try #require(view.layoutManager).defaultLineHeight(for: style.font)
        let unwashed = try Self.render(view, in: appearance)
        view.follow(TranscriptKaraoke(clock: clock, wash: DS.Color.nowWordWash) { clock in
            line.ranges[min(Int(clock.watchedTime), line.ranges.count - 1)]
        })
        for time in [0.0, 39.0] {
            clock.currentTime = time
            let washed = try Self.render(view, in: appearance)
            let scale = CGFloat(washed.pixelsHigh) / view.bounds.height
            let boxes = Self.changedRowRuns(unwashed, washed).map { CGFloat($0) / scale }
            #expect(boxes.count == 1, "boxes \(boxes) pt")
            #expect(boxes.allSatisfy { abs($0 - lineHeight) <= 1.5 }, "boxes \(boxes) pt, line \(lineHeight) pt")
        }
    }

    @Test("a text view SwiftUI lets go of stops following the clock, also when the pool has no room left for it")
    func droppedViewLeavesTheClock() {
        let clock = TranscriptPlayback()
        let view = TranscriptNSTextView.make()
        view.show(AttributedString("uno due"), style: TranscriptTextStyle(step: TranscriptTextStep(0), serif: false, color: .black))
        view.follow(TranscriptKaraoke(clock: clock, wash: .red) { _ in NSRange(location: 0, length: 4) })
        #expect(clock.clockWatcherCount == 1)
        for _ in 0..<TranscriptTextViewPool.limit { TranscriptTextViewPool.give(TranscriptNSTextView.make()) }
        defer { for _ in 0..<TranscriptTextViewPool.limit { _ = TranscriptTextViewPool.take() } }
        TranscriptTextView.dismantleNSView(view, coordinator: ())
        #expect(clock.clockWatcherCount == 0)
        #expect(view.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: 0, effectiveRange: nil) == nil)
    }

    private static func render(_ view: NSView, in appearance: NSAppearance) throws -> NSBitmapImageRep {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        appearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: rep) }
        return rep
    }

    /// How many pixel rows each band that differs between two renders covers, top to bottom.
    private static func changedRowRuns(_ before: NSBitmapImageRep, _ after: NSBitmapImageRep) -> [Int] {
        var runs: [Int] = []
        var current = 0
        for y in 0..<after.pixelsHigh {
            let changed = (0..<after.pixelsWide).contains { x in
                guard let old = before.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      let new = after.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                let deltas = [old.redComponent - new.redComponent, old.greenComponent - new.greenComponent,
                              old.blueComponent - new.blueComponent, old.alphaComponent - new.alphaComponent]
                return deltas.contains { abs($0) > 0.02 }
            }
            if changed {
                current += 1
            } else if current > 0 {
                runs.append(current)
                current = 0
            }
        }
        if current > 0 { runs.append(current) }
        return runs
    }
}

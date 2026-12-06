import AppKit
import ParolaCore
import ParolaTestSupport
import Testing
@testable import Parola

@MainActor
@Suite("Transcript editor render")
struct TranscriptEditorRenderTests {
    static func style() -> TranscriptEditorStyle {
        TranscriptEditorStyle(
            font: .systemFont(ofSize: 17), leading: 5, textColor: .black,
            labelFont: .systemFont(ofSize: 13, weight: .medium), chapterFont: .systemFont(ofSize: 20, weight: .semibold),
            timeFont: .systemFont(ofSize: 12), timestampsShown: true
        )
    }

    static func decor(favorites: Set<Int>, chapters: [Chapter]) -> TranscriptEditorDecorInputs {
        TranscriptEditorDecorInputs(
            favorites: favorites, chapters: chapters, timestamps: TranscriptTimestamps(), speakerColorIndices: [:],
            look: TranscriptEditorDecor.Look(style: style(), primary: .black, secondary: .gray, star: .orange, highlight: .systemBlue),
            speakerColor: { $0 == "Ann" ? .systemRed : .systemTeal }
        )
    }

    static let segments = [
        TranscriptSegment(id: 0, start: 0, end: 2, text: "Welcome to the show.", speaker: "Ann"),
        TranscriptSegment(id: 1, start: 2, end: 4, text: "Today we talk about rivers.", speaker: "Ann"),
        TranscriptSegment(id: 2, start: 4, end: 6, text: "Thanks for having me.", speaker: "Bo"),
        TranscriptSegment(id: 3, start: 60, end: 63, text: "Let us start with the delta.", speaker: "Ann"),
        TranscriptSegment(id: 4, start: 63, end: 66, text: "It moves every year.", speaker: "Bo", words: [
            WordTiming(id: "4-0", word: "It", start: 63, end: 63.4, probability: 0.9),
            WordTiming(id: "4-1", word: "moves", start: 63.4, end: 64, probability: 0.9),
            WordTiming(id: "4-2", word: "every", start: 64, end: 65, probability: 0.9, estimated: true),
            WordTiming(id: "4-3", word: "year.", start: 65, end: 66, probability: 0.9, estimated: true),
        ]),
    ]

    static func controller(width: CGFloat = 640, height: CGFloat = 520, chapterStart: Double = 60) -> (TranscriptEditorController, NSWindow) {
        let controller = TranscriptEditorController(defaults: temporaryDefaults())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        window.contentView = controller.scrollView
        controller.textView.columnWidth = min(520, width - 80)
        let chapters = [Chapter(id: "c1", title: "The delta", start: chapterStart)]
        let openings = ChapterPlacement.openings(chapters: chapters, segments: segments)
        controller.update(
            source: TranscriptEditorSource(
                entryID: "e1", version: 1, segments: segments,
                options: TranscriptParagraphBuilder.Options(showsSpeakers: true, chapterOpenings: Set(openings.keys)), openings: openings
            ),
            style: style(), decor: decor(favorites: [1], chapters: chapters), current: 3,
            find: TranscriptEditorFindInputs(matches: [delta], currentID: delta.id)
        )
        return (controller, window)
    }

    static let delta = TranscriptMatch(segmentID: 3, range: 22..<27)

    static func render(_ view: NSView) -> NSBitmapImageRep? {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    @Test("the editor draws into a bitmap off screen", arguments: [(640.0, 60.0), (300.0, 0.0)])
    func rendersOffScreen(width: Double, chapterStart: Double) throws {
        let (controller, window) = Self.controller(width: width, chapterStart: chapterStart)
        defer { window.close() }
        controller.textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        let rep = try #require(Self.render(controller.scrollView))
        if let folder = ProcessInfo.processInfo.environment["PAROLA_EDITOR_RENDER_DIR"],
           let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("editor-\(Int(width)).png"))
        }
        #expect(rep.pixelsWide > 0)
    }
}

import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("Trim Audio sheet")
struct TrimSheetModelTests {
    private static func words(_ segment: Int, _ tokens: [(String, Double, Double)]) -> [WordTiming] {
        tokens.enumerated().map { index, token in
            WordTiming(id: "\(segment)-\(index)", word: token.0, start: token.1, end: token.2, probability: 1)
        }
    }

    private static let transcript = Transcript(
        segments: [
            TranscriptSegment(id: 0, start: 2, end: 4, text: "we can start.", words: words(0, [
                ("we", 2.0, 2.3), ("can", 2.4, 2.8), ("start.", 3.0, 3.8),
            ])),
            TranscriptSegment(id: 1, start: 5, end: 7, text: "Okay, so", words: words(1, [("Okay,", 5.0, 5.6), ("so", 5.8, 6.9)])),
            TranscriptSegment(id: 2, start: 8, end: 10, text: "the first thing", words: words(2, [
                ("the", 8.0, 8.2), ("first", 8.3, 8.9), ("thing", 9.0, 9.9),
            ])),
            TranscriptSegment(id: 3, start: 12, end: 14, text: "and then.", words: words(3, [("and", 12.0, 12.5), ("then.", 12.6, 13.5)])),
        ],
        language: "en", modelName: "m", durationSeconds: 20
    )

    private func draft() -> TrimDraft {
        TrimDraft(duration: 20, transcript: Self.transcript)
    }

    @Test("a dragged edge inside a word moves to its nearer edge within 0.4 s; with ⌥, or farther, or between words, it stays")
    func snapping() {
        var draft = draft()
        draft.set(.start, to: 2.75, snapping: true)
        #expect(draft.start == 2.8)
        draft.set(.start, to: 6.35, snapping: true)
        #expect(draft.start == 6.35)
        draft.set(.start, to: 3.1, snapping: true)
        #expect(draft.start == 3.0)
        draft.set(.start, to: 3.1, snapping: false)
        #expect(draft.start == 3.1)
        draft.set(.end, to: 4.5, snapping: true)
        #expect(draft.end == 4.5)
    }

    @Test("typed times read as m:ss.s and h:mm:ss.s, never snap, and stay inside the recording and its other edge")
    func typedTimes() {
        #expect(TrimDraft.parse("0:02.75") == 2.75)
        #expect(TrimDraft.parse("1:02:13.5") == 3733.5)
        #expect(TrimDraft.parse("abc") == nil)
        #expect(TrimDraft.fieldText(2.75) == "0:02.8")
        #expect(TrimDraft.fieldText(3733.5) == "1:02:13.5")
        var draft = draft()
        draft.set(.start, to: TrimDraft.parse("0:02.75") ?? 0, snapping: false)
        #expect(draft.start == 2.75)
        draft.set(.end, to: 99, snapping: false)
        #expect(draft.end == 20)
        draft.set(.end, to: 1, snapping: false)
        #expect(draft.end == 2.75)
    }

    @Test("nothing picked removes nothing; the edges and each cut are what goes")
    func removedParts() throws {
        var draft = draft()
        #expect(!draft.removesSomething)
        draft.set(.start, to: 1, snapping: false)
        draft.set(.end, to: 15, snapping: false)
        let cut = draft.addCut(around: 7.5)
        #expect(draft.removed == [0..<1, 6.5..<8.5, 15..<20])
        #expect(draft.removesSomething)
        draft.removeCut(cut)
        #expect(draft.removed == [0..<1, 15..<20])
        draft.set(.start, to: 19.5, snapping: false)
        #expect(!draft.removesSomething)
    }

    @Test("Trim to Speech keeps half a second either side of the words")
    func trimToSpeech() {
        var draft = draft()
        draft.trimToSpeech()
        #expect(draft.start == 1.5)
        #expect(draft.end == 14)
    }

    @Test("selected lines make one cut per run, from midway to the lines around it to midway after")
    func cutsFromASelection() {
        var draft = draft()
        draft.addCuts(forLines: [1, 2])
        #expect(draft.cuts.map { $0.from..<$0.to } == [4.5..<11])
        var ends = self.draft()
        ends.addCuts(forLines: [0, 3])
        #expect(ends.cuts.map { $0.from..<$0.to } == [0..<4.5, 11..<20])
    }

    @Test("the words either side of an edge read as the line under the strip")
    func context() {
        let words = draft().context(at: 4.5, count: 3)
        #expect(words.before == "we can start.")
        #expect(words.after == "Okay, so the")
        #expect(TrimSheet.contextLine(before: words.before, after: words.after) == "…we can start. ‖ Okay, so the…")
        #expect(TrimSheet.contextLine(before: "", after: "we") == "‖ we…")
    }

    @Test("the impact line counts what goes and leaves out what is zero; the stale line names what is kept")
    func impactText() throws {
        let plan = try #require(TrimPlan(removing: [4.5..<11, 18..<20], duration: 3733, sampleRate: 1_000))
        let flags = [EntryFlag(time: 6), EntryFlag(time: 15)]
        var transcript = Self.transcript
        transcript.summary = Summary(text: "A summary.")
        transcript.chatHistory = [ChatMessage(role: .user, text: "Hi?")]
        transcript.chapters = [
            Chapter(id: "a", title: "A", start: 0), Chapter(id: "b", title: "B", start: 5), Chapter(id: "c", title: "C", start: 11),
        ]
        let impact = TrimImpact(plan: plan, transcript: transcript, flags: flags)

        #expect(TrimSheetCopy.impact(impact) == "Removes 0:09 of 1:02:13, with 2 lines, 1 flag, and 1 chapter.")
        #expect(TrimSheetCopy.stale(impact.staleParts) == "Kept and marked as written before the trim: summary and chat.")
        let silence = TrimImpact(plan: try #require(TrimPlan(removing: [15..<17], duration: 20, sampleRate: 1_000)), transcript: transcript, flags: [])
        #expect(TrimSheetCopy.impact(silence) == "Removes 0:02 of 0:20.")
        #expect(TrimSheetCopy.stale(silence.staleParts) == nil)
    }

    @Test("the sheet's lines and the line under the title read in Italian")
    func italian() throws {
        let path = try #require(Bundle.main.path(forResource: "it", ofType: "lproj"))
        let italian = try #require(Bundle(path: path))
        #expect(TrimSheetCopy.original(days: 30, bundle: italian).contains("Eliminati di recente"))
        #expect(AppModel.trimFailure(TrimRefusal.videoCodec, bundle: italian) != AppModel.trimFailure(TrimRefusal.videoCodec))
        #expect(TrimStaleNote.text(for: .summary, bundle: italian) != TrimStaleNote.text(for: .summary))
    }
}

extension TrimSheetModelTests {
    @Test("every refusal of a video reads in Italian, Spanish, French and German")
    func videoRefusalsAreTranslated() throws {
        let refusals: [TrimRefusal] = [
            .videoCodec, .videoContainer, .protectedMedia, .severalVideoTracks, .transparency, .textTracks, .soundStartsLate,
            .volumeCannotClone, .unreadablePicture, .unreadable, .severalTracks, .notEnoughRoom, .wrongLength,
        ]
        for language in ["it", "es", "fr", "de"] {
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            for refusal in refusals {
                let english = AppModel.trimFailure(refusal)
                let translated = AppModel.trimFailure(refusal, bundle: bundle)
                #expect(translated != english, "\(language) \(refusal)")
            }
            #expect(TrimSheetCopy.reencoding(bundle: bundle) != TrimSheetCopy.reencoding(), "\(language)")
        }
    }
}

extension TrimSheetModelTests {
    @Test("with a picture, the cuts the sheet shows land where frames start, as the trim will put them")
    func snapsToFrames() throws {
        let frames = VideoFrames(timescale: 3_000, starts: (0..<600).map { Int64($0 * 100) }, end: 60_000)
        var draft = TrimDraft(duration: 20, transcript: Self.transcript, frames: frames)
        draft.set(.start, to: 1.01, snapping: false)
        draft.set(.end, to: 15.249, snapping: false)
        let cut = draft.addCut(around: 7.5)
        draft.set(.cutFrom(cut), to: 6.51, snapping: false)

        let plan = try #require(draft.plan(sampleRate: 48_000))

        #expect(draft.start == 1.01)
        #expect(plan.removed.count == 3)
        for bound in plan.removed.flatMap({ [$0.lowerBound, $0.upperBound] }) where bound > 0 && bound < 20 {
            let frame = bound * 30
            #expect(abs(frame - frame.rounded()) < 1e-6)
        }
        #expect(abs(plan.removed[0].upperBound - 1.0) < 1e-9)
        #expect(abs(plan.removed[2].lowerBound - 15.233333333333333) < 1e-9)
        #expect(plan.removed[2].upperBound == 20)
    }

    @Test("the original line gives the size for a recording with a picture; the progress line adds the time left after 5 s")
    func videoLines() {
        let size = ByteCountFormatter.string(fromByteCount: 2_100_000_000, countStyle: .file)
        #expect(TrimSheetCopy.original(days: 30, bytes: 2_100_000_000) == "The original recording (\(size)) moves to Recently Deleted and stays there for 30 days.")
        #expect(TrimSheetCopy.original(days: 30, bytes: nil) == TrimSheetCopy.original(days: 30))
        #expect(TrimSheetCopy.progress(0.4, elapsed: 4) == TrimSheetCopy.progress(0.4))
        let percent = AppFormat.percent(0.4)
        #expect(TrimSheetCopy.progress(0.4, elapsed: 160) == "Trimming… \(percent) · about 4 min left")
        #expect(TrimSheetCopy.progress(0.4, elapsed: 20) == "Trimming… \(percent) · less than a minute left")
        #expect(TrimSheetCopy.progress(1, elapsed: 160) == TrimSheetCopy.progress(1))
    }

    @Test("the impact line rounds to the nearest second, and a cut that rounds to nothing reads as less than a second")
    func impactRounds() throws {
        let short = TrimImpact(plan: try #require(TrimPlan(removing: [15..<18.6], duration: 20, sampleRate: 1_000)), transcript: Self.transcript, flags: [])
        #expect(TrimSheetCopy.impact(short) == "Removes 0:04 of 0:20.")
        let tiny = TrimImpact(plan: try #require(TrimPlan(removing: [15..<15.3], duration: 20, sampleRate: 1_000)), transcript: Self.transcript, flags: [])
        #expect(TrimSheetCopy.impact(tiny) == "Removes less than a second of 0:20.")
    }
}

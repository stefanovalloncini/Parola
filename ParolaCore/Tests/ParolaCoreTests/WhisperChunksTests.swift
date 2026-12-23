import Foundation
import Testing
import os
@preconcurrency import WhisperKit
@testable import ParolaCore

/// IT babble10's shape: sentences with pauses, one cut in a silent pause and one in babble 14 dB under the voice.
@Suite("Whisper chunks")
struct WhisperChunksTests {
    private static let rate = WhisperKit.sampleRate

    /// `seconds` of voice at 0.05 RMS, a third of each 100 ms quieter, so it reads as speech and not a tone.
    private static func voice(_ seconds: Double) -> [Float] {
        (0..<Int(seconds * 10)).flatMap { [Float](repeating: $0.isMultiple(of: 3) ? 0.02 : 0.05, count: rate / 10) }
    }

    private static func pause(_ seconds: Double, level: Float) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { $0.isMultiple(of: 2) ? level : -level }
    }

    private static func at(_ seconds: Double) -> Int { Int(seconds * Double(rate)) }

    private static let recording = voice(9.5) + pause(1, level: 0) + voice(9) + pause(1, level: 0.01) + voice(9.5)
    private static let chunks = [0..<at(10), at(10)..<at(20), at(20)..<recording.count]

    @Test("only a chunk cut in a noisy pause is heard past its cut, and never past the recording")
    func noisyCutsAreHeardPast() {
        let pieces = WhisperChunks.pieces(Self.chunks, in: Self.recording)
        #expect(pieces.map(\.start) == Self.chunks.map(\.lowerBound))
        #expect(pieces.map(\.end) == Self.chunks.map(\.upperBound))
        #expect(pieces.map(\.heardTo) == [Self.at(10), Self.at(24), Self.recording.count])

        let long = WhisperChunks.pieces(Self.chunks, in: Self.recording, lookahead: 20)
        #expect(long[1].heardTo == Self.recording.count)
    }

    @Test("a piece heard past its cut keeps what was said before it, word by word, and stops seeking there")
    func linesPastTheCutGo() {
        let piece = WhisperChunks.Piece(start: Self.at(10), end: Self.at(20), heardTo: Self.at(24))
        let words = [
            WordTiming(word: " sono", tokens: [1], start: 4, end: 4.5, probability: 1),
            WordTiming(word: " costituite", tokens: [2], start: 4.5, end: 5.5, probability: 1),
            WordTiming(word: " dal", tokens: [3], start: 5.5, end: 6, probability: 1),
            WordTiming(word: " flusso.", tokens: [4], start: 6, end: 9.5, probability: 1),
            WordTiming(word: " Del", tokens: [5], start: 10, end: 10.4, probability: 1),
            WordTiming(word: " Potro", tokens: [6], start: 10.4, end: 11.5, probability: 1),
        ]
        let segments = [
            TranscriptionSegment(seek: 0, start: 0, end: 4, text: " Le correnti di risacca"),
            TranscriptionSegment(seek: 0, start: 4, end: 11.5, text: " sono costituite dal flusso. Del Potro", words: words),
            TranscriptionSegment(seek: 0, start: 9.8, end: 12, text: " ha avuto"),
            TranscriptionSegment(seek: 0, start: 12, end: 14, text: " un vantaggio.", words: [
                WordTiming(word: " un vantaggio.", tokens: [7], start: 12, end: 14, probability: 1),
            ]),
        ]
        let kept = WhisperChunks.kept(segments, of: piece, keepsWords: false)
        #expect(kept.map(\.text) == [" Le correnti di risacca", " sono costituite dal flusso."])
        #expect(kept.map(\.start) == [10, 14])
        #expect(kept.map(\.end) == [14, 19.5])
        #expect(kept.map(\.seek) == [Self.at(10), Self.at(10)])
        #expect(kept.allSatisfy { $0.words == nil })
        #expect(WhisperChunks.kept(segments, of: piece, keepsWords: true)[1].words?.map(\.end) == [14.5, 15.5, 16, 19.5])

        var plain = piece
        plain.heardTo = plain.end
        #expect(WhisperChunks.kept(segments, of: plain, keepsWords: false).map(\.start) == [10, 14, 19.8])

        let options = WhisperChunks.options(DecodingOptions(chunkingStrategy: .vad), for: piece)
        #expect(options.chunkingStrategy == ChunkingStrategy.none)
        #expect(options.windowClipTime == 5)
        #expect(options.wordTimestamps)
        #expect(!WhisperChunks.options(DecodingOptions(chunkingStrategy: .vad), for: plain).wordTimestamps)
    }

    /// EN cafe's shape: voice that never drops under EnergyVAD's 0.02, and sentence gaps left to the noise.
    private static func loud(_ seconds: Double) -> [Float] { voice(seconds).map { $0 * 4 } }

    private static func cafe(noise: Float) -> [Float] {
        loud(8) + pause(2.5, level: noise) + loud(9.5) + pause(2.5, level: noise) + loud(17.5)
    }

    @Test("a cut WhisperKit puts inside speech under noise moves to the sentence gap and is heard past")
    func cutInNoiseMovesToTheGap() async throws {
        let recording = Self.cafe(noise: 0.04)
        let window = 30 * Self.rate
        let whisperKit = try await VADAudioChunker(vad: EnergyVAD())
            .chunkAll(audioArray: recording, maxChunkLength: window, decodeOptions: nil)
        #expect(whisperKit.first?.audioSamples.count == window)

        let cut = WhisperChunks.chunks(recording, window: window, vad: EnergyVAD())
        #expect(cut.chunks.count == 2)
        #expect((Self.at(18)...Self.at(20.5)).contains(cut.chunks[0].upperBound))
        #expect(cut.chunks.last?.upperBound == recording.count)
        #expect(cut.moved == [cut.chunks[0].upperBound])
        let pieces = WhisperChunks.pieces(cut.chunks, in: recording, moved: cut.moved)
        #expect(pieces[0].heardTo == cut.chunks[0].upperBound + Self.at(4))

        let babble = WhisperChunks.chunks(Self.cafe(noise: 0.1), window: window, vad: EnergyVAD())
        #expect(babble.chunks.first?.upperBound == window)
        #expect(babble.moved.isEmpty)
    }

    @Test("cuts already in the quietest pause stay where WhisperKit puts them")
    func quietCutsStay() async throws {
        let recording = Self.recording + Self.pause(1, level: 0) + Self.voice(25)
        let window = 30 * Self.rate
        let whisperKit = try await VADAudioChunker(vad: EnergyVAD())
            .chunkAll(audioArray: recording, maxChunkLength: window, decodeOptions: nil)
            .map { $0.seekOffsetIndex..<($0.seekOffsetIndex + $0.audioSamples.count) }
        let cut = WhisperChunks.chunks(recording, window: window, vad: EnergyVAD())
        #expect(whisperKit.count == 3)
        #expect(cut.chunks == whisperKit)
        #expect(cut.moved.isEmpty)
    }

    /// AMI ES2004d's shape: a meeting recorded so quietly that none of it reaches EnergyVAD's 0.02.
    @Test("a recording under EnergyVAD's level is cut in its pause, not where WhisperKit cuts inside the speech")
    func quietRecordingIsCutInItsPause() async throws {
        let quiet = { (seconds: Double) in Self.voice(seconds).map { $0 / 4 } }
        let recording = quiet(19) + Self.pause(1, level: 0.0005) + quiet(19)
        let window = 30 * Self.rate
        let whisperKit = try await VADAudioChunker(vad: EnergyVAD())
            .chunkAll(audioArray: recording, maxChunkLength: window, decodeOptions: nil)
        #expect(whisperKit.first?.audioSamples.count == Self.at(22.5))

        let cut = WhisperChunks.chunks(recording, window: window, vad: EnergyVAD())
        #expect(cut.chunks.count == 2)
        #expect((Self.at(19)...Self.at(20)).contains(cut.chunks[0].upperBound))
        #expect(cut.chunks.last?.upperBound == recording.count)
        #expect(cut.moved.isEmpty)
    }

    /// Decodes nothing; notes the options each piece's audio, told apart by its length, was handed.
    private final class OptionsTakingKit: WhisperKit {
        let taken = OSAllocatedUnfairLock<[Int: DecodingOptions]>(initialState: [:])

        override func transcribe(
            audioArray: [Float],
            decodeOptions: DecodingOptions? = nil,
            callback: TranscriptionCallback? = nil,
            segmentCallback: SegmentDiscoveryCallback? = nil
        ) async throws -> [TranscriptionResult] {
            taken.withLock { $0[audioArray.count] = decodeOptions }
            return []
        }
    }

    @Test("a piece after WhisperKit's first batch of 16 is decoded with its own options, not its batch slot's")
    func laterBatchesKeepTheirOptions() async throws {
        let kit = try await OptionsTakingKit(WhisperKitConfig(
            model: "tiny", verbose: false, logLevel: .none, prewarm: false, load: false, download: false
        ))
        var pieces: [WhisperChunks.Piece] = []
        var start = 0
        for index in 0..<20 {
            let end = start + (index + 1) * 100
            pieces.append(WhisperChunks.Piece(start: start, end: end, heardTo: index == 17 ? end + 50 : end))
            start = end
        }
        let options = DecodingOptions(concurrentWorkerCount: 16, chunkingStrategy: .vad)
        let results = await WhisperChunks.decode(pieces, of: [Float](repeating: 0, count: start), options: options, kit: kit)

        #expect(results.count == pieces.count)
        let taken = kit.taken.withLock { $0 }
        for piece in pieces {
            let wanted = WhisperChunks.options(options, for: piece)
            #expect(taken[piece.heardTo - piece.start]?.windowClipTime == wanted.windowClipTime)
            #expect(taken[piece.heardTo - piece.start]?.wordTimestamps == wanted.wordTimestamps)
        }
    }

    private static func seam(_ kept: String, _ past: String, _ opening: String) -> [Int] {
        let words = { (line: String) in line.split(separator: " ").map { " " + $0 } }
        let mend = WhisperChunks.seam(kept: words(kept), past: words(past), opening: words(opening))
        return [mend.restored, mend.doubled]
    }

    /// The meeting fixture's seams at 16:09 and 21:24, and the agreements that leave a seam alone.
    @Test("where a piece heard past its cut first agrees with the next chunk says what that chunk skipped or wrote again")
    func seamsSquareWithTheNextChunk() {
        #expect(Self.seam("quindi viene squintato", "in tutte le sue... esatto, esatto", "- Esatto, o i gruppi") == [4, 0])
        #expect(Self.seam("devo fare nel 1130 e", "me ne avanzano anche per il gruppo", "e me ne avanzano anche") == [0, 1])
        #expect(Self.seam("devo fare nel 1130", "e me ne avanzano", "e me ne avanzano") == [0, 0])
        #expect(Self.seam("le sue", "in tutte le esatto o", "tutta la esatto o i") == [0, 0])
        #expect(Self.seam("ci vediamo", "grazie a tutti", "allora vediamo il forecast") == [0, 0])
        #expect(Self.seam("ne ho", "e poi il resto", "il caso del gruppo") == [0, 0])
        #expect(Self.seam("viene squintato", "squintato esatto", "esatto o i gruppi") == [0, 0])
        #expect(Self.seam("viene squintato", "in tutte", "") == [0, 0])
    }

    @Test("a piece heard past its cut keeps the words the next chunk skipped and drops the one it wrote again")
    func keptLinesFollowTheSeam() {
        let piece = WhisperChunks.Piece(start: Self.at(10), end: Self.at(20), heardTo: Self.at(24))
        let timed = { (words: [(String, Float, Float)]) in
            words.map { WordTiming(word: $0.0, tokens: [1], start: $0.1, end: $0.2, probability: 1) }
        }
        let skipped = [
            TranscriptionSegment(seek: 0, start: 7, end: 10.7, text: " quindi viene squintato in tutte le sue...", words: timed([
                (" quindi", 7, 8), (" viene", 8, 9), (" squintato", 9, 9.9),
                (" in", 10.1, 10.2), (" tutte", 10.2, 10.4), (" le", 10.4, 10.5), (" sue...", 10.5, 10.7),
            ])),
            TranscriptionSegment(seek: 0, start: 10.8, end: 12, text: " esatto, esatto", words: timed([
                (" esatto,", 10.8, 11.2), (" esatto", 11.4, 12),
            ])),
        ]
        let restored = WhisperChunks.kept(skipped, of: piece, keepsWords: false, opening: ["-", "Esatto,", "o", "i"])
        #expect(restored.map(\.text) == [" quindi viene squintato in tutte le sue..."])
        #expect(restored.map(\.end) == [20.7])
        #expect(WhisperChunks.kept(skipped, of: piece, keepsWords: false).map(\.text) == [" quindi viene squintato"])

        let straddling = [
            TranscriptionSegment(seek: 0, start: 6, end: 11.5, text: " fare nel 1130 e me ne avanzano", words: timed([
                (" fare", 6, 6.5), (" nel", 6.5, 7), (" 1130", 7, 9), (" e", 9, 10.4),
                (" me", 10.4, 10.6), (" ne", 10.6, 10.8), (" avanzano", 10.8, 11.5),
            ])),
        ]
        let doubled = WhisperChunks.kept(straddling, of: piece, keepsWords: true, opening: ["e", "me", "ne", "avanzano"])
        #expect(doubled.map(\.text) == [" fare nel 1130"])
        #expect(doubled.map(\.end) == [19])
        #expect(doubled.first?.words?.count == 3)
    }

    @Test("a decode heard past its cut that opens 8 s in or later is one to decode again")
    func lateOpenings() {
        #expect(WhisperChunks.opensLate([TranscriptionSegment(start: 22.2, end: 24.9, text: " fair till he went away.")]))
        #expect(!WhisperChunks.opensLate([TranscriptionSegment(start: 1.2, end: 10.6, text: " Then he kissed")]))
        #expect(!WhisperChunks.opensLate([]))
    }

    @Test("a piece decoded only up to its cut keeps no line it starts past the cut, over WhisperKit's padding")
    func plainPiecesEndAtTheirCut() {
        let piece = WhisperChunks.Piece(start: 0, end: Self.at(26.8), heardTo: Self.at(26.8))
        let segments = [
            TranscriptionSegment(start: 20, end: 26.8, text: " le basi del filtro custom per semplicare."),
            TranscriptionSegment(start: 26.96, end: 28.72, text: " - Sì."),
        ]
        #expect(WhisperChunks.kept(segments, of: piece, keepsWords: false).map(\.text) == [" le basi del filtro custom per semplicare."])
    }

    /// The phone meeting's opening chunk, 0 to 26.8 s, as one retry in eleven decoded it.
    @Test("a retry that closes its piece on a sign-off before 8 s or more of voice leaves the rest a piece of its own")
    func retriesClosingOnASignOff() {
        let piece = WhisperChunks.Piece(start: 0, end: Self.at(26.8), heardTo: Self.at(26.8))
        let talk = Self.voice(26.8)
        let options = DecodingOptions(temperature: 0)
        let line = { (text: String, start: Float, end: Float, temperature: Float) in
            [TranscriptionSegment(start: start, end: end, text: text, temperature: temperature)]
        }
        let closed = line(" Grazie a tutti.", 0, 3, 0.6)
        #expect(WhisperChunks.rest(of: piece, after: closed, in: talk, options: options)
            == WhisperChunks.Piece(start: Self.at(3), end: Self.at(26.8), heardTo: Self.at(26.8)))
        var heardPast = piece
        heardPast.heardTo = Self.at(30.8)
        #expect(WhisperChunks.rest(of: heardPast, after: closed, in: talk, options: options)?.heardTo == Self.at(30.8))
        #expect(WhisperChunks.rest(of: piece, after: closed + line(" - Sì.", 26.96, 28.72, 0.6), in: talk, options: options) != nil)

        #expect(WhisperChunks.rest(of: piece, after: line(" Grazie a tutti.", 0, 3, 0), in: talk, options: options) == nil)
        #expect(WhisperChunks.rest(of: piece, after: line(" Sì, partiamo dalla snapshot.", 0, 3, 0.6), in: talk, options: options) == nil)
        #expect(WhisperChunks.rest(of: piece, after: line(" Grazie a tutti.", 16, 19, 0.6), in: talk, options: options) == nil)
        #expect(WhisperChunks.rest(of: piece, after: closed + line(" Poi le quantità.", 6, 10, 0.6), in: talk, options: options) == nil)
        let quiet = Self.voice(3) + Self.pause(23.8, level: 0)
        #expect(WhisperChunks.rest(of: piece, after: closed, in: quiet, options: options) == nil)
    }

    /// A memo's talk written as a two-word reply stretched over it, and as " ...", which a decode of its own takes up.
    @Test("a stretched short line closing its piece before talk leaves the rest a piece of its own; before a room's noise, or as punctuation, it doesn't")
    func shortLinesClosingBeforeTalk() {
        let piece = WhisperChunks.Piece(start: 0, end: Self.at(20), heardTo: Self.at(20))
        let options = DecodingOptions(temperature: 0)
        let talk = SyntheticRoom.mixed(SyntheticRoom.talk(seconds: 20), SyntheticRoom.room(seconds: 20))
        let room = SyntheticRoom.room(seconds: 20)
        let reply = [TranscriptionSegment(start: 0, end: 20, text: " - Sure.", temperature: 0)]
        #expect(WhisperChunks.rest(of: piece, after: reply, in: talk, options: options)
            == WhisperChunks.Piece(start: Self.at(3), end: Self.at(20), heardTo: Self.at(20)))
        #expect(WhisperChunks.rest(of: piece, after: reply, in: room, options: options) == nil)
        let said = [TranscriptionSegment(start: 0, end: 2.5, text: " Va bene, ci sentiamo domani allora.", temperature: 0)]
        #expect(WhisperChunks.rest(of: piece, after: said, in: talk, options: options) == nil)
        let dots = [TranscriptionSegment(start: 0, end: 20, text: " ...", temperature: 0)]
        #expect(WhisperChunks.rest(of: piece, after: dots, in: talk, options: options) == nil)
    }

    /// A memo's near "grazie", or a far "Grazie.", alone in its window, then 12 to 14 s of a far voice.
    @Test("a greedy sign-off alone in its window, before 8 s or more of talk, leaves the rest a piece of its own; before a room's noise, after another line of its window, or close to the cut, it doesn't")
    func greedySignOffsAloneBeforeTalk() {
        let piece = WhisperChunks.Piece(start: 0, end: Self.at(20), heardTo: Self.at(20))
        let options = DecodingOptions(temperature: 0)
        let talk = SyntheticRoom.mixed(SyntheticRoom.talk(seconds: 20), SyntheticRoom.room(seconds: 20))
        let thanks = TranscriptionSegment(seek: 0, start: 0, end: 2.5, text: " grazie", temperature: 0)
        #expect(WhisperChunks.rest(of: piece, after: [thanks], in: talk, options: options)
            == WhisperChunks.Piece(start: Self.at(2.5), end: Self.at(20), heardTo: Self.at(20)))
        #expect(WhisperChunks.rest(of: piece, after: [thanks], in: SyntheticRoom.room(seconds: 20), options: options) == nil)
        let said = TranscriptionSegment(seek: 0, start: 0, end: 1.5, text: " Ci sentiamo domani.", temperature: 0)
        var closing = thanks
        closing.start = 1.5
        #expect(WhisperChunks.rest(of: piece, after: [said, closing], in: talk, options: options) == nil)
        var late = thanks
        late.start = 10
        late.end = 12.5
        #expect(WhisperChunks.rest(of: piece, after: [late], in: talk, options: options) == nil)
    }

    /// Lesson 10:44: a greedy decode wrote " Thank you." over the whole of a 28.9 s chunk of talk, and nothing else.
    @Test("a greedy sign-off stretched over its piece, with voice after its first seconds, leaves the rest a piece of its own")
    func greedySignOffsStretchedOverTalk() {
        let piece = WhisperChunks.Piece(start: 0, end: Self.at(28.9), heardTo: Self.at(28.9))
        let options = DecodingOptions(temperature: 0)
        let stretched = [TranscriptionSegment(start: 0, end: 28.9, text: " Thank you.", temperature: 0)]
        #expect(WhisperChunks.rest(of: piece, after: stretched, in: Self.voice(28.9), options: options)
            == WhisperChunks.Piece(start: Self.at(3), end: Self.at(28.9), heardTo: Self.at(28.9)))

        let quiet = Self.voice(3) + Self.pause(25.9, level: 0)
        #expect(WhisperChunks.rest(of: piece, after: stretched, in: quiet, options: options) == nil)
        let short = [TranscriptionSegment(start: 0, end: 9, text: " Thank you.", temperature: 0)]
        #expect(WhisperChunks.rest(of: piece, after: short, in: Self.voice(28.9), options: options) == nil)
    }

    /// AMI ES2004d 26:55 and IS1009c 11:31: the alignment hears no word of the made-up line and places the real one.
    @Test("a sign-off from a greedy window that its decode with word timings loses there gets no duration")
    func signOffsTheAlignmentPlacesNowhere() {
        let options = DecodingOptions(temperature: 0)
        let line = { (start: Float, end: Float, text: String, temperature: Float) in
            TranscriptionSegment(start: start, end: end, text: text, temperature: temperature)
        }
        let lines = [
            line(11.5, 14.3, " That's today's", 0),
            line(14.3, 17.2, " Thank you.", 0),
            line(17.2, 19.9, " kick off meeting.", 0),
            line(20.0, 21.1, " Thank you.", 0),
            line(22.0, 23.0, " Grazie.", 0.6),
        ]
        let timed = [
            line(12.0, 14.2, " That's today's", 0),
            line(17.8, 19.9, " kick off meeting.", 0),
            line(20.6, 20.9, " Thank you.", 0),
            line(16.0, 16.5, " Grazie.", 0),
        ]
        let placed = WhisperChunks.placingSignOffs(lines, from: timed, options: options)
        #expect(placed.map(\.start) == [11.5, 14.3, 17.2, 20.0, 22.0])
        #expect(placed.map(\.end) == [14.3, 14.3, 19.9, 21.1, 23.0])
        #expect(placed.map(\.text) == lines.map(\.text))
        #expect(WhisperChunks.placingSignOffs(lines, from: timed + [line(14.6, 15.0, " Thank you.", 0)], options: options)[1].end == 17.2)
    }

    @Test("a greedy line spread thin over a pause takes the span its words were placed over; any other line keeps its times")
    func sparseLinesTakeTheirWords() {
        let options = DecodingOptions(temperature: 0)
        let word = { (text: String, start: Float, end: Float) in WordTiming(word: text, tokens: [1], start: start, end: end, probability: 0.9) }
        let sparse = TranscriptionSegment(start: 0, end: 27.5, text: " Va bene, ci sentiamo domani allora.", temperature: 0)
        let timed = [TranscriptionSegment(start: 10.2, end: 13.9, text: " Va bene, ci sentiamo domani allora.", temperature: 0, words: [
            word(" Va", 10.2, 10.4), word(" bene,", 10.4, 10.9), word(" ci", 11.6, 11.8),
            word(" sentiamo", 11.8, 12.5), word(" domani", 12.5, 13.1), word(" allora.", 13.1, 13.9),
        ])]
        let placed = WhisperChunks.placingSparseLines([sparse], from: timed, options: options)
        #expect(placed.map(\.start) == [10.2])
        #expect(placed.map(\.end) == [13.9])

        var retried = sparse
        retried.temperature = 0.4
        let dense = TranscriptionSegment(start: 0, end: 9, text: " uno due tre quattro cinque sei sette otto nove dieci", temperature: 0)
        var elsewhere = timed[0]
        elsewhere.start = 28
        elsewhere.end = 30
        var reworded = timed[0]
        reworded.text = " Va bene, ci vediamo domani."
        let dots = TranscriptionSegment(start: 0, end: 20, text: " ...", temperature: 0)
        let dotsTimed = TranscriptionSegment(start: 5, end: 6, text: " ...", temperature: 0)
        let kept = WhisperChunks.placingSparseLines([retried, dense], from: timed, options: options)
            + WhisperChunks.placingSparseLines([sparse], from: [elsewhere, reworded], options: options)
            + WhisperChunks.placingSparseLines([dots], from: [dotsTimed], options: options)
        #expect(kept.map(\.start) == [0, 0, 0, 0])
        #expect(kept.map(\.end) == [27.5, 9, 27.5, 20], "punctuation alone is left for its talk to be decoded")
    }

    @Test("a greedy window that wrote a line spread thin over a pause is decoded again with word timings for it")
    func sparseLineWindowsAreDecodedAgain() async throws {
        let kit = try await Self.scriptedKit()
        let piece = WhisperChunks.Piece(start: 0, end: Self.at(28), heardTo: Self.at(28))
        let samples = SyntheticRoom.room(seconds: 10) + SyntheticRoom.mixed(SyntheticRoom.talk(seconds: 18), SyntheticRoom.room(seconds: 18, seed: 5))
        kit.script.withLock {
            $0[ScriptedKit.key(piece.heardTo, words: false)] = [
                TranscriptionSegment(start: 0, end: 27.5, text: " Va bene, ci sentiamo domani allora.", temperature: 0),
            ]
            $0[ScriptedKit.key(piece.heardTo, words: true)] = [
                TranscriptionSegment(start: 10.2, end: 13.9, text: " Va bene, ci sentiamo domani allora.", temperature: 0),
            ]
        }
        let options = DecodingOptions(temperature: 0, chunkingStrategy: .vad)
        let lines = await WhisperChunks.transcribe(samples, options: options, kit: kit, pieces: [piece]).flatMap(\.segments)

        #expect(lines.map(\.start) == [10.2])
        #expect(lines.map(\.end) == [13.9])
    }

    private static func noVoiceAndTalk() -> (samples: [Float], room: WhisperChunks.Piece, talk: WhisperChunks.Piece) {
        let room = SyntheticRoom.room(seconds: 20)
        let talk = SyntheticRoom.mixed(SyntheticRoom.talk(seconds: 21), SyntheticRoom.room(seconds: 21, seed: 3))
        let samples = room + talk
        return (
            samples,
            WhisperChunks.Piece(start: 0, end: room.count, heardTo: room.count),
            WhisperChunks.Piece(start: room.count, end: samples.count, heardTo: samples.count)
        )
    }

    @Test("a piece where nobody talks is decoded once, with no retries; a piece of talk keeps them")
    func voicelessPiecesAreNotRetried() async throws {
        let kit = try await OptionsTakingKit(WhisperKitConfig(
            model: "tiny", verbose: false, logLevel: .none, prewarm: false, load: false, download: false
        ))
        let (samples, room, talk) = Self.noVoiceAndTalk()
        _ = await WhisperChunks.decode([room, talk], of: samples, options: DecodingOptions(chunkingStrategy: .vad), kit: kit)

        let taken = kit.taken.withLock { $0 }
        #expect(taken[room.heardTo - room.start]?.temperatureFallbackCount == 0)
        #expect(taken[talk.heardTo - talk.start]?.temperatureFallbackCount == 5)
    }

    @Test("over no voice a window Whisper wasn't sure of, or that looped, is silence; over talk it stays")
    func unsureWindowsOverNoVoiceAreSilence() async throws {
        let kit = try await Self.scriptedKit()
        let (samples, room, talk) = Self.noVoiceAndTalk()
        let line = { (text: String, logprob: Float, ratio: Float) in
            TranscriptionSegment(start: 0, end: 2, text: text, temperature: 0, avgLogprob: logprob, compressionRatio: ratio)
        }
        let overRoom = [line(" Sì", -1.4, 1), line(" ok ok ok ok ok ok", -0.2, 3.1), line(" Grazie.", -0.3, 1)]
        let overTalk = [line(" che dicevo prima", -1.4, 1)]
        kit.script.withLock {
            $0[ScriptedKit.key(room.heardTo - room.start, words: false)] = overRoom
            $0[ScriptedKit.key(talk.heardTo - talk.start, words: false)] = overTalk
        }
        let decoded = await WhisperChunks.decode([room, talk], of: samples, options: DecodingOptions(chunkingStrategy: .vad), kit: kit)

        let heard = try decoded.map { try $0.get().flatMap(\.segments).map(\.text) }
        #expect(heard == [[" Grazie."], [" che dicevo prima"]])
    }

    @Test("a piece heard past its cut that opens late is decoded again only where someone talks")
    func lateOpeningsOverNoVoiceStay() async throws {
        let kit = try await Self.scriptedKit()
        let (samples, room, talk) = Self.noVoiceAndTalk()
        let roomPast = WhisperChunks.Piece(start: room.start, end: room.end - Self.at(4), heardTo: room.end)
        let talkPast = WhisperChunks.Piece(start: talk.start, end: talk.end - Self.at(4), heardTo: talk.end)
        let late = [TranscriptionSegment(start: 15, end: 16.4, text: " Grazie.", temperature: 0)]
        kit.script.withLock {
            $0[ScriptedKit.key(roomPast.heardTo - roomPast.start, words: true)] = late
            $0[ScriptedKit.key(talkPast.heardTo - talkPast.start, words: true)] = late
        }
        _ = await WhisperChunks.transcribe(samples, options: DecodingOptions(chunkingStrategy: .vad), kit: kit, pieces: [roomPast, talkPast])

        let asked = Set(kit.asked.withLock { $0 })
        #expect(!asked.contains(ScriptedKit.key(roomPast.end - roomPast.start, words: false)))
        #expect(asked.contains(ScriptedKit.key(talkPast.end - talkPast.start, words: false)))
    }

    @Test("a decode caught in a loop stops; talk that repeats itself for a while, a prompt's words, or a loop too short to fail don't")
    func loopsStopEarly() throws {
        let startOfTranscript = 50_258
        let stops = try #require(WhisperChunks.stoppingLoops(DecodingOptions(), wordsBelow: 50_257, after: startOfTranscript))
        let said = (0..<200).map { $0 * 7919 % 48_000 + 1_000 }
        let loop = [2_001, 2_002, 2_003, 2_004, 2_005]
        let progress = { (tokens: [Int]) in TranscriptionProgress(timings: TranscriptionTimings(), text: "", tokens: tokens) }
        let looping = Array(said.prefix(10)) + Array(repeating: loop, count: 12).flatMap { $0 }
        let repeating = Array(repeating: [2_001, 2_002, 2_003, 2_004], count: 10).flatMap { $0 } + said.prefix(12)
        let prompted = Array(repeating: [3_001, 3_002], count: 40).flatMap { $0 } + [startOfTranscript] + said.prefix(60)
        let afterTalk = Array(said.prefix(150)) + Array(repeating: loop, count: 12).flatMap { $0 }
        let stamped = said.prefix(100).flatMap { [$0, 50_364 + $0 % 7] }
        let loopStops = stops(progress(looping)), repeatStops = stops(progress(repeating)), promptStops = stops(progress(prompted))
        let afterTalkStops = stops(progress(afterTalk)), stampedStops = stops(progress(stamped)), saidStops = stops(progress(Array(said.prefix(100))))
        #expect(loopStops == false)
        #expect(repeatStops == nil, "its words pass the threshold, but its last ones talk on")
        #expect(promptStops == nil)
        #expect(afterTalkStops == nil, "stopped here, the words it has would pass the check")
        #expect(stampedStops == nil, "timestamps between the words don't count")
        #expect(saidStops == nil)
    }

    /// Answers each piece's audio, told apart by its length, from a script keyed by length and whether it asks for word timings.
    private final class ScriptedKit: WhisperKit {
        let script = OSAllocatedUnfairLock<[String: [TranscriptionSegment]]>(initialState: [:])
        let asked = OSAllocatedUnfairLock<[String]>(initialState: [])
        let held = OSAllocatedUnfairLock<[String: (suppressed: [Int], retries: Int)]>(initialState: [:])
        let failing = OSAllocatedUnfairLock<Set<String>>(initialState: [])

        static func key(_ count: Int, words: Bool) -> String { "\(count)\(words ? "w" : "")" }

        override func transcribe(
            audioArray: [Float],
            decodeOptions: DecodingOptions? = nil,
            callback: TranscriptionCallback? = nil,
            segmentCallback: SegmentDiscoveryCallback? = nil
        ) async throws -> [TranscriptionResult] {
            let key = Self.key(audioArray.count, words: decodeOptions?.wordTimestamps ?? false)
            asked.withLock { $0.append(key) }
            held.withLock { $0[key] = (decodeOptions?.suppressTokens ?? [], decodeOptions?.temperatureFallbackCount ?? 0) }
            if failing.withLock({ $0.contains(key) }) { throw WhisperError.transcriptionFailed("scripted") }
            let segments = script.withLock { $0[key] } ?? []
            return [TranscriptionResult(text: "", segments: segments, language: "it", timings: TranscriptionTimings())]
        }
    }

    private static func scriptedKit() async throws -> ScriptedKit {
        try await ScriptedKit(WhisperKitConfig(model: "tiny", verbose: false, logLevel: .none, prewarm: false, load: false, download: false))
    }

    @Test("a chunk whose decode fails is counted as lost with its length, two in a row as one place, and the rest of the run stays")
    func failedChunksAreCounted() async throws {
        let kit = try await Self.scriptedKit()
        let cuts = [0, 11, 23, 36, 46].map { Self.at(Double($0)) }
        let pieces = zip(cuts, cuts.dropFirst()).map { WhisperChunks.Piece(start: $0, end: $1, heardTo: $1) }
        let first = [TranscriptionSegment(start: 0, end: 9, text: " The first part of what was said here.", temperature: 0)]
        let last = [TranscriptionSegment(start: 0, end: 9, text: " The last part of what was said here.", temperature: 0)]
        kit.script.withLock {
            $0[ScriptedKit.key(Self.at(11), words: false)] = first
            $0[ScriptedKit.key(Self.at(10), words: false)] = last
        }
        kit.failing.withLock { $0 = [ScriptedKit.key(Self.at(12), words: false), ScriptedKit.key(Self.at(13), words: false)] }
        let lost = LostAudio()
        let options = DecodingOptions(temperature: 0, chunkingStrategy: .vad)
        let outcomes = await WhisperChunks.transcribe(Self.voice(46), options: options, kit: kit, pieces: pieces, lost: lost)
        let texts = outcomes.flatMap(\.segments).map(\.text)
        let whole = LostAudio()
        kit.failing.withLock { $0 = [] }
        _ = await WhisperChunks.transcribe(Self.voice(46), options: options, kit: kit, pieces: pieces, lost: whole)

        #expect(texts == [" The first part of what was said here.", " The last part of what was said here."])
        #expect(lost.skipped == SkippedAudio(seconds: 25, places: 1))
        #expect(whole.skipped == nil)
    }

    @Test("a chunk heard past its cut whose second decode fails keeps what the first one heard")
    func failedSecondDecodeKeepsTheFirst() async throws {
        let kit = try await Self.scriptedKit()
        let (samples, _, talk) = Self.noVoiceAndTalk()
        let past = WhisperChunks.Piece(start: talk.start, end: talk.end - Self.at(4), heardTo: talk.end)
        kit.script.withLock {
            $0[ScriptedKit.key(past.heardTo - past.start, words: true)] = [
                TranscriptionSegment(start: 15, end: 16.4, text: " ci vediamo domani", temperature: 0, words: [
                    WordTiming(word: " ci vediamo domani", tokens: [], start: 15, end: 16.4, probability: 1),
                ]),
            ]
        }
        kit.failing.withLock { $0 = [ScriptedKit.key(past.end - past.start, words: false)] }
        let lost = LostAudio()
        let options = DecodingOptions(chunkingStrategy: .vad)
        let texts = await WhisperChunks.transcribe(samples, options: options, kit: kit, pieces: [past], lost: lost)
            .flatMap(\.segments).map(\.text)

        #expect(kit.asked.withLock { $0 }.contains(ScriptedKit.key(past.end - past.start, words: false)))
        #expect(texts == [" ci vediamo domani"])
        #expect(lost.skipped == nil)
    }

    /// Decoded alone, the rest after a memo's near "grazie" came back as "Grazie." again; with the sign-offs held back it
    /// wrote the far voice's talk.
    @Test("the rest after a greedy sign-off alone in its window is decoded greedily with the sign-offs held back, and only its sure talk is kept")
    func restsAfterALoneSignOffHoldTheSignOffsBack() async throws {
        let kit = try await Self.scriptedKit()
        let piece = WhisperChunks.Piece(start: 0, end: Self.at(20), heardTo: Self.at(20))
        let samples = SyntheticRoom.mixed(SyntheticRoom.talk(seconds: 20), SyntheticRoom.room(seconds: 20))
        let restKey = ScriptedKit.key(Self.at(20) - Self.at(2.5), words: false)
        let talk = TranscriptionSegment(
            start: 0, end: 6, text: " Poi passiamo alla seconda parte del lavoro.", temperature: 0, avgLogprob: -0.6, compressionRatio: 1.1
        )
        kit.script.withLock {
            $0[ScriptedKit.key(piece.heardTo, words: false)] = [
                TranscriptionSegment(seek: 0, start: 0, end: 2.5, text: " grazie", temperature: 0, avgLogprob: -0.3, compressionRatio: 0.8),
            ]
            $0[restKey] = [
                talk,
                TranscriptionSegment(start: 6, end: 7, text: " Grazie.", temperature: 0, avgLogprob: -0.4, compressionRatio: 0.9),
                TranscriptionSegment(
                    seek: Self.at(8), start: 8, end: 12, text: " No, no, no, no, no, no, no, no, no, no, no, no.", temperature: 0,
                    avgLogprob: -0.2, compressionRatio: 9
                ),
                TranscriptionSegment(seek: Self.at(12), start: 12, end: 15, text: " e poi questo", temperature: 0, avgLogprob: -1.4, compressionRatio: 1),
            ]
        }
        let options = DecodingOptions(temperature: 0, temperatureFallbackCount: 5, chunkingStrategy: .vad)
        let signOffs = [8985, 10602]
        let results = await WhisperChunks.decode([piece], of: samples, options: options, kit: kit)
        let rests = await WhisperChunks.decodedRests(of: [piece], results: results, in: samples, options: options, kit: kit, heldBack: signOffs)

        let rest = try #require(rests[0])
        #expect(rest.0 == WhisperChunks.Piece(start: Self.at(2.5), end: Self.at(20), heardTo: Self.at(20)))
        #expect(try rest.1.get().flatMap(\.segments).map(\.text) == [talk.text])
        let recorded = kit.held.withLock { $0[restKey] }
        let asked = try #require(recorded)
        let heldBack = Set(signOffs).isSubset(of: asked.suppressed)
        #expect(heldBack)
        #expect(asked.retries == 0)
    }

    /// Held back from its sign-offs over a far voice it couldn't follow, the decode fell back on a lone "Sì.".
    @Test("a held-back rest that writes nothing but short replies adds nothing; one that writes talk keeps its replies too")
    func heldBackRestsOfShortRepliesGo() {
        let options = DecodingOptions(temperature: 0)
        let line = { (start: Float, text: String) in
            TranscriptionSegment(start: start, end: start + 2, text: text, temperature: 0, avgLogprob: -0.4, compressionRatio: 1)
        }
        let replies = TranscriptionResult(text: "", segments: [line(0, " Sì."), line(5, " Sì, sì.")], language: "it", timings: TranscriptionTimings())
        let talk = TranscriptionResult(
            text: "", segments: [line(0, " Sì."), line(5, " Poi passiamo alla seconda parte del lavoro.")], language: "it",
            timings: TranscriptionTimings()
        )
        let keptReplies = WhisperChunks.sureTalk([replies], options: options).flatMap(\.segments)
        let keptTalk = WhisperChunks.sureTalk([talk], options: options).flatMap(\.segments)
        #expect(keptReplies.isEmpty)
        #expect(keptTalk.map(\.text) == [" Sì.", " Poi passiamo alla seconda parte del lavoro."])
    }

    @Test("only the rest of a piece a retry closed on a sign-off is decoded, as a piece of its own")
    func restsOfClosedPiecesAreDecoded() async throws {
        let kit = try await Self.scriptedKit()
        let opening = WhisperChunks.Piece(start: 0, end: Self.at(26.8), heardTo: Self.at(26.8))
        let plain = WhisperChunks.Piece(start: Self.at(26.8), end: Self.at(46.6), heardTo: Self.at(46.6))
        let samples = Self.voice(46.6)
        let opened = opening.heardTo - opening.start, rest = Self.at(26.8) - Self.at(3), spoken = plain.heardTo - plain.start
        kit.script.withLock {
            $0[ScriptedKit.key(opened, words: false)] = [
                TranscriptionSegment(start: 0, end: 3, text: " Grazie a tutti.", temperature: 0.6),
            ]
            $0[ScriptedKit.key(rest, words: false)] = [
                TranscriptionSegment(start: 3, end: 7, text: " Sì, partiamo dalla snapshot.", temperature: 0),
            ]
            $0[ScriptedKit.key(spoken, words: false)] = [
                TranscriptionSegment(start: 0, end: 5, text: " No, questo qua.", temperature: 0),
                TranscriptionSegment(start: 5, end: 6, text: " Grazie.", temperature: 0),
            ]
        }
        let options = DecodingOptions(temperature: 0, chunkingStrategy: .vad)
        let results = await WhisperChunks.decode([opening, plain], of: samples, options: options, kit: kit)
        let rests = await WhisperChunks.decodedRests(of: [opening, plain], results: results, in: samples, options: options, kit: kit)

        #expect(rests.keys.sorted() == [0])
        #expect(rests[0]?.0 == WhisperChunks.Piece(start: Self.at(3), end: Self.at(26.8), heardTo: Self.at(26.8)))
        let restLines = try #require(try rests[0]?.1.get()).flatMap(\.segments)
        #expect(restLines.map(\.text) == [" Sì, partiamo dalla snapshot."])
        #expect(kit.asked.withLock { $0 }.count == 3)
    }

    @Test("the talk a greedy sign-off stood in for is decoded and the sign-off goes; one stretched over silence isn't decoded for its words")
    func stretchedSignOffsGiveWayToTheirTalk() async throws {
        let kit = try await Self.scriptedKit()
        let before = WhisperChunks.Piece(start: 0, end: Self.at(16.5), heardTo: Self.at(16.5))
        let stood = WhisperChunks.Piece(start: Self.at(16.5), end: Self.at(45.4), heardTo: Self.at(45.4))
        let silent = WhisperChunks.Piece(start: Self.at(45.4), end: Self.at(68.0), heardTo: Self.at(68.0))
        let pieces = [before, stood, silent]
        let samples = Self.voice(45.4) + Self.pause(22.6, level: 0)
        let spoken = before.heardTo - before.start, signed = stood.heardTo - stood.start, rest = signed - Self.at(3)
        let quiet = silent.heardTo - silent.start
        kit.script.withLock {
            $0[ScriptedKit.key(spoken, words: false)] = [
                TranscriptionSegment(start: 0, end: 15, text: " So best of luck to all of you, and thanks again for coming in today.", temperature: 0),
            ]
            $0[ScriptedKit.key(signed, words: false)] = [TranscriptionSegment(start: 0, end: 28.9, text: " Thank you.", temperature: 0)]
            $0[ScriptedKit.key(rest, words: false)] = [
                TranscriptionSegment(start: 0.6, end: 7, text: " If you join the meeting, I share my screen.", temperature: 0),
                TranscriptionSegment(start: 7, end: 25.9, text: " Thank you.", temperature: 0),
            ]
            $0[ScriptedKit.key(quiet, words: false)] = [TranscriptionSegment(start: 0, end: 22.6, text: " Thank you.", temperature: 0)]
        }
        let options = DecodingOptions(temperature: 0, chunkingStrategy: .vad)
        let outcomes = await WhisperChunks.transcribe(samples, options: options, kit: kit, pieces: pieces)
        let lines = outcomes.flatMap(\.segments)

        #expect(lines.map(\.text) == [
            " So best of luck to all of you, and thanks again for coming in today.", " Thank you.", " If you join the meeting, I share my screen.", " Thank you.", " Thank you.",
        ])
        #expect(lines.map(\.start) == [0, 16.5, 20.1, 26.5, 45.4])
        #expect(lines.map(\.end) == [15, 16.5, 26.5, 26.5, 68.0], "a sign-off over silence after its first seconds keeps its stretch")
        #expect(!kit.asked.withLock { $0 }.contains { $0.hasSuffix("w") }, "no sign-off here is decoded for its words")
    }

    @Test("a sign-off stretched over a pause after a word or two of voice is decoded for its words, as any other")
    func stretchedSignOffOverVoiceThenSilence() async throws {
        let kit = try await Self.scriptedKit()
        let piece = WhisperChunks.Piece(start: 0, end: Self.at(22.6), heardTo: Self.at(22.6))
        let samples = Self.voice(2) + Self.pause(20.6, level: 0)
        kit.script.withLock {
            $0[ScriptedKit.key(piece.heardTo, words: false)] = [TranscriptionSegment(start: 0, end: 22.6, text: " Thank you.", temperature: 0)]
            $0[ScriptedKit.key(piece.heardTo, words: true)] = [TranscriptionSegment(start: 0.4, end: 1.0, text: " Thank you.", temperature: 0)]
        }
        let options = DecodingOptions(temperature: 0, chunkingStrategy: .vad)
        let lines = await WhisperChunks.transcribe(samples, options: options, kit: kit, pieces: [piece]).flatMap(\.segments)

        #expect(lines.map(\.end) == [22.6], "placed, it keeps its stretch for the cleanup to cut")
        #expect(kit.asked.withLock { $0 } == [ScriptedKit.key(piece.heardTo, words: false), ScriptedKit.key(piece.heardTo, words: true)])
    }

    @Test("only a greedy window that wrote a sign-off is decoded again with word timings, from where that window starts")
    func signOffWindowsAreDecodedAgain() async throws {
        let kit = try await Self.scriptedKit()
        let opening = WhisperChunks.Piece(start: 0, end: Self.at(26.8), heardTo: Self.at(26.8))
        let signing = WhisperChunks.Piece(start: Self.at(26.8), end: Self.at(36.8), heardTo: Self.at(36.8))
        let plain = WhisperChunks.Piece(start: Self.at(36.8), end: Self.at(46.6), heardTo: Self.at(46.6))
        let pieces = [opening, signing, plain]
        let samples = Self.voice(46.6)
        let opened = opening.heardTo - opening.start, signed = signing.heardTo - signing.start
        let spoken = plain.heardTo - plain.start, second = spoken - Self.at(5)
        kit.script.withLock {
            $0[ScriptedKit.key(opened, words: false)] = [
                TranscriptionSegment(start: 0, end: 3, text: " Grazie a tutti.", temperature: 0.6),
            ]
            $0[ScriptedKit.key(signed, words: false)] = [
                TranscriptionSegment(start: 0, end: 1, text: " Esatto.", temperature: 0),
                TranscriptionSegment(start: 1, end: 4, text: " Grazie.", temperature: 0),
                TranscriptionSegment(start: 4, end: 8.6, text: " Imposiamo articoli.", temperature: 0),
            ]
            $0[ScriptedKit.key(signed, words: true)] = [
                TranscriptionSegment(start: 0.4, end: 0.9, text: " Esatto.", temperature: 0),
                TranscriptionSegment(start: 3.6, end: 4.6, text: " Imposiamo articoli.", temperature: 0),
            ]
            $0[ScriptedKit.key(spoken, words: false)] = [
                TranscriptionSegment(start: 0, end: 5, text: " No, questo qua.", temperature: 0),
                TranscriptionSegment(seek: Self.at(5), start: 6, end: 8, text: " Thank you.", temperature: 0),
            ]
            $0[ScriptedKit.key(second, words: true)] = [
                TranscriptionSegment(start: 1.2, end: 1.6, text: " Thank you.", temperature: 0),
            ]
        }
        let options = DecodingOptions(temperature: 0, chunkingStrategy: .vad)
        let results = await WhisperChunks.decode(pieces, of: samples, options: options, kit: kit)
        await WhisperChunks.placeSignOffs(of: pieces, results: results, in: samples, options: options, kit: kit)

        #expect(try results[0].get().flatMap(\.segments).map(\.end) == [3])
        let placed = try results[1].get().flatMap(\.segments)
        #expect(placed.map(\.start) == [0, 1, 4])
        #expect(placed.map(\.end) == [1, 1, 8.6])
        let later = try results[2].get().flatMap(\.segments)
        #expect(later.map(\.start) == [0, 6])
        #expect(later.map(\.end) == [5, 8])
        let asked = kit.asked.withLock { $0 }
        #expect(Set(asked.filter { $0.hasSuffix("w") }) == [ScriptedKit.key(signed, words: true), ScriptedKit.key(second, words: true)])
    }
}

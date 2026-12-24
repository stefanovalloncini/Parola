import Accelerate
import AVFoundation
import Foundation

/// The stereo take a meeting's two sides are told apart in, and the label your side takes.
public struct SpeakerSides: Sendable, Codable {
    public var stereo: URL
    public var meLabel: String

    public init(stereo: URL, meLabel: String) {
        self.stereo = stereo
        self.meLabel = meLabel
    }
}

/// Tells a meeting's segments apart by side: one where your microphone (the right channel) is clearly louder than the Mac's
/// audio (the left) is yours and takes `meLabel`; where the mic also hears the Mac side through the speakers, one where most
/// of what it holds is well over that echo is. A speaker who is you through most of what they say is you in the rest too, as where the
/// call talks over you. A segment both sides speak in is cut where one takes over from the other. Every other segment keeps the speaker
/// it had.
public enum SpeakerSideAttribution {
    /// How much louder your side has to be, in decibels.
    public static let dominance: Double = 6
    /// The level your side must reach, in dBFS, so room noise under a silent stretch never counts as you.
    public static let floor: Double = -45

    /// The side rule over mean-square series on the same windows, with no echo: the mic reaches the floor and beats the Mac
    /// side by the margin.
    static func micDominates(mic: ArraySlice<Double>, mac: ArraySlice<Double>) -> Bool {
        dominates(mic, over: mac, by: dominance)
    }

    /// The same rule between any two tracks: `own` reaches the floor and beats `other` by `margin` decibels.
    static func dominates(_ own: ArraySlice<Double>, over other: ArraySlice<Double>, by margin: Double) -> Bool {
        guard !own.isEmpty, !other.isEmpty else { return false }
        let level = decibels(mean(own))
        return level >= floor && level - decibels(mean(other)) >= margin
    }

    /// How much of what a speaker says has to be yours, in time, for all of it to be.
    static let yourShare = 0.7

    static func mean(_ meanSquares: ArraySlice<Double>) -> Double {
        meanSquares.isEmpty ? 0 : meanSquares.reduce(0, +) / Double(meanSquares.count)
    }

    static func decibels(_ meanSquare: Double) -> Double {
        10 * log10(max(meanSquare, 1e-12))
    }

    public static func label(segments: [TranscriptSegment], stereo: URL, meLabel: String) throws -> [TranscriptSegment] {
        guard !segments.isEmpty, let sides = try SideLevels(reading: stereo) else { return segments }
        var nextID = (segments.map(\.id).max() ?? -1) + 1
        let judged = segments.flatMap { sides.cut($0, nextID: &nextID) }
        let segments = judged.map(\.segment), isYours = judged.map(\.isYours)
        let yourVoices = speakersMostlyYours(segments, isYours: isYours)
        return zip(segments, isYours).map { segment, isYours in
            guard isYours || segment.speaker.map(yourVoices.contains) == true else { return segment }
            var labelled = segment
            labelled.speaker = meLabel
            labelled.words = segment.words?.map { word in
                var relabelled = word
                if relabelled.speaker != nil { relabelled.speaker = meLabel }
                return relabelled
            }
            return labelled
        }
    }

    static func speakersMostlyYours(_ segments: [TranscriptSegment], isYours: [Bool]) -> Set<String> {
        var seconds: [String: (yours: Double, all: Double)] = [:]
        for (segment, isYours) in zip(segments, isYours) {
            guard let speaker = segment.speaker else { continue }
            seconds[speaker, default: (0, 0)].all += segment.duration
            if isYours { seconds[speaker, default: (0, 0)].yours += segment.duration }
        }
        return Set(seconds.filter { $0.value.yours > 0 && $0.value.yours >= yourShare * $0.value.all }.keys)
    }
}

/// Each track's mean square level, a twentieth of a second at a time, all on the same windows.
struct TrackLevels {
    static let window: Double = 0.05

    let tracks: [[Double]]

    init(tracks: [[Double]]) {
        self.tracks = tracks
    }

    /// One track per channel of the file.
    init(reading file: AVAudioFile) throws {
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        var builder = Builder(sampleRate: format.sampleRate, tracks: channels)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(builder.windowFrames * 64)) else {
            throw ParolaError.audioLoadFailed(file.url, underlying: "could not build a read buffer")
        }
        while file.framePosition < file.length {
            buffer.frameLength = 0
            try file.read(into: buffer, frameCount: buffer.frameCapacity)
            let frames = Int(buffer.frameLength)
            guard frames > 0, let data = buffer.floatChannelData else { break }
            builder.add((0..<channels).map { UnsafeBufferPointer(start: data[$0], count: frames) })
        }
        self = builder.levels
    }

    static func windowFrames(at sampleRate: Double) -> Int {
        max(1, Int(sampleRate * window))
    }

    /// The windows under a span of the recording, cut to where every track's levels end.
    func windows(from start: TimeInterval, to end: TimeInterval) -> Range<Int> {
        let count = tracks.map(\.count).min() ?? 0
        let first = min(count, max(0, Int(start / Self.window)))
        let last = min(count, Int((end / Self.window).rounded(.up)))
        return first..<max(first, last)
    }

    /// Takes every track a chunk at a time, with window edges on the clock so a rate that splits 50 ms unevenly never drifts.
    struct Builder {
        let windowFrames: Int
        private let sampleRate: Double
        private var series: [[Double]]
        private var sums: [Double]
        private var filled = 0
        private var length: Int

        init(sampleRate: Double, tracks: Int) {
            windowFrames = TrackLevels.windowFrames(at: sampleRate)
            self.sampleRate = sampleRate
            series = Array(repeating: [], count: tracks)
            sums = Array(repeating: 0, count: tracks)
            length = 0
            length = max(1, edge(1) - edge(0))
        }

        private func edge(_ window: Int) -> Int {
            Int((Double(window) * TrackLevels.window * sampleRate).rounded())
        }

        /// Every track's next frames, as many on each, in the order the tracks were counted.
        mutating func add(_ frames: [UnsafeBufferPointer<Float>]) {
            let bases = frames.compactMap(\.baseAddress)
            guard bases.count == series.count, !bases.isEmpty else { return }
            let count = frames.map(\.count).min() ?? 0
            var position = 0
            while position < count {
                let taken = min(length - filled, count - position)
                for track in bases.indices {
                    var squares: Float = 0
                    vDSP_svesq(bases[track] + position, 1, &squares, vDSP_Length(taken))
                    sums[track] += Double(squares)
                }
                filled += taken
                position += taken
                guard filled == length else { continue }
                for track in series.indices {
                    series[track].append(sums[track] / Double(length))
                    sums[track] = 0
                }
                filled = 0
                let next = series.first?.count ?? 0
                length = max(1, edge(next + 1) - edge(next))
            }
        }

        /// What came in, a last short window included.
        var levels: TrackLevels {
            guard filled > 0 else { return TrackLevels(tracks: series) }
            return TrackLevels(tracks: series.indices.map { series[$0] + [sums[$0] / Double(filled)] })
        }
    }
}

/// A meeting's two sides as two tracks of levels: the Mac's audio, then your microphone.
struct SideLevels {
    static let window = TrackLevels.window
    /// How many windows around a span its echo is estimated from: half a minute, long enough to hold plenty of the Mac side
    /// and short enough to follow the speaker volume, or a louder voice on the call, when it changes.
    static let echoContext = 600

    let mac: [Double]
    let mic: [Double]

    init(mac: [Double], mic: [Double]) {
        self.mac = mac
        self.mic = mic
    }

    /// Nil for a file with one channel, which has no sides to compare.
    init?(reading url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat.channelCount >= 2 else { return nil }
        let levels = try TrackLevels(reading: file)
        self.init(mac: levels.tracks[0], mic: levels.tracks[1])
    }

    static func windowFrames(at sampleRate: Double) -> Int {
        TrackLevels.windowFrames(at: sampleRate)
    }

    /// Takes both sides a chunk at a time, as a file read or a fold hands them over.
    struct Builder {
        private var sides: TrackLevels.Builder

        init(sampleRate: Double) {
            sides = TrackLevels.Builder(sampleRate: sampleRate, tracks: 2)
        }

        /// Both sides' next frames, as many on each.
        mutating func add(mac macFrames: UnsafeBufferPointer<Float>, mic micFrames: UnsafeBufferPointer<Float>) {
            sides.add([macFrames, micFrames])
        }

        /// What came in, a last short window included.
        var levels: SideLevels {
            let levels = sides.levels
            return SideLevels(mac: levels.tracks[0], mic: levels.tracks[1])
        }
    }

    /// The side rule for the windows under a span of the take, with the echo estimated over the half minute around it.
    func micDominates(from start: TimeInterval, to end: TimeInterval) -> Bool {
        let first = max(0, Int(start / Self.window))
        let last = min(mac.count, Int((end / Self.window).rounded(.up)))
        guard last > first else { return false }
        return micDominates(first..<last, echoFrom: echoContext(around: first..<last))
    }

    /// A segment in the parts each side says, by the side rule; whole when the rule gives every part to the same side. The windows only
    /// propose where to cut.
    func cut(_ segment: TranscriptSegment, nextID: inout Int) -> [(segment: TranscriptSegment, isYours: Bool)] {
        let heard = voices(from: segment.start, to: segment.end)
        let line = CuttableLine(segment, near: heard)
        let sides = SpeakerNaming.voices(of: line.units, among: heard)
        let runs = sides.indices.filter { $0 == 0 || sides[$0] != sides[$0 - 1] }
        guard runs.count > 1 else { return [(segment, micDominates(from: segment.start, to: segment.end))] }
        var isYours = Array(repeating: false, count: sides.count)
        for (from, to) in zip(runs, runs.dropFirst() + [sides.count]) {
            let yours = micDominates(from: line.units[from].start, to: line.units[to - 1].end)
            for unit in from..<to { isYours[unit] = yours }
        }
        guard Set(isYours).count > 1 else { return [(segment, micDominates(from: segment.start, to: segment.end))] }
        let parts = line.parts(labels: isYours.map { $0 ? "yours" : nil }, nextID: &nextID)
        return parts.map { part in
            var kept = part
            kept.speaker = segment.speaker
            kept.words = part.words?.map { word in
                var word = word
                word.speaker = segment.speaker
                return word
            }
            return (kept, part.speaker != nil)
        }
    }

    /// The windows of a stretch in which one side stands out: the Mac's as voice 0, yours as voice 1.
    private func voices(from start: TimeInterval, to end: TimeInterval) -> HeardVoices {
        let first = max(0, Int(start / Self.window))
        let last = min(min(mac.count, mic.count), Int((end / Self.window).rounded(.up)))
        guard last > first else { return HeardVoices(numbers: [0, 1], spans: []) }
        let context = echoContext(around: first..<last)
        let echo = SpeakerEcho(mac: mac[context.clamped(to: mac.indices)], mic: mic[context.clamped(to: mic.indices)])
        let floor = pow(10, SpeakerSideAttribution.floor / 10), margin = pow(10, SpeakerSideAttribution.dominance / 10)
        var spans: [(start: Double, end: Double, voice: Int)] = []
        for window in first..<last {
            let isYours = mic[window] >= floor && echo.holdsYou(window, mic: mic, mac: mac)
            let isTheirs = !isYours && mac[window] >= floor && (echo != .none || mac[window] >= margin * mic[window])
            guard isYours || isTheirs else { continue }
            let voice = isYours ? 1 : 0, start = Double(window) * Self.window
            if let open = spans.last, open.voice == voice, open.end >= start - Self.window / 2 {
                spans[spans.count - 1].end = start + Self.window
            } else {
                spans.append((start, start + Self.window, voice))
            }
        }
        return HeardVoices(numbers: [0, 1], spans: spans)
    }

    private func echoContext(around span: Range<Int>) -> Range<Int> {
        let lower = max(0, min((span.lowerBound + span.upperBound - Self.echoContext) / 2, mac.count - Self.echoContext))
        return lower..<(lower + Self.echoContext)
    }

    /// The side rule for a span of windows, with the echo estimated over `context`; each side's levels end where its audio does.
    func micDominates(_ span: Range<Int>, echoFrom context: Range<Int>) -> Bool {
        let echo = SpeakerEcho(mac: mac[context.clamped(to: mac.indices)], mic: mic[context.clamped(to: mic.indices)])
        guard echo != .none else {
            return SpeakerSideAttribution.micDominates(mic: mic[span.clamped(to: mic.indices)], mac: mac[span.clamped(to: mac.indices)])
        }
        return echo.holdsYou(span.clamped(to: mic.indices), mic: mic, mac: mac)
    }
}

/// How the Mac side comes back into your mic through the speakers: its level times `gain`, `lag` windows later. A gain of
/// zero is a mic that doesn't follow the Mac side, as with headphones, and leaves the sides compared as recorded.
struct SpeakerEcho: Equatable {
    static let none = SpeakerEcho(gain: 0, lag: 0)
    /// The lags searched, in 50 ms windows: up to 300 ms of output latency and speaker-to-mic path, and the sides' alignment either way.
    static let lags = -2...6
    /// Mac-side windows below this level, in dBFS, are too quiet to show an echo over room noise.
    static let audible: Double = -40
    /// How many audible Mac-side windows an estimate needs.
    static let minimumWindows = 20
    /// How closely the mic's level has to follow the Mac side's before what it hears counts as an echo.
    static let minimumCorrelation = 0.3
    /// How much the Mac side's level has to move, as a standard deviation in decibels, for the mic following it to mean
    /// anything: a call's speech swings by six or more, a steady tone by a fraction of one.
    static let minimumSwing: Double = 3
    /// How far over the echo of the loudest Mac-side window it could come from, in decibels, a mic window has to be to hold
    /// you. Over two Teams takes through speakers one echo window in a hundred ran 6 to 8 dB over, and lines of nothing but
    /// echo came out 11 to 18 dB over the call on average, carried by their loudest windows.
    static let ownMargin: Double = 10
    /// The share of a segment's mic energy that has to lie in windows holding you: an echo line's reached a third on those takes.
    static let ownShare = 0.5

    let gain: Double
    let lag: Int

    init(gain: Double, lag: Int) {
        self.gain = gain
        self.lag = lag
    }

    /// The echo between two mean-square series on the same windows: the lag where the mic's level follows the Mac side's
    /// closest, and the median gap between them there.
    init(mac: ArraySlice<Double>, mic: ArraySlice<Double>) {
        let indices = max(mac.startIndex, mic.startIndex)..<min(mac.endIndex, mic.endIndex)
        let macLevels = indices.map { SpeakerSideAttribution.decibels(mac[$0]) }
        let micLevels = indices.map { max(SpeakerSideAttribution.decibels(mic[$0]), -90) }
        func pairs(at lag: Int) -> [(mac: Double, mic: Double)] {
            let lower = max(0, lag)
            let upper = min(micLevels.count, micLevels.count + lag)
            guard upper > lower else { return [] }
            return (lower..<upper).compactMap { index in
                macLevels[index - lag] >= Self.audible ? (macLevels[index - lag], micLevels[index]) : nil
            }
        }
        let best = Self.lags.map { (lag: $0, correlation: Self.correlation(pairs(at: $0))) }.max { $0.correlation < $1.correlation }
        guard let best, best.correlation >= Self.minimumCorrelation else {
            self = .none
            return
        }
        let gaps = pairs(at: best.lag).map { $0.mic - $0.mac }.sorted()
        self.init(gain: pow(10, gaps[gaps.count / 2] / 10), lag: best.lag)
    }

    /// The side rule where the mic echoes the Mac side: the windows of `span` that beat the echo of their loudest source by
    /// `ownMargin`, and the Mac side itself by `SpeakerSideAttribution.dominance`, hold `ownShare` of the mic's energy and
    /// reach the floor over the span. A window with no Mac side to echo is yours whenever it holds anything. A span whose
    /// mic as a whole beats the echo its own Mac side predicts by the same margins is yours too, as when you talk over the
    /// call: on the lecture its echo lines came out at most 8.4 dB over theirs.
    func holdsYou(_ span: Range<Int>, mic: [Double], mac: [Double]) -> Bool {
        guard !span.isEmpty else { return false }
        let count = Double(span.count)
        var own = 0.0
        var heard = 0.0
        var echoed = 0.0
        for window in span {
            heard += mic[window]
            if holdsYou(window, mic: mic, mac: mac) { own += mic[window] }
            if mac.indices.contains(window - lag) { echoed += mac[window - lag] }
        }
        let floor = SpeakerSideAttribution.floor
        if heard >= margin * echoed, SpeakerSideAttribution.decibels(heard / count) >= floor { return true }
        return own >= Self.ownShare * heard && SpeakerSideAttribution.decibels(own / count) >= floor
    }

    /// Whether one window of the mic is you, over the echo and over the Mac side itself.
    func holdsYou(_ window: Int, mic: [Double], mac: [Double]) -> Bool {
        self == .none
            ? mic[window] >= margin * mac[window]
            : mic[window] >= margin * loudestSource(of: window, in: mac)
    }

    private var margin: Double {
        max(pow(10, Self.ownMargin / 10) * gain, pow(10, SpeakerSideAttribution.dominance / 10))
    }

    /// The loudest of the Mac-side windows a lag before `window` and on either side of it, as the lag falls between windows.
    func loudestSource(of window: Int, in mac: [Double]) -> Double {
        var loudest = 0.0
        for index in (window - lag - 1)...(window - lag + 1) where mac.indices.contains(index) { loudest = max(loudest, mac[index]) }
        return loudest
    }

    private static func correlation(_ pairs: [(mac: Double, mic: Double)]) -> Double {
        guard pairs.count >= minimumWindows else { return -1 }
        let count = Double(pairs.count)
        let macMean = pairs.reduce(0) { $0 + $1.mac } / count
        let micMean = pairs.reduce(0) { $0 + $1.mic } / count
        var shared = 0.0
        var macSpread = 0.0
        var micSpread = 0.0
        for pair in pairs {
            shared += (pair.mac - macMean) * (pair.mic - micMean)
            macSpread += (pair.mac - macMean) * (pair.mac - macMean)
            micSpread += (pair.mic - micMean) * (pair.mic - micMean)
        }
        guard (macSpread / count).squareRoot() >= minimumSwing, micSpread > 0 else { return -1 }
        return shared / (macSpread * micSpread).squareRoot()
    }
}

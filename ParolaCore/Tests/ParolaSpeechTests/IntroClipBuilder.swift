import AVFAudio
import Foundation
import Testing
import ParolaCore
@testable import ParolaSpeech

/// Dev-only: `scripts/build-intro-clip.sh` sets the variables, and this renders takes of one introduction demo clip into a temporary store.
@Suite(
    "Intro clip builder",
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["PAROLA_BUILD_INTRO_CLIP"] != nil)
)
struct IntroClipBuilder {
    struct Take: Codable, Equatable {
        var file: String
        var seconds: Double
        var speechLevelDB: Double
        var peak: Double
    }

    static let leadSeconds = 0.05
    static let tailSeconds = 0.25
    static let fadeSeconds = 0.01
    static let trimGateDB = -45.0
    static let targetLevelDB = -16.0
    static let peakCeiling: Float = 0.891

    @Test("renders the takes of one intro clip")
    func build() async throws {
        let environment = ProcessInfo.processInfo.environment
        let voice = try #require(environment["PAROLA_INTRO_CLIP_VOICE"].flatMap { VoiceID(rawValue: $0) }, "PAROLA_INTRO_CLIP_VOICE is not a voice id")
        let language = try #require(environment["PAROLA_INTRO_CLIP_LANGUAGE"], "PAROLA_INTRO_CLIP_LANGUAGE is not set")
        let text = try #require(environment["PAROLA_INTRO_CLIP_TEXT"], "PAROLA_INTRO_CLIP_TEXT is not set")
        let takeCount = try #require(Int(environment["PAROLA_INTRO_CLIP_TAKES"] ?? "4").flatMap { $0 > 0 ? $0 : nil }, "PAROLA_INTRO_CLIP_TAKES is not a positive number")
        let output = URL(fileURLWithPath: try #require(environment["PAROLA_INTRO_CLIP_OUT"], "PAROLA_INTRO_CLIP_OUT is not set"), isDirectory: true)
        let reusedRoot = environment["PAROLA_INTRO_CLIP_VOICES_ROOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }

        let pack = try #require(VoiceCatalog.pack(for: voice), "\(voice.rawValue) belongs to no known pack")
        let offered = pack.voicesByLanguage[SpokenLanguage.baseCode(language)] ?? []
        try #require(pack.engine == .pocket && offered.contains { $0.id == voice }, "\(voice.rawValue) is not a Pocket voice for \(language)")

        let scratch = try ScratchVoiceStore(reusing: reusedRoot, prefix: "intro-clip")
        defer { scratch.close() }
        if !scratch.store.isInstalled(pack) { try await scratch.store.download(pack) }
        let renderer = try #require(scratch.renderer(for: pack))
        let pieces = RenderText.pieces(of: text, language: language, capabilities: renderer.capabilities)
        try #require(pieces.count == 1, "the text splits into \(pieces.count) pieces; an intro clip is one")

        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var takes: [Take] = []
        for number in 1...takeCount {
            var raw: [Float] = []
            var sampleRate = 0.0
            for try await chunk in try await renderer.render(text: pieces[0], unitID: 0, voice: voice, language: language) {
                raw += chunk.samples
                sampleRate = chunk.sampleRate
            }
            try #require(sampleRate > 0 && !raw.isEmpty, "take \(number) rendered no audio")
            let finished = try #require(Self.leveled(Self.trimmed(raw, sampleRate: sampleRate), sampleRate: sampleRate), "take \(number) is silent")
            let file = "take-\(number).wav"
            try Self.writeWAV(finished, sampleRate: sampleRate, to: output.appendingPathComponent(file))
            let take = Take(
                file: file,
                seconds: Double(finished.count) / sampleRate,
                speechLevelDB: SpeechMeasure(finished, sampleRate: sampleRate).levelDB ?? 0,
                peak: Double(finished.map(abs).max() ?? 0)
            )
            takes.append(take)
            print(String(format: "take %d: %.2f s, level %.1f dBFS, peak %.3f", number, take.seconds, take.speechLevelDB, take.peak))
        }
        await renderer.cancel()
        await scratch.host.evict(pack.id)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(takes).write(to: output.appendingPathComponent("takes.json"))
    }

    /// Keeps `leadSeconds` before the first and `tailSeconds` after the last 10 ms block above the trim gate, with a fade at each cut.
    static func trimmed(_ samples: [Float], sampleRate: Double) -> [Float] {
        let block = max(1, Int(sampleRate * SpeechMeasure.blockSeconds))
        let gatePower = pow(10, trimGateDB / 10)
        var first: Int?
        var last: Int?
        var start = 0
        while start < samples.count {
            let end = min(start + block, samples.count)
            var sum = 0.0
            for index in start..<end { sum += Double(samples[index]) * Double(samples[index]) }
            if sum / Double(end - start) > gatePower {
                first = first ?? start
                last = end
            }
            start = end
        }
        guard let first, let last else { return [] }
        var cut = Array(samples[max(0, first - Int(leadSeconds * sampleRate))..<min(samples.count, last + Int(tailSeconds * sampleRate))])
        let fade = min(Int(fadeSeconds * sampleRate), cut.count / 2)
        for index in 0..<fade {
            let gain = Float(index) / Float(fade)
            cut[index] *= gain
            cut[cut.count - 1 - index] *= gain
        }
        return cut
    }

    /// Scales to `targetLevelDB` speech level, less if that would push the sample peak past `peakCeiling`.
    static func leveled(_ samples: [Float], sampleRate: Double) -> [Float]? {
        let peak = samples.map(abs).max() ?? 0
        guard peak > 0, let level = SpeechMeasure(samples, sampleRate: sampleRate).levelDB else { return nil }
        let gain = Float(min(pow(10, (targetLevelDB - level) / 20), Double(peakCeiling / peak)))
        return samples.map { $0 * gain }
    }

    private static func writeWAV(_ samples: [Float], sampleRate: Double, to url: URL) throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try file.write(from: buffer)
    }
}

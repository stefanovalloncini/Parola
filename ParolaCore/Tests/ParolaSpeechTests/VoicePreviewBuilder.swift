import AVFAudio
import Foundation
import Testing
import ParolaCore
import ParolaTestSupport
@testable import ParolaSpeech

/// Dev-only: `scripts/build-voice-previews.sh` sets the environment variables. It downloads Supertonic into a
/// temporary store, renders every preview clip into `PAROLA_VOICE_PREVIEWS_OUT` and deletes the store.
@Suite(
    "Voice preview builder",
    .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["PAROLA_BUILD_VOICE_PREVIEWS"] != nil)
)
struct VoicePreviewBuilder {
    private static let clipRate = 22_050.0
    static let reportURL = FileManager.default.temporaryDirectory.appendingPathComponent("voice-previews-report.txt")

    @Test("renders the bundled preview clips")
    func build() async throws {
        let environment = ProcessInfo.processInfo.environment
        let output = URL(fileURLWithPath: try #require(environment["PAROLA_VOICE_PREVIEWS_OUT"]), isDirectory: true)
        let pack = try #require(VoiceCatalog.pack(id: VoiceCatalog.supertonicPackID))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-previews-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let defaults = temporaryDefaults("parola-voice-previews-")
        let modelStore = ModelStore(
            modelsDirectory: directory, defaults: defaults, managedConfiguration: ManagedConfiguration(storage: defaults)
        )
        let host = SpeechEngineHost(watchesMemoryPressure: false)
        let store = VoiceStore(modelStore: modelStore, isLicenceAcknowledged: { _ in true }, evict: { await host.evict($0) })
        try await store.download(pack)
        let renderer = SupertonicRenderer(
            host: host,
            voicesFolder: store.root.appendingPathComponent("FluidInference", isDirectory: true)
        ) { store.isInstalled(pack) }

        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var report: [String] = []
        for name in VoicePreviews.clipNames(for: pack) {
            let (voice, language) = try Self.parse(name)
            let id = try #require(VoiceID.neural(pack: pack.id, voice: voice))
            let sentence = try #require(VoicePreviews.sentences[language])
            var samples: [Float] = []
            for try await chunk in try await renderer.render(text: sentence, unitID: 0, voice: id, language: language) {
                samples += chunk.samples
            }
            let gain = Float(pow(10, pack.gainDB / 20))
            let leveled = samples.map { $0 * gain }
            let target = output.appendingPathComponent(name)
            try Self.writeClip(leveled, sampleRate: LiveSupertonicBackend.sampleRate, to: target)
            let measure = SpeechMeasure(leveled, sampleRate: LiveSupertonicBackend.sampleRate)
            let peak = leveled.map(abs).max() ?? 0
            let size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int) ?? 0
            report.append(String(
                format: "%@ %.2fs level %.1f dBFS peak %.2f %d bytes", name,
                Double(leveled.count) / LiveSupertonicBackend.sampleRate, measure.levelDB ?? 0, peak, size
            ))
        }
        await renderer.cancel()
        await host.evict(pack.id)
        try report.joined(separator: "\n").write(to: Self.reportURL, atomically: true, encoding: .utf8)
    }

    private static func parse(_ name: String) throws -> (voice: String, language: String) {
        let parts = (name as NSString).deletingPathExtension.split(separator: "-")
        guard parts.count == 3 else { throw CocoaError(.fileReadCorruptFile) }
        return (String(parts[1]), String(parts[2]))
    }

    private static func writeClip(_ samples: [Float], sampleRate: Double, to url: URL) throws {
        let source = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false))
        let clip = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: clipRate, channels: 1, interleaved: false))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)))
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }

        let capacity = AVAudioFrameCount(Double(samples.count) * clipRate / sampleRate) + 1_024
        let resampled = try #require(AVAudioPCMBuffer(pcmFormat: clip, frameCapacity: capacity))
        let converter = try #require(AVAudioConverter(from: source, to: clip))
        nonisolated(unsafe) var supplied = false
        var failure: NSError?
        converter.convert(to: resampled, error: &failure) { _, status in
            if supplied {
                status.pointee = .endOfStream
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        if let failure { throw failure }

        try? FileManager.default.removeItem(at: url)
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: clipRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 48_000,
            ],
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try file.write(from: resampled)
    }
}

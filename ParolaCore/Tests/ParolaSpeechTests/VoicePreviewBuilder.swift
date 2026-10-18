import AVFAudio
import Foundation
import Testing
import ParolaCore
import ParolaTestSupport
@testable import ParolaSpeech

/// Dev-only: `scripts/build-voice-previews.sh` sets the variables, and this renders the clips into a temporary store.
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
        let wanted = environment["PAROLA_VOICE_PREVIEWS_PACKS"].map { Set($0.split(separator: ",").map(String.init)) }
        let packs = VoiceCatalog.readablePacks.filter { wanted?.contains($0.id) ?? true }
        let reusedRoot = environment["PAROLA_VOICE_PREVIEWS_ROOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let directory = reusedRoot ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-previews-\(UUID().uuidString)", isDirectory: true)
        defer { if reusedRoot == nil { try? FileManager.default.removeItem(at: directory) } }

        let defaults = temporaryDefaults("parola-voice-previews-")
        let modelStore = ModelStore(
            modelsDirectory: directory, defaults: defaults, managedConfiguration: ManagedConfiguration(storage: defaults)
        )
        let host = SpeechEngineHost(watchesMemoryPressure: false)
        let store = VoiceStore(modelStore: modelStore, isLicenceAcknowledged: { _ in true }, evict: { await host.evict($0) })
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var report: [String] = []
        for pack in packs {
            if !store.isInstalled(pack) { try await store.download(pack) }
            let renderer = try #require(Self.renderer(for: pack, host: host, store: store))
            for name in VoicePreviews.clipNames(for: pack) {
                let (voice, language) = try Self.parse(name)
                let id = try #require(VoiceID.neural(pack: pack.id, voice: voice))
                let sentence = try #require(VoicePreviews.sentences[language])
                var samples: [Float] = []
                var sampleRate = 0.0
                for try await chunk in try await renderer.render(text: sentence, unitID: 0, voice: id, language: language) {
                    samples += chunk.samples
                    sampleRate = chunk.sampleRate
                }
                let gain = Float(pow(10, pack.gainDB / 20))
                let leveled = samples.map { $0 * gain }
                let target = output.appendingPathComponent(name)
                try Self.writeClip(leveled, sampleRate: sampleRate, to: target)
                let measure = SpeechMeasure(leveled, sampleRate: sampleRate)
                let peak = leveled.map(abs).max() ?? 0
                let size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int) ?? 0
                report.append(String(
                    format: "%@ %.2fs level %.1f dBFS peak %.2f %d bytes", name,
                    Double(leveled.count) / sampleRate, measure.levelDB ?? 0, peak, size
                ))
            }
            await renderer.cancel()
            await host.evict(pack.id)
        }
        try report.joined(separator: "\n").write(to: Self.reportURL, atomically: true, encoding: .utf8)
    }

    private static func renderer(for pack: VoicePack, host: SpeechEngineHost, store: VoiceStore) -> (any SpeechRenderer)? {
        let folder = store.root.appendingPathComponent("FluidInference", isDirectory: true)
        switch pack.engine {
        case .supertonic: return SupertonicRenderer(host: host, voicesFolder: folder) { store.isInstalled(pack) }
        case .pocket: return PocketRenderer(pack: pack, host: host, voicesFolder: folder) { store.isInstalled(pack) }
        case .apple, .qwen: return nil
        }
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

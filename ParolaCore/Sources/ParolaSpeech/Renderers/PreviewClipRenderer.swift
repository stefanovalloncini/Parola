import AVFAudio
import Foundation
import ParolaCore

/// "Renders" a bundled preview clip, so a card plays it through the same session and output as a live voice.
public final class PreviewClipRenderer: SpeechRenderer {
    public struct Failure: Error, Hashable {
        public let url: URL
    }

    private static let chunkFrames: AVAudioFrameCount = 22_050

    public let engine: SpeechEngineKind
    public let capabilities = SpeechRendererCapabilities(
        languages: [], expandsNumbers: true, usesNeuralEngine: false, nominalRTF: 0, maxUnitChars: 400
    )

    private let url: URL

    public init(url: URL, engine: SpeechEngineKind) {
        self.url = url
        self.engine = engine
    }

    public func render(
        text: String,
        unitID: Int,
        voice: VoiceID,
        language: String
    ) async throws -> AsyncThrowingStream<PCMChunk, any Error> {
        let url = url
        return AsyncThrowingStream { continuation in
            do {
                let file = try AVAudioFile(forReading: url)
                let format = file.processingFormat
                while file.framePosition < file.length {
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.chunkFrames) else {
                        throw Failure(url: url)
                    }
                    try file.read(into: buffer, frameCount: Self.chunkFrames)
                    guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { break }
                    let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
                    continuation.yield(PCMChunk(unitID: unitID, samples: samples, sampleRate: format.sampleRate))
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }

    public func cancel() async {}

    public func prewarm(voice: VoiceID, language: String) async throws {}
}

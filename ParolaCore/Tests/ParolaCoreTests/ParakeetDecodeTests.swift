import AVFoundation
import FluidAudio
import Foundation
import Testing
@testable import ParolaCore

@Suite("ParakeetDecode")
struct ParakeetDecodeTests {
    private static func writeStereo48k(to url: URL, seconds: Double = 1.5) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000.0, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let format = file.processingFormat
        let frames = AVAudioFrameCount(seconds * 48_000)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0..<2 {
            let samples = try #require(buffer.floatChannelData?[channel])
            for i in 0..<Int(frames) {
                let t = Double(i) / 48_000
                let tones = sin(2 * .pi * 440 * t) + 0.5 * sin(2 * .pi * 6_500 * t) + 0.3 * sin(2 * .pi * (1_000 + 2_000 * Double(channel)) * t)
                samples[i] = Float(0.25 * tones)
            }
        }
        try file.write(from: buffer)
    }

    /// What Parakeet decoded before FluidAudio 0.18: one AVAudioConverter with its default resampler.
    private static func defaultResampler(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let converter = try #require(AVAudioConverter(from: file.processingFormat, to: target))
        let input = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: input)
        var samples: [Float] = []
        var fed = false
        while true {
            let output = try #require(AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4_096))
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, outStatus in
                if fed {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                fed = true
                outStatus.pointee = .haveData
                return input
            }
            if let error { throw error }
            samples += UnsafeBufferPointer(start: output.floatChannelData?[0], count: Int(output.frameLength))
            if status == .endOfStream || status == .error || output.frameLength == 0 { break }
        }
        return samples
    }

    @Test("a 48 kHz stereo file decodes to the samples the converter's default resampler gives, as before FluidAudio 0.18")
    func keepsTheDefaultResampler() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parakeet-decode-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.writeStereo48k(to: url)

        let source = try ParakeetTranscriber.decodedAudio(from: url)
        defer { source.cleanup() }
        var decoded = [Float](repeating: 0, count: source.sampleCount)
        try decoded.withUnsafeMutableBufferPointer { try source.copySamples(into: $0.baseAddress!, offset: 0, count: source.sampleCount) }
        let reference = try Self.defaultResampler(url)

        #expect(decoded.count == reference.count)
        let worst = zip(decoded, reference).map { abs($0 - $1) }.max() ?? .infinity
        #expect(worst < 1e-5, "largest sample difference \(worst)")
    }
}

#if os(macOS)
import AVFoundation
import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Capture downmix")
struct CaptureDownmixTests {
    private static let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    @Test("a tap that changes format mid-take mixes both channels, so a source on the right only is not lost")
    @available(macOS 14.2, *)
    func formatChangeKeepsBothChannels() throws {
        let before = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        let after = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: true))
        let reported = OSAllocatedUnfairLock(initialState: before.streamDescription.pointee)
        let peak = OSAllocatedUnfairLock<Float>(initialState: 0)
        let handler = TapHandler(
            converter: try #require(CaptureConverter.make(from: before, to: Self.output)),
            writer: CaptureFileWriter { buffer in
                guard let data = buffer.floatChannelData?[0] else { return }
                let loudest = (0..<Int(buffer.frameLength)).reduce(Float(0)) { max($0, abs(data[$1])) }
                peak.withLock { $0 = max($0, loudest) }
            },
            outputFormat: Self.output,
            srcFormat: before,
            currentFormat: { reported.withLock { $0 } },
            onFormatChange: {},
            onLevel: { _ in }
        )
        reported.withLock { $0 = after.streamDescription.pointee }
        try Self.feed(handler, format: after, left: 0, right: 0.3)
        let loudest = peak.withLock { $0 }
        #expect(loudest > 0.1, "the right channel came through at \(loudest)")
    }

    @Test("the capture converter mixes the channels to mono: a centred source keeps its level, a one-sided one comes through at half")
    func captureConverterMixes() throws {
        let stereo = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        let centred = try Self.convertedPeak(from: stereo, left: 0.3, right: 0.3)
        let right = try Self.convertedPeak(from: stereo, left: 0, right: 0.3)
        let left = try Self.convertedPeak(from: stereo, left: 0.3, right: 0)
        #expect(abs(centred - 0.3) < 0.02)
        #expect(abs(right - 0.15) < 0.02)
        #expect(abs(left - 0.15) < 0.02)
    }

    @Test("the level follows the loudest channel, so sound on the right only never reads as silence")
    func levelReadsEveryChannel() throws {
        let stereo = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 480))
        buffer.frameLength = 480
        let channels = try #require(buffer.floatChannelData)
        for frame in 0..<480 {
            channels[0][frame] = 0
            channels[1][frame] = 0.1
        }
        #expect(abs(AudioLevel.loudestChannel(of: buffer) - AudioLevel.normalised(rms: 0.1)) < 0.001)
    }

    private static func tone(_ format: AVAudioFormat, frames: AVAudioFrameCount, left: Float, right: Float) throws -> AVAudioPCMBuffer {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let data = try #require(buffer.floatChannelData?[0])
        for frame in 0..<Int(frames) {
            let sample = sin(Float(frame) * 0.05)
            data[2 * frame] = left * sample
            data[2 * frame + 1] = right * sample
        }
        return buffer
    }

    private static func convertedPeak(from format: AVAudioFormat, left: Float, right: Float) throws -> Float {
        let converter = try #require(CaptureConverter.make(from: format, to: output))
        let chunk = try tone(format, frames: 4_800, left: left, right: right)
        var scratch: AVAudioPCMBuffer?
        let converted = try #require(StreamChunkConverter.convert(chunk: chunk, with: converter, to: output, reusing: &scratch))
        let data = try #require(converted.floatChannelData?[0])
        return (0..<Int(converted.frameLength)).reduce(Float(0)) { max($0, abs(data[$1])) }
    }

    @available(macOS 14.2, *)
    private static func feed(_ handler: TapHandler, format: AVAudioFormat, left: Float, right: Float) throws {
        let buffer = try tone(format, frames: AVAudioFrameCount(format.sampleRate / 100), left: left, right: right)
        for _ in 0..<50 { handler.process(bufferList: buffer.audioBufferList) }
    }
}
#endif

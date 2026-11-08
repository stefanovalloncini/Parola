#if os(macOS)
import AVFoundation
import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Process tap format change")
struct ProcessTapFormatChangeTests {
    private static let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    @Test("a tap that moves from 48 kHz stereo to 24 kHz mono mid-take keeps the file on the wall clock and asks for one rebuild")
    @available(macOS 14.2, *)
    func formatChangeFollowsAndRebuilds() throws {
        let before = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true))
        let after = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: true))
        let reported = OSAllocatedUnfairLock(initialState: before.streamDescription.pointee)
        let written = OSAllocatedUnfairLock(initialState: 0)
        let rebuilds = OSAllocatedUnfairLock(initialState: 0)
        let handler = TapHandler(
            converter: try #require(AVAudioConverter(from: before, to: Self.output)),
            writer: CaptureFileWriter { buffer in
                let frames = Int(buffer.frameLength)
                written.withLock { $0 += frames }
            },
            outputFormat: Self.output,
            srcFormat: before,
            currentFormat: { reported.withLock { $0 } },
            onFormatChange: { rebuilds.withLock { $0 += 1 } },
            onLevel: { _ in }
        )

        try Self.feed(handler, seconds: 1, in: before)
        reported.withLock { $0 = after.streamDescription.pointee }
        try Self.feed(handler, seconds: 1, in: after)

        let frames = written.withLock { $0 }
        #expect(abs(frames - 32_000) < 800, "two seconds of audio, got \(frames) frames")
        #expect(rebuilds.withLock { $0 } == 1)
    }

    /// Ten-millisecond callbacks of a tone, the way the IO proc hands them over.
    @available(macOS 14.2, *)
    private static func feed(_ handler: TapHandler, seconds: Double, in format: AVAudioFormat) throws {
        let perCallback = AVAudioFrameCount(format.sampleRate / 100)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: perCallback))
        buffer.frameLength = perCallback
        let samples = Int(perCallback * format.channelCount)
        let data = try #require(buffer.floatChannelData?[0])
        for index in 0..<samples { data[index] = 0.3 * sin(Float(index) * 0.05) }
        for _ in 0..<Int(seconds * 100) {
            handler.process(bufferList: buffer.audioBufferList)
        }
    }
}
#endif

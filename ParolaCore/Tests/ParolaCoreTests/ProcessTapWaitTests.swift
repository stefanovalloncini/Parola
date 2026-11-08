#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Record an app before it plays")
struct ProcessTapWaitTests {
    @Test("an app with no audio process yet gets a tap that waits for one, never the whole Mac")
    @available(macOS 14.2, *)
    func namedAppWithoutAudioGetsAWaitingTap() async throws {
        let waiting = LiveAudioSourceFactory.makeSystem(targetBundleIDs: ["org.mozilla.firefox"]) { _ in [] }
        let tap = try #require(waiting as? ProcessTapAudioSource)
        #expect(await tap.watchedProcessObjects().isEmpty)

        let playing = LiveAudioSourceFactory.makeSystem(targetBundleIDs: ["org.mozilla.firefox"]) { _ in [41] }
        #expect(await (playing as? ProcessTapAudioSource)?.watchedProcessObjects() == [41])

        #expect(LiveAudioSourceFactory.makeSystem(targetBundleIDs: []) { _ in [41] } is SystemAudioSource)
    }

    @Test("a helper named for no app counts as the app macOS holds responsible for it")
    @available(macOS 14.2, *)
    func responsibleAppMatches() {
        let ownIDs: [AudioObjectID: String] = [10: "com.apple.WebKit.GPU", 11: "com.apple.Safari", 12: "com.apple.WebKit.GPU"]
        let owners: [AudioObjectID: String] = [10: "com.apple.Safari", 12: "com.apple.mail"]
        let matched = ProcessTapAudioSource.objects(
            [10, 11, 12, 13], matching: ["com.apple.Safari"], bundleID: { ownIDs[$0] }, responsibleBundleID: { owners[$0] }
        )
        #expect(matched == [10, 11])
    }

    @Test("silence written for a wait covers it frame for frame")
    func silenceCoversTheWait() throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let frames = OSAllocatedUnfairLock(initialState: 0)
        let loud = OSAllocatedUnfairLock(initialState: false)
        let writer = CaptureFileWriter { buffer in
            let count = Int(buffer.frameLength)
            let samples = UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: count)
            let heard = samples.contains { $0 != 0 }
            frames.withLock { $0 += count }
            if heard { loud.withLock { $0 = true } }
        }
        writer.writeSilence(.milliseconds(2_500), format: format)
        #expect(frames.withLock { $0 } == 40_000)
        #expect(!loud.withLock { $0 })
    }
}
#endif

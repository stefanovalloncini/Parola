import AVFoundation
import Foundation
import Testing
@testable import ParolaCore

@Suite("Cutting audio files")
struct AudioTrimTests {
    private let folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("parola-audio-trim-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static let rate = 16_000.0
    private static let clickTime = 7.25

    /// Ten seconds of a quiet tone with one loud sample at `clickTime`.
    private func clickFile(named name: String, settings: [String: Any], channels: AVAudioChannelCount = 1, seconds: Double = 10) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: channels, interleaved: false))
        let frames = AVAudioFrameCount(seconds * Self.rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let click = Int((Self.clickTime * Self.rate).rounded())
        for channel in 0..<Int(channels) {
            let samples = try #require(buffer.floatChannelData?[channel])
            for index in 0..<Int(frames) {
                samples[index] = Float(sin(Double(index) * 2 * .pi * 220 / Self.rate) * 0.01)
            }
            samples[click] = channel == 0 ? 0.9 : -0.9
        }
        do {
            let writer = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try writer.write(from: buffer)
        }
        return url
    }

    private static var float32Mono: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
        ]
    }

    private static var int16Stereo: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false,
        ]
    }

    private static func transcript(duration: Double = 10, lastEnd: Double = 9) -> Transcript {
        Transcript(
            segments: [TranscriptSegment(id: 0, start: 1, end: lastEnd, text: "ciao")],
            language: "it", modelName: "m", durationSeconds: duration
        )
    }

    private func samples(of url: URL) throws -> (frames: Int, channels: [[Float]]) {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channels = (0..<Int(buffer.format.channelCount)).map { channel in
            Array(UnsafeBufferPointer(start: buffer.floatChannelData![channel], count: Int(buffer.frameLength)))
        }
        return (Int(buffer.frameLength), channels)
    }

    private func loudest(_ samples: [Float]) -> Int {
        samples.indices.max { abs(samples[$0]) < abs(samples[$1]) } ?? -1
    }

    @Test("a cut before the click moves it back by exactly the cut, in Float32 mono and 16-bit stereo")
    func pcmClickLandsExactly() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, settings, channels) in [
            ("take.wav", Self.float32Mono, AVAudioChannelCount(1)), ("meeting.wav", Self.int16Stereo, AVAudioChannelCount(2)),
        ] {
            let source = try await AudioTrim.check(
                media: try clickFile(named: name, settings: settings, channels: channels), transcript: Self.transcript(), duration: 10
            )
            #expect(source.output == .pcm(fileExtension: "wav"))
            let plan = try #require(TrimPlan(removing: [0..<0.4, 2.25..<3.5, 9.5..<10], duration: source.seconds, sampleRate: source.sampleRate))
            let out = folder.appendingPathComponent("out-\(channels)", isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

            let rendered = try AudioTrim.render(source, plan: plan, into: out)

            #expect(rendered.frames == Int((plan.keptDuration * Self.rate).rounded()))
            let read = try samples(of: rendered.url)
            let expected = Int(((Self.clickTime - 0.4 - 1.25) * Self.rate).rounded())
            #expect(loudest(read.channels[0]) == expected)
            if channels == 2 {
                #expect(loudest(read.channels[1]) == expected)
                #expect(read.channels[1][expected] < 0)
            }
            let format = try AVAudioFile(forReading: rendered.url).fileFormat
            #expect(format.channelCount == channels)
            #expect(format.settings[AVLinearPCMBitDepthKey] as? Int == (channels == 2 ? 16 : 32))
        }
    }

    @Test("16-bit samples come back bit for bit")
    func pcmIsLossless() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try clickFile(named: "meeting.wav", settings: Self.int16Stereo, channels: 2)
        let source = try await AudioTrim.check(media: url, transcript: Self.transcript(), duration: 10)
        let plan = try #require(TrimPlan(removing: [2..<3], duration: source.seconds, sampleRate: source.sampleRate))

        let rendered = try AudioTrim.render(source, plan: plan, into: folder)

        let before = try samples(of: url).channels[0]
        let after = try samples(of: rendered.url).channels[0]
        #expect(Array(after[0..<31_920]) == Array(before[0..<31_920]))
        #expect(Array(after[32_080...]) == Array(before[48_080...]))
    }

    @Test("a compressed file is encoded once as AAC, its click within one packet of the exact place")
    func aacClickLandsWithinAPacket() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try clickFile(named: "voice.m4a", settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
        ])
        let source = try await AudioTrim.check(media: url, transcript: Self.transcript(), duration: 10)
        guard case .aac(let bitRate) = source.output else {
            Issue.record("expected AAC, got \(source.output)")
            return
        }
        #expect(AudioTrim.aacBitRates(rate: Self.rate, channels: 1).contains(bitRate))
        let plan = try #require(TrimPlan(removing: [1..<2.5], duration: source.seconds, sampleRate: source.sampleRate))

        let rendered = try AudioTrim.render(source, plan: plan, into: folder)

        #expect(rendered.url.pathExtension == "m4a")
        #expect(abs(rendered.frames - Int(plan.keptDuration * Self.rate)) <= AudioTrim.Output.aac(bitRate: bitRate).lengthTolerance)
        let read = try samples(of: rendered.url)
        let expected = Int(((Self.clickTime - 1.5) * Self.rate).rounded())
        #expect(abs(loudest(read.channels[0]) - expected) <= 1_024)
    }

    @Test("ALAC stays lossless and comes out as ALAC")
    func alacStaysLossless() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try clickFile(named: "lossless.m4a", settings: [
            AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 1, AVEncoderBitDepthHintKey: 16,
        ])
        let source = try await AudioTrim.check(media: url, transcript: Self.transcript(), duration: 10)
        #expect(source.output == .alac(bitDepth: 16))
        let plan = try #require(TrimPlan(removing: [3..<4], duration: source.seconds, sampleRate: source.sampleRate))

        let rendered = try AudioTrim.render(source, plan: plan, into: folder)

        let format = try AVAudioFile(forReading: rendered.url).fileFormat
        #expect(format.streamDescription.pointee.mFormatID == kAudioFormatAppleLossless)
        let before = try samples(of: url).channels[0]
        let after = try samples(of: rendered.url).channels[0]
        #expect(Array(after[0..<47_920]) == Array(before[0..<47_920]))
        #expect(Array(after[48_080..<100_000]) == Array(before[64_080..<116_000]))
    }

    @Test("at 16 kHz mono the bit rate is the offered one nearest the source's")
    func bitRateAt16kMono() {
        let offered = AudioTrim.aacBitRates(rate: 16_000, channels: 1)
        #expect(!offered.isEmpty)
        #expect(AudioTrim.nearestBitRate(to: 31_000, offered: offered) == 32_000)
        #expect(AudioTrim.nearestBitRate(to: 500_000, offered: offered) == offered.max())
        #expect(AudioTrim.nearestBitRate(to: 1_000, offered: offered) == offered.min())
        #expect(AudioTrim.nearestBitRate(to: 30_000, offered: [28_000, 32_000]) == 28_000)
        #expect(AudioTrim.nearestBitRate(to: 30_000, offered: []) == nil)
    }

    @Test("a file that reads shorter or longer than the entry, or that the transcript runs past, is refused")
    func lengthChecks() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try clickFile(named: "take.wav", settings: Self.float32Mono)
        await #expect(throws: TrimRefusal.readsShort) {
            _ = try await AudioTrim.check(media: url, transcript: Self.transcript(duration: 12), duration: 12)
        }
        await #expect(throws: TrimRefusal.readsShort) {
            _ = try await AudioTrim.check(media: url, transcript: Self.transcript(lastEnd: 10.8), duration: 10)
        }
        let fine = try await AudioTrim.check(media: url, transcript: Self.transcript(duration: 10.4), duration: 10.4)
        #expect(fine.frames == 160_000)
    }

    @Test("a WAV whose header promises more than the file holds is refused")
    func cutOffHeader() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try clickFile(named: "cut.wav", settings: Self.float32Mono)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 4_096 + 5 * 16_000 * 4)
        try handle.close()

        await #expect(throws: TrimRefusal.readsShort) {
            _ = try await AudioTrim.check(media: url, transcript: Self.transcript(), duration: 10)
        }
    }

    @Test("a WAV whose header a crash left naming fewer frames than the file holds is refused")
    func headerNamesFewerFrames() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try clickFile(named: "short-header.wav", settings: Self.float32Mono)
        var data = try Data(contentsOf: url)
        let chunk = try #require(data.range(of: Data("data".utf8)))
        let size = UInt32(5 * 16_000 * 4).littleEndian
        withUnsafeBytes(of: size) { data.replaceSubrange(chunk.upperBound..<chunk.upperBound + 4, with: $0) }
        try data.write(to: url)

        await #expect(throws: TrimRefusal.readsShort) {
            _ = try await AudioTrim.check(media: url, transcript: Self.transcript(), duration: 10)
        }
    }

    @Test("a file that stops decoding partway is refused")
    func corruptPacket() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "oversized-aac-packet", withExtension: "m4a"))
        let header = try AVAudioFile(forReading: fixture)
        let seconds = Double(header.length) / header.fileFormat.sampleRate
        let transcript = Transcript(segments: [], language: "en", modelName: "m", durationSeconds: seconds)
        await #expect(throws: TrimRefusal.unreadable) {
            _ = try await AudioTrim.check(media: fixture, transcript: transcript, duration: seconds)
        }
    }

    @Test("video, a hand-picked track and skipped audio are refused")
    func refusals() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = try #require(Bundle.module.url(forResource: "oversized-aac-packet", withExtension: "mp4"))
        await #expect(throws: TrimRefusal.video) {
            _ = try await AudioTrim.check(media: video, transcript: Self.transcript(), duration: nil)
        }
        let url = try clickFile(named: "take.wav", settings: Self.float32Mono)
        var picked = Self.transcript()
        picked.audioTrack = 2
        await #expect(throws: TrimRefusal.handPickedTrack) {
            _ = try await AudioTrim.check(media: url, transcript: picked, duration: 10)
        }
        var skipped = Self.transcript()
        skipped.skippedAudio = SkippedAudio(seconds: 1, places: 1)
        await #expect(throws: TrimRefusal.skippedAudio) {
            _ = try await AudioTrim.check(media: url, transcript: skipped, duration: 10)
        }
        let link = folder.appendingPathComponent("link.wav")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        await #expect(throws: TrimRefusal.notAFile) {
            _ = try await AudioTrim.check(media: link, transcript: Self.transcript(), duration: 10)
        }
    }

    @Test("a stop between chunks ends the render")
    func stops() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try clickFile(named: "take.wav", settings: Self.float32Mono)
        let source = try await AudioTrim.check(media: url, transcript: Self.transcript(), duration: 10)
        let plan = try #require(TrimPlan(removing: [2..<3], duration: source.seconds, sampleRate: source.sampleRate))
        let stop = AudioTrim.Stop()

        #expect(throws: CancellationError.self) {
            _ = try AudioTrim.render(source, plan: plan, into: folder, stop: stop) { fraction in
                if fraction > 0.3 { stop.stop() }
            }
        }
    }
}

extension AudioTrimTests {
    /// The same ten seconds twice, as two audio tracks of one QuickTime file.
    private func twoTrackFile() async throws -> URL {
        let wav = try clickFile(named: "voice.wav", settings: Self.float32Mono)
        let source = AVURLAsset(url: wav)
        let track = try #require(try await source.loadTracks(withMediaType: .audio).first)
        let duration = try await source.load(.duration)
        let composition = AVMutableComposition()
        for _ in 0..<2 {
            let added = try #require(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
            try added.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
        }
        let out = folder.appendingPathComponent("two-tracks.mov")
        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        try await session.export(to: out, as: .mov)
        return out
    }

    @Test("a file with two audio tracks is refused: the render would keep only one of them")
    func severalTracks() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await twoTrackFile()
        #expect(try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).count == 2)

        await #expect(throws: TrimRefusal.severalTracks) {
            _ = try await AudioTrim.check(media: url, transcript: Self.transcript(), duration: 10)
        }
    }
}

extension AudioTrimTests {
    /// Ten seconds of a 440 Hz tone at half scale in every channel.
    private func toneFile(named name: String, settings: [String: Any], channels: AVAudioChannelCount = 1) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: channels, interleaved: false))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 160_000))
        buffer.frameLength = 160_000
        for channel in 0..<Int(channels) {
            let samples = try #require(buffer.floatChannelData?[channel])
            for index in 0..<160_000 { samples[index] = Float(sin(Double(index) * 2 * .pi * 440 / Self.rate) * 0.5) }
        }
        do {
            let writer = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try writer.write(from: buffer)
        }
        return url
    }

    private func peak(_ samples: [Float], _ range: Range<Int>) -> Float {
        samples[range].map(abs).max() ?? 0
    }

    @Test("a middle join fades out and back in over 5 ms; the length, the frame map and the outer edges stay as they were")
    func middleJoinFades() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try toneFile(named: "tone.wav", settings: Self.float32Mono)
        let source = try await AudioTrim.check(media: url, transcript: Self.transcript(), duration: 10)
        let plan = try #require(TrimPlan(removing: [0..<1, 4..<5, 9..<10], duration: source.seconds, sampleRate: source.sampleRate))
        let before = try samples(of: url).channels[0]

        let rendered = try AudioTrim.render(source, plan: plan, into: folder)

        let after = try samples(of: rendered.url).channels[0]
        #expect(rendered.frames == 112_000)
        let join = 48_000
        let tail = after.count - join - 80
        try #require(tail > 10_000 && before.count > 80_080 + tail)
        #expect(abs(after[join - 1]) < 0.01)
        #expect(abs(after[join]) < 0.01)
        #expect(peak(after, join - 20..<join + 20) < 0.15)
        let untouchedBefore = after[0..<join - 80].elementsEqual(before[16_000..<64_000 - 80])
        let untouchedAfter = after[join + 80..<after.count].elementsEqual(before[80_080..<80_080 + tail])
        #expect(untouchedBefore)
        #expect(untouchedAfter)
    }

    @Test("16-bit stereo and the AAC path fade at a middle join too")
    func everyOutputFades() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, settings, channels) in [
            ("meeting.wav", Self.int16Stereo, AVAudioChannelCount(2)),
            ("voice.m4a", [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000] as [String: Any], AVAudioChannelCount(1)),
        ] {
            let url = try toneFile(named: name, settings: settings, channels: channels)
            let source = try await AudioTrim.check(media: url, transcript: Self.transcript(), duration: 10)
            let plan = try #require(TrimPlan(removing: [4..<5], duration: source.seconds, sampleRate: source.sampleRate))
            let out = folder.appendingPathComponent("out-\(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

            let rendered = try AudioTrim.render(source, plan: plan, into: out)

            let after = try samples(of: rendered.url).channels
            let join = 64_000
            for channel in after {
                try #require(channel.count > join + 10, "\(name)")
                #expect(peak(channel, join - 10..<join + 10) < 0.15, "\(name)")
                #expect(peak(channel, join - 2_000..<join - 1_000) > 0.4, "\(name)")
            }
        }
    }
}

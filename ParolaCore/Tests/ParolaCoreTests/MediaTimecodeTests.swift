import AVFoundation
import Foundation
import Testing
@testable import ParolaCore

/// QuickTime files carrying a timecode track that starts at a given frame, with a short silent sound track beside it.
enum TimecodeFixtures {
    struct Clock {
        var quanta: Int32
        var frameDuration: CMTime
        var dropFrame = false

        static let pal = Clock(quanta: 25, frameDuration: CMTime(value: 1, timescale: 25))
        static let ntscDrop = Clock(quanta: 30, frameDuration: CMTime(value: 1001, timescale: 30_000), dropFrame: true)
    }

    static func movie(_ name: String, in folder: URL, startFrame: Int32, clock: Clock) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: try soundFormat())
        var timecodeFormat: CMTimeCodeFormatDescription?
        CMTimeCodeFormatDescriptionCreate(
            allocator: nil, timeCodeFormatType: kCMTimeCodeFormatType_TimeCode32, frameDuration: clock.frameDuration,
            frameQuanta: UInt32(clock.quanta), flags: clock.dropFrame ? kCMTimeCodeFlag_DropFrame : 0, extensions: nil,
            formatDescriptionOut: &timecodeFormat
        )
        let timecode = AVAssetWriterInput(mediaType: .timecode, outputSettings: nil, sourceFormatHint: timecodeFormat)
        writer.add(sound)
        writer.add(timecode)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        sound.append(try silence())
        sound.markAsFinished()
        timecode.append(try frameSample(startFrame, format: try required(timecodeFormat)))
        timecode.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        if let error = writer.error { throw error }
        return url
    }

    private static let rate = 16_000

    private static func soundFormat() throws -> CMAudioFormatDescription {
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(rate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &format
        )
        return try required(format)
    }

    private static func silence() throws -> CMSampleBuffer {
        let bytes = rate * 2
        let block = try zeroedBlock(bytes)
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: try soundFormat(), sampleCount: rate,
            presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &buffer
        )
        return try required(buffer)
    }

    private static func frameSample(_ frame: Int32, format: CMTimeCodeFormatDescription) throws -> CMSampleBuffer {
        let block = try zeroedBlock(4)
        var value = frame.bigEndian
        CMBlockBufferReplaceDataBytes(with: &value, blockBuffer: block, offsetIntoDestination: 0, dataLength: 4)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 1), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var size = 4
        var buffer: CMSampleBuffer?
        CMSampleBufferCreate(
            allocator: nil, dataBuffer: block, dataReady: true, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &buffer
        )
        return try required(buffer)
    }

    private static func zeroedBlock(_ bytes: Int) throws -> CMBlockBuffer {
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        let filled = try required(block)
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: filled, offsetIntoDestination: 0, dataLength: bytes)
        return filled
    }

    struct Missing: Error {}

    private static func required<Value>(_ value: Value?) throws -> Value {
        guard let value else { throw Missing() }
        return value
    }
}

@Suite("Media timecode", .serialized)
struct MediaTimecodeTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-timecode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    @Test("a 25 fps timecode track's first frame reads as the time it labels")
    func readsTheFirstFrame() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let tenOClock = Int32(10 * 3600 * 25 + 12)
        let url = try await TimecodeFixtures.movie("camera.mov", in: folder, startFrame: tenOClock, clock: .pal)

        let start = await MediaTimecode.start(of: url)

        #expect(start == 36_000.48)
    }

    @Test("a drop-frame count reads as the label on the clock, not as elapsed frames")
    func dropFrameReadsAsItsLabel() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let oneOClock = Int32(107_892)
        let url = try await TimecodeFixtures.movie("ntsc.mov", in: folder, startFrame: oneOClock, clock: .ntscDrop)

        let start = await MediaTimecode.start(of: url)

        #expect(start == 3600)
    }

    private static let dropFrameCounts: [(counted: Int64, labelled: Int64)] = [
        (1799, 1799), (1800, 1802), (17_981, 17_999), (17_982, 18_000),
    ]

    @Test("drop-frame labels skip two frame numbers each minute except every tenth", arguments: dropFrameCounts)
    func dropFrameLabels(_ frames: (counted: Int64, labelled: Int64)) {
        let label = MediaTimecode.labelSeconds(frames: frames.counted, quanta: 30, dropFrame: true)
        #expect((label * 30).rounded() == Double(frames.labelled))
    }

    @Test("only QuickTime and MPEG-4 files are opened to look for a timecode")
    func onlyMovieFilesAreRead() {
        #expect(MediaTimecode.mayCarryTimecode(URL(fileURLWithPath: "/clips/A001.MOV")))
        #expect(MediaTimecode.mayCarryTimecode(URL(fileURLWithPath: "/clips/a.mp4")))
        #expect(!MediaTimecode.mayCarryTimecode(URL(fileURLWithPath: "/clips/memo.wav")))
        #expect(!MediaTimecode.mayCarryTimecode(URL(fileURLWithPath: "/clips/memo.m4a")))
    }

    @Test("a file without a timecode track has no start")
    func noTimecodeTrack() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try MultiTrackFixtures.ordinary("plain.m4a", in: folder, tone: MultiTrackFixtures.low)

        #expect(await MediaTimecode.start(of: url) == nil)
    }

    @Test("a transcribed video keeps the timecode it starts at")
    func transcriptCarriesTheTimecode() async throws {
        let scene = try await TrackScene(keeps: false)
        defer { scene.end() }
        let url = try await TimecodeFixtures.movie("clip.mov", in: scene.dir, startFrame: 90_000, clock: .pal)

        let transcript = try await scene.transcribe(url)

        #expect(transcript.mediaTimecode == 3600)
    }
}

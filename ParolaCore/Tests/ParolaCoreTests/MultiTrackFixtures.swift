import AVFoundation
import Foundation

/// Small QuickTime files with several audio tracks, each a tone of its own or silence, written in a test's scratch folder.
enum MultiTrackFixtures {
    struct Track {
        var tone: Double?
        var enabled = true
        /// Where the track's sound starts on the file's timeline, after an empty stretch.
        var start = 0.0
        /// The language the file names for the track, in three letters.
        var language: String?
    }

    static let rate = 16_000.0
    static let seconds = 3.0

    static func movie(
        _ name: String, in folder: URL, tracks: [Track], alternates: Bool = false, aac: Bool = false, video: Bool = false
    ) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let aacSettings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1]
        let inputs = tracks.map { track in
            let input = aac
                ? AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
                : AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            input.marksOutputTrackAsEnabled = track.enabled
            if let language = track.language { input.languageCode = language }
            input.expectsMediaDataInRealTime = video
            writer.add(input)
            return input
        }
        let pictures = video ? AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ]) : nil
        if let pictures {
            pictures.expectsMediaDataInRealTime = true
            writer.add(pictures)
        }
        let adaptor = pictures.map { AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: $0, sourcePixelBufferAttributes: nil) }
        if alternates {
            writer.add(AVAssetWriterInputGroup(inputs: inputs, defaultInput: inputs.first { $0.marksOutputTrackAsEnabled }))
        }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for (input, track) in zip(inputs, tracks) {
            input.append(try samples(tone: track.tone, at: track.start))
            input.markAsFinished()
        }
        if let adaptor { try await appendFrames(to: adaptor) }
        await writer.finishWriting()
        if let error = writer.error { throw error }
        return url
    }

    private static func appendFrames(to adaptor: AVAssetWriterInputPixelBufferAdaptor) async throws {
        let input = adaptor.assetWriterInput
        for frame in 0...Int(seconds) {
            var pixels: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pixels)
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(try unwrap(pixels), withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 1))
        }
        input.markAsFinished()
    }

    static func videoWithoutSound(_ name: String, in folder: URL) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        try await appendFrames(to: adaptor)
        await writer.finishWriting()
        if let error = writer.error { throw error }
        return url
    }

    static func ordinary(_ name: String, in folder: URL, tone: Double) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let format = try unwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = try unwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channel = try unwrap(buffer.floatChannelData)[0]
        for index in 0..<Int(frames) { channel[index] = Float(sin(2 * .pi * tone * Double(index) / rate) * 0.4) }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1]
        try AVAudioFile(forWriting: url, settings: settings).write(from: buffer)
        return url
    }

    /// The tones a decode of the file's default audio reaches, as every engine opens it.
    struct Heard: Equatable, CustomStringConvertible {
        var low: Bool
        var high: Bool
        static let silence = Heard(low: false, high: false)
        var description: String { "low \(low) high \(high)" }
    }

    static let low = 220.0
    static let high = 440.0

    /// Seconds into the file's decode, as the engines read it, where the sound begins; nil for silence.
    static func onset(in url: URL) throws -> Double? {
        let file = try AVAudioFile(forReading: url)
        let buffer = try unwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = UnsafeBufferPointer(start: try unwrap(buffer.floatChannelData)[0], count: Int(buffer.frameLength))
        return samples.firstIndex { abs($0) > 0.05 }.map { Double($0) / file.processingFormat.sampleRate }
    }

    static func heard(in url: URL) throws -> Heard {
        let file = try AVAudioFile(forReading: url)
        let buffer = try unwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: try unwrap(buffer.floatChannelData)[0], count: Int(buffer.frameLength)))
        let rate = file.processingFormat.sampleRate
        return Heard(low: amplitude(of: low, in: samples, rate: rate) > 0.05, high: amplitude(of: high, in: samples, rate: rate) > 0.05)
    }

    private static func amplitude(of frequency: Double, in samples: [Float], rate: Double) -> Double {
        guard !samples.isEmpty else { return 0 }
        var real = 0.0
        var imaginary = 0.0
        for (index, sample) in samples.enumerated() {
            let phase = 2 * .pi * frequency * Double(index) / rate
            real += Double(sample) * cos(phase)
            imaginary += Double(sample) * sin(phase)
        }
        return 2 * (real * real + imaginary * imaginary).squareRoot() / Double(samples.count)
    }

    private static let format: CMAudioFormatDescription? = {
        var description = pcmDescription
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &format
        )
        return format
    }()

    private static let pcmDescription = AudioStreamBasicDescription(
        mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
    )

    private static func samples(tone: Double?, at start: Double) throws -> CMSampleBuffer {
        let frames = Int(rate * seconds)
        var values = [Int16](repeating: 0, count: frames)
        if let tone {
            for index in 0..<frames { values[index] = Int16(sin(2 * .pi * tone * Double(index) / rate) * 12_000) }
        }
        let bytes = frames * 2
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        )
        let filled = try unwrap(block)
        values.withUnsafeBytes { raw in
            _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: filled, offsetIntoDestination: 0, dataLength: bytes)
        }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: filled, formatDescription: try unwrap(format), sampleCount: frames,
            presentationTimeStamp: CMTime(seconds: start, preferredTimescale: CMTimeScale(rate)), packetDescriptions: nil, sampleBufferOut: &buffer
        )
        return try unwrap(buffer)
    }

    struct Missing: Error {}

    private static func unwrap<Value>(_ value: Value?) throws -> Value {
        guard let value else { throw Missing() }
        return value
    }
}

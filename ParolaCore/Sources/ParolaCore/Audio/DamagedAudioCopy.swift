import AVFoundation

/// A 16 kHz mono copy of a file macOS stops decoding partway or an engine would mishear. It reads around the places macOS refuses: each is left silent, and the copy says how much.
enum DamagedAudioCopy {
    struct Made: Sendable, Equatable {
        let url: URL
        let skipped: SkippedAudio
    }

    static let rate = 16_000.0
    static let step: AVAudioFrameCount = 65_536
    /// A failed step is read again in parts this long, about one compressed packet, so a bad packet costs little more than itself.
    static let fineStep: AVAudioFrameCount = 1_024
    /// A stretch this long that won't decode is the end of what can be read, as in a file cut short, not a bad packet.
    static let longestUnreadable = 30.0

    /// Mixed as `mix` says, else as macOS mixes the file's channels; nil when nothing at all could be read.
    static func make(of url: URL, to output: URL, mix: SoundCheck.Mix? = nil, stop: LoudnessPeaks.StopFlag) throws -> Made? {
        var file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        let length = file.length
        guard length > 0, source.sampleRate > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true),
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: source.sampleRate, channels: 1, interleaved: false),
              let mixed = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: step),
              let converter = AVAudioConverter(from: mix == nil ? source : mono, to: target),
              let chunk = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: step),
              let silence = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: step)
        else { return nil }
        converter.downmix = true
        silence.frameLength = step
        for channel in 0..<Int(source.channelCount) {
            silence.floatChannelData?[channel].update(repeating: 0, count: Int(step))
        }
        let writer = try AVAudioFile(forWriting: output, settings: target.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        var scratch: AVAudioPCMBuffer?
        func write(_ buffer: AVAudioPCMBuffer) throws {
            mix?.apply(to: buffer, into: mixed)
            guard let converted = StreamChunkConverter.convert(chunk: mix == nil ? buffer : mixed, with: converter, to: target, reusing: &scratch) else { return }
            try writer.write(from: converted)
        }
        let giveUpAfter = AVAudioFramePosition(longestUnreadable * source.sampleRate)
        var position: AVAudioFramePosition = 0
        var fineUntil: AVAudioFramePosition = -1
        var readFrames: AVAudioFramePosition = 0
        var skippedFrames: AVAudioFramePosition = 0
        var places = 0
        var unreadableRun: AVAudioFramePosition = 0
        while position < length {
            if stop.isStopped { throw CancellationError() }
            let want = AVAudioFrameCount(min(AVAudioFramePosition(position < fineUntil ? fineStep : step), length - position))
            if file.framePosition != position { file.framePosition = position }
            do {
                try file.read(into: chunk, frameCount: want)
                guard chunk.frameLength > 0 else {
                    if unreadableRun == 0 { places += 1 }
                    skippedFrames += length - position
                    break
                }
                try write(chunk)
                position += AVAudioFramePosition(chunk.frameLength)
                readFrames += AVAudioFramePosition(chunk.frameLength)
                unreadableRun = 0
            } catch {
                // After a refused packet the same file reads nothing more, even audio that decodes.
                file = try AVAudioFile(forReading: url)
                if position >= fineUntil {
                    fineUntil = position + AVAudioFramePosition(want)
                    continue
                }
                if unreadableRun == 0 { places += 1 }
                silence.frameLength = want
                try write(silence)
                position += AVAudioFramePosition(want)
                skippedFrames += AVAudioFramePosition(want)
                unreadableRun += AVAudioFramePosition(want)
                if unreadableRun >= giveUpAfter {
                    skippedFrames += length - position
                    break
                }
            }
        }
        guard readFrames > 0 else { return nil }
        return Made(url: output, skipped: SkippedAudio(seconds: Double(skippedFrames) / source.sampleRate, places: places))
    }
}

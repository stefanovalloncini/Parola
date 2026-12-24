import Accelerate
import AVFoundation

/// What an engine would miss in a file it opens, found by reading the file in a few places before the run.
enum SoundCheck {
    /// How a file's channels become the one an engine hears.
    enum Mix: Sendable, Equatable {
        case mean(gain: Float)
        /// For a file whose channels hold the same sound with opposite signs: their mean is silence.
        case channel(Int, gain: Float)
    }

    struct Finding: Sendable, Equatable {
        /// The mono copy the engine needs; nil when it can read the file as it is.
        var mix: Mix?
        /// How much of the length in the file's header has no sound behind it, as in a download that broke off.
        var missingSeconds = 0.0
    }

    static let windowSeconds = 2.0
    /// The energy of the channels' mean against what unrelated channels would give: 2 for equal ones, 0 for opposite ones.
    static let cancelledShare: Float = 0.05
    private static let tailFrames: AVAudioFrameCount = 4_096

    static func look(at url: URL, hearsOneChannel: Bool) -> Finding {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0, file.processingFormat.sampleRate > 0 else { return Finding() }
        let peak = isFloatPCM(file) ? highestSample(in: file) : 1
        let gain = peak > 1 ? 1 / peak : 1
        var mix: Mix?
        if let loudest = loudestOfCancelling(in: file) {
            mix = .channel(loudest, gain: gain)
        } else if gain < 1 || (hearsOneChannel && file.processingFormat.channelCount > 1) {
            mix = .mean(gain: gain)
        }
        return Finding(mix: mix, missingSeconds: missingSeconds(of: url, length: file.length, rate: file.processingFormat.sampleRate))
    }

    /// Only float samples can pass full scale, and a model that computes in half precision hears nothing in one far above it.
    private static func isFloatPCM(_ file: AVAudioFile) -> Bool {
        let format = file.fileFormat.streamDescription.pointee
        return format.mFormatID == kAudioFormatLinearPCM && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
    }

    private static func highestSample(in file: AVAudioFile) -> Float {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 16) else { return 1 }
        var highest: Float = 0
        file.framePosition = 0
        while file.framePosition < file.length, (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let channels = buffer.floatChannelData {
            for channel in 0..<Int(file.processingFormat.channelCount) {
                var peak: Float = 0
                vDSP_maxmgv(channels[channel], 1, &peak, vDSP_Length(buffer.frameLength))
                if peak.isFinite { highest = max(highest, peak) }
            }
        }
        return highest
    }

    /// The loudest channel of a file whose channels cancel each other when mixed; nil for any other file.
    private static func loudestOfCancelling(in file: AVAudioFile) -> Int? {
        let count = Int(file.processingFormat.channelCount), rate = file.processingFormat.sampleRate
        let frames = AVAudioFrameCount(2 * windowSeconds * rate)
        guard count > 1, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return nil }
        var energies = [Float](repeating: 0, count: count)
        var mixed: Float = 0
        var mean = [Float](repeating: 0, count: Int(frames))
        for window in ProbeWindowPlanner.candidates(duration: Double(file.length) / rate, windowSeconds: windowSeconds) {
            file.framePosition = AVAudioFramePosition(window.start * rate)
            guard (try? file.read(into: buffer, frameCount: min(frames, AVAudioFrameCount(window.duration * rate)))) != nil,
                  buffer.frameLength > 0, let channels = buffer.floatChannelData else { continue }
            let length = vDSP_Length(buffer.frameLength)
            for channel in 0..<count {
                var energy: Float = 0
                vDSP_measqv(channels[channel], 1, &energy, length)
                energies[channel] += energy
            }
            var energy: Float = 0
            MeetingTakeMixer.average(channels, channels: count, frames: Int(buffer.frameLength), into: &mean)
            vDSP_measqv(mean, 1, &energy, length)
            mixed += energy
        }
        let unrelated = energies.reduce(0, +) / Float(count * count)
        guard unrelated > 0, mixed < cancelledShare * unrelated else { return nil }
        return energies.indices.max { energies[$0] < energies[$1] }
    }

    /// A file that reads near its end costs one short read; one that doesn't is searched for the last place that does.
    private static func missingSeconds(of url: URL, length: AVAudioFramePosition, rate: Double) -> Double {
        var unread = length - AVAudioFramePosition(LostAudio.lengthSlack * rate)
        guard unread > 0, !reads(url, at: unread) else { return 0 }
        var read: AVAudioFramePosition = 0
        while Double(unread - read) > rate / 10 {
            let middle = read + (unread - read) / 2
            if reads(url, at: middle) { read = middle } else { unread = middle }
        }
        return Double(length - unread) / rate
    }

    /// Opened anew each time: after a refused read the same file reads nothing more.
    private static func reads(_ url: URL, at position: AVAudioFramePosition) -> Bool {
        guard let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: tailFrames) else { return false }
        file.framePosition = position
        return (try? file.read(into: buffer, frameCount: tailFrames)) != nil && buffer.frameLength > 0
    }
}

extension SoundCheck.Mix {
    /// Mixes `buffer` into the first channel of `mono`, a float buffer with room for it.
    func apply(to buffer: AVAudioPCMBuffer, into mono: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData, let sink = mono.floatChannelData?[0] else { return }
        let frames = Int(buffer.frameLength), count = Int(buffer.format.channelCount)
        var scale: Float
        switch self {
        case .mean(let gain):
            MeetingTakeMixer.average(channels, channels: count, frames: frames, into: sink)
            scale = gain
        case .channel(let channel, let gain):
            sink.update(from: channels[min(channel, count - 1)], count: frames)
            scale = gain
        }
        if scale != 1 { vDSP_vsmul(sink, 1, &scale, sink, 1, vDSP_Length(frames)) }
        mono.frameLength = buffer.frameLength
    }
}

import AVFoundation

/// Whether macOS decodes a file it opens to the end: Apple's AAC decoder refuses a packet over 1 KB, which Teams writes.
enum DecodeCheck {
    static func stopsPartway(_ url: URL) -> Bool {
        guard let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 18)
        else { return false }
        do {
            while file.framePosition < file.length {
                try file.read(into: buffer)
                if buffer.frameLength == 0 { return false }
            }
            return false
        } catch {
            return true
        }
    }
}

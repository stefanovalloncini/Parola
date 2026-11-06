import Foundation

/// When the live loop counts audio as voice: each buffer is read against the quietest of the `baselineBuffers` before it.
enum VoiceActivity {
    /// Not WhisperKit's 0.3: over a −65 dB room, clean speech peaking at −38 dBFS reads 0.21–0.26 and room tone stays under 0.13.
    static let silenceThreshold: Float = 0.2
    /// A stop click fills one buffer; a word runs longer.
    static let minimumRunSeconds: Float = 0.2
    static let baselineBuffers = 20
}

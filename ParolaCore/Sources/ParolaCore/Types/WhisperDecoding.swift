import Foundation

/// How Whisper decodes a recording. The standard values are the ones every run used before they could be chosen;
/// other engines ignore them.
public struct WhisperDecoding: Sendable, Equatable {
    /// Cuts a long recording where a voice detector hears pauses and decodes the pieces side by side. Off, Whisper
    /// reads it in 30-second windows one after another. A live decode never cuts, so it ignores this.
    public var chunksAtPauses: Bool

    public init(chunksAtPauses: Bool = true) {
        self.chunksAtPauses = chunksAtPauses
    }

    public static let standard = WhisperDecoding()
}

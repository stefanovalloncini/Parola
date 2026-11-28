import CoreML
import Foundation
import os
@preconcurrency import WhisperKit

/// A live check hears a line's audio for its language and, when that differs, decodes the same audio again in it: two
/// encoder passes over one input, and the pass is most of what a turbo decode costs. This encoder keeps the outputs it
/// handed out last by their input, so the decode reuses what the detect, or the window a live decode read, encoded.
final class RecentEncodings: AudioEncoding {
    private struct Entry {
        var input: Data
        var output: any AudioEncoderOutputType
    }

    static let capacity = 6

    private let inner: any AudioEncoding
    private let entries = OSAllocatedUnfairLock(uncheckedState: [Entry]())

    init(wrapping inner: any AudioEncoding) {
        self.inner = inner
    }

    var embedSize: Int? { inner.embedSize }

    func encodeFeatures(_ features: any FeatureExtractorOutputType) async throws -> (any AudioEncoderOutputType)? {
        guard let input = Self.bytes(of: features) else { return try await inner.encodeFeatures(features) }
        let kept = entries.withLockUnchecked { kept -> (any AudioEncoderOutputType)? in
            guard let index = kept.lastIndex(where: { $0.input == input }) else { return nil }
            kept.append(kept.remove(at: index))
            return kept.last?.output
        }
        if let kept { return kept }
        guard let output = try await inner.encodeFeatures(features) else { return nil }
        entries.withLockUnchecked { kept in
            kept.append(Entry(input: input, output: output))
            if kept.count > Self.capacity { kept.removeFirst(kept.count - Self.capacity) }
        }
        return output
    }

    private static func bytes(of features: any FeatureExtractorOutputType) -> Data? {
        guard let array = features as? MLMultiArray else { return nil }
        return array.withUnsafeBytes { Data($0) }
    }
}

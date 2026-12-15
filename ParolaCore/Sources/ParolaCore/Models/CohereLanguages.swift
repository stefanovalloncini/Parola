import Foundation
import FluidAudio

public enum CohereLanguages {
    /// The 14 languages Cohere Transcribe 2.0 was trained on.
    public static let transcribe2: Set<String> = Set(CohereAsrConfig.Language.allCases.map(\.rawValue))
}

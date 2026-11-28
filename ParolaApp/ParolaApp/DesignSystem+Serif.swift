import SwiftUI

private struct SerifTranscriptKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var serifTranscript: Bool {
        get { self[SerifTranscriptKey.self] }
        set { self[SerifTranscriptKey.self] = newValue }
    }
}

extension View {
    func serifTranscript(_ serif: Bool) -> some View {
        environment(\.serifTranscript, serif)
    }
}

private struct TranscriptTextStepKey: EnvironmentKey {
    static let defaultValue = TranscriptTextStep(0)
}

extension EnvironmentValues {
    var transcriptTextStep: TranscriptTextStep {
        get { self[TranscriptTextStepKey.self] }
        set { self[TranscriptTextStepKey.self] = newValue }
    }
}

extension View {
    func transcriptTextStep(_ step: Int) -> some View {
        environment(\.transcriptTextStep, TranscriptTextStep(step))
    }
}

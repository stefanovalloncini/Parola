import SwiftUI
import ParolaCore

/// The quiet line under a take's title while its full transcription waits or runs: Stop keeps the live transcript, and a failure offers Transcribe Again.
struct LivePassLine: View {
    let entryID: LibraryEntry.ID
    @Environment(AppModel.self) private var model

    var body: some View {
        if let state = model.livePassStates[entryID] {
            HStack(spacing: DS.Spacing.small) {
                Text(verbatim: Self.text(for: state))
                    .font(DS.Font.secondary)
                    .monospacedDigit()
                    .foregroundStyle(DS.Color.secondaryText)
                Group {
                    switch state {
                    case .failed:
                        Button("Transcribe Again") { model.transcribeAgainFromPassLine() }
                    case .waiting, .running, .checkingSignOffs, .checkingLanguages:
                        Button("Stop") { model.dropLivePass(for: entryID) }
                    }
                }
                .buttonStyle(FilterChipStyle(showsChevron: false))
                .fixedSize()
                .padding(.vertical, -DS.Spacing.tight)
            }
            .padding(.bottom, DS.Spacing.small)
            .axLeaf("Transcript.Label.LivePass")
        }
    }

    nonisolated static func text(for state: LivePassState, bundle: Bundle = .main) -> String {
        switch state {
        case .waiting:
            return String(localized: "Full transcription starts after the recording.", bundle: bundle)
        case .running(let fraction):
            let progress = fraction.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "…"
            return String(localized: "Full transcription in progress · \(progress)", bundle: bundle)
        case .checkingSignOffs(let fraction):
            guard let fraction else { return String(localized: "Checking the endings…", bundle: bundle) }
            let progress = fraction.formatted(.percent.precision(.fractionLength(0)))
            return String(localized: "Checking the endings… · \(progress)", bundle: bundle)
        case .checkingLanguages(let fraction):
            guard let fraction else { return String(localized: "Checking for other languages…", bundle: bundle) }
            let progress = fraction.formatted(.percent.precision(.fractionLength(0)))
            return String(localized: "Checking for other languages… · \(progress)", bundle: bundle)
        case .failed:
            return String(localized: "Full transcription failed. The live transcript is kept.", bundle: bundle)
        }
    }
}

extension AppModel {
    /// The failure line's button runs the entry's own audio again on the model it was set to.
    func transcribeAgainFromPassLine() {
        guard let entryID = selectedEntryID else { return }
        livePassStates[entryID] = nil
        retranscribeCurrentEntry(model: settings.selectedModel, language: settings.selectedLanguage)
    }
}

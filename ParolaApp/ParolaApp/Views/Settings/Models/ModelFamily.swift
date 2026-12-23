import SwiftUI
import ParolaCore

/// The models of one engine, folded under what they have in common.
struct ModelFamily: Identifiable {
    let engineID: EngineID
    /// Smallest first.
    let variants: [ModelVariant]

    var id: String { engineID.rawValue }

    private static let order: [EngineID] = [.appleSpeech, .whisperKit, .parakeet, .cohere]

    static func grouping(_ variants: [ModelVariant]) -> [ModelFamily] {
        order.compactMap { engine in
            let members = variants.filter { $0.engineID == engine }.sorted { $0.sizeBytes < $1.sizeBytes }
            return members.isEmpty ? nil : ModelFamily(engineID: engine, variants: members)
        }
    }

    var title: String { engineID == .whisperKit ? "Whisper" : engineID.displayName }

    var summary: String? {
        switch engineID {
        case .whisperKit: String(localized: "OpenAI Whisper compiled to Core ML. Multilingual, can translate to English.")
        case .parakeet: String(localized: "NVIDIA Parakeet via FluidAudio. Transcribes an hour of audio in seconds.")
        case .cohere: String(localized: "Good with distant voices. For files and finished recordings, not for live text or dictation.")
        case .appleSpeech: String(localized: "On-device speech recognition built into macOS. Nothing to download.")
        default: nil
        }
    }
}

/// The family's own row, which shows or hides its models under it.
struct ModelFamilyRow: View {
    let family: ModelFamily
    @Binding var isOpen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { withAnimation(reduceMotion ? nil : DS.Motion.route) { isOpen.toggle() } } label: { label }
            .buttonStyle(.quiet)
            .help(isOpen ? "Hide these models" : "Show these models")
            .axLeaf("Models.Button.Family.\(family.id)")
    }

    private var label: some View {
        HStack(spacing: 14) {
            ModelEngineIcon(engineID: family.engineID)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: DS.Spacing.snug) {
                    Text(verbatim: family.title)
                        .font(DS.Font.bodyStrong)
                    Text(verbatim: AppFormat.integer(family.variants.count))
                        .font(DS.Font.secondaryDigits)
                        .foregroundStyle(DS.Color.secondaryText)
                }
                if let summary = family.summary {
                    Text(verbatim: summary)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: DS.Spacing.regular)
            Image(systemName: "chevron.right")
                .font(DS.Font.secondary.weight(.semibold))
                .foregroundStyle(DS.Color.secondaryText)
                .rotationEffect(.degrees(isOpen ? 90 : 0))
                .accessibilityHidden(true)
        }
        .padding(.vertical, DS.Spacing.hair)
    }
}

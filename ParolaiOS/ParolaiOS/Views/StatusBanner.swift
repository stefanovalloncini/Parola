import ParolaCore
import SwiftUI

enum StatusBannerCopy {
    static func text(for phase: TranscriptionCoordinator.Phase, name: String? = nil, bundle: Bundle = .main) -> String? {
        switch phase {
        case .idle, .recording:
            return nil
        case .downloadingModel(let name, let progress):
            return String(localized: "Downloading \(modelLabel(name)) · \(AppFormat.percent(progress))", bundle: bundle)
        case .finishing:
            return String(localized: "Finishing the recording…", bundle: bundle)
        case .loadingModel(let name):
            return String(localized: "Loading \(modelLabel(name))…", bundle: bundle)
        case .transcribing(let file):
            return String(localized: "Transcribing \(name ?? file.lastPathComponent)…", bundle: bundle)
        case .failed(let message):
            return message
        }
    }

    static func isError(for phase: TranscriptionCoordinator.Phase) -> Bool {
        if case .failed = phase { return true }
        return false
    }

    private static func modelLabel(_ id: String) -> String {
        ModelCatalog.variant(id: id)?.displayName ?? id
    }
}

struct StatusBanner: View {
    let phase: TranscriptionCoordinator.Phase
    var name: String?
    var dismiss: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let text = StatusBannerCopy.text(for: phase, name: name) {
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                let stacks = typeSize.isAccessibilitySize && StatusBannerCopy.isError(for: phase)
                let layout = stacks ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: DS.Spacing.regular))
                layout {
                    if StatusBannerCopy.isError(for: phase) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    } else if progress == nil {
                        ProgressView().controlSize(.small)
                    }
                    Text(text)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    if !stacks { Spacer(minLength: 0) }
                    if StatusBannerCopy.isError(for: phase), let dismiss {
                        Button("Dismiss", action: dismiss)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(DS.Color.accentInk)
                    }
                }
                if let progress {
                    ProgressView(value: progress).tint(DS.Color.accentFill)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .accessibilityElement(children: .combine)
            .padding(.horizontal, DS.Spacing.medium)
            .padding(.vertical, DS.Spacing.regular)
            .glassEffect(.regular, in: .rect(cornerRadius: DS.Radius.card))
            .padding(.horizontal, DS.Layout.screenMargin)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var progress: Double? {
        if case .downloadingModel(_, let fraction) = phase { fraction }
        else { nil }
    }
}

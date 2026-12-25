import SwiftUI

enum RecordAnywherePlace: String, Identifiable, CaseIterable {
    case actionButton
    case controlCenter
    case lockScreen

    var id: String { rawValue }

    /// iPad has no Action Button, and its Lock Screen takes widgets but no controls.
    static func places(for idiom: UIUserInterfaceIdiom) -> [RecordAnywherePlace] {
        idiom == .phone ? allCases : [.controlCenter]
    }

    var title: LocalizedStringKey {
        switch self {
        case .actionButton: "onboarding.done.anywhere.action.title"
        case .controlCenter: "onboarding.done.anywhere.control.title"
        case .lockScreen: "onboarding.done.anywhere.lock.title"
        }
    }

    var symbol: String {
        switch self {
        case .actionButton: "button.vertical.left.press"
        case .controlCenter: "switch.2"
        case .lockScreen: "lock.iphone"
        }
    }

    var steps: [LocalizedStringKey] {
        switch self {
        case .actionButton: ["onboarding.done.anywhere.action.1", "onboarding.done.anywhere.action.2", "onboarding.done.anywhere.pick"]
        case .controlCenter: ["onboarding.done.anywhere.control.1", "onboarding.done.anywhere.control.2", "onboarding.done.anywhere.pick"]
        case .lockScreen: ["onboarding.done.anywhere.lock.1", "onboarding.done.anywhere.lock.2"]
        }
    }

    #if DEBUG
    init?(preview: OnboardingPreview) {
        switch preview {
        case .actionButton: self = .actionButton
        case .controlCenter: self = .controlCenter
        case .lockScreen: self = .lockScreen
        default: return nil
        }
    }
    #endif
}

struct RecordAnywhereSheet: View {
    let place: RecordAnywherePlace

    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .subheadline) private var badge: CGFloat = 28
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(place.steps.indices, id: \.self) { index in
                        HStack(alignment: .top, spacing: 12) {
                            Text(verbatim: "\(index + 1)")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(DS.Color.accentInk)
                                .frame(width: badge, height: badge)
                                .background(Circle().fill(DS.Color.selectionWash))
                                .accessibilityHidden(true)
                            Text(place.steps[index])
                                .font(.body)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 3)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
            }
            .navigationTitle(Text(place.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: { dismiss() }) {
                        Text("Done")
                    }
                }
            }
        }
        .halfHeightSheet(detents: typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

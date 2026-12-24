import SwiftUI

/// The one empty-state layout every route uses: the system's, with pill actions, set above the middle where the eye lands.
struct EmptyStateView<Actions: View>: View {
    let systemImage: String
    let title: LocalizedStringKey?
    var message: LocalizedStringKey?
    /// A quieter second line, for what matters after the message.
    var note: LocalizedStringKey?
    @ViewBuilder let actions: Actions
    private let hasActions: Bool

    init(
        systemImage: String,
        title: LocalizedStringKey?,
        message: LocalizedStringKey? = nil,
        note: LocalizedStringKey? = nil,
        @ViewBuilder actions: () -> Actions
    ) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
        self.note = note
        self.actions = actions()
        self.hasActions = Actions.self != EmptyView.self
    }

    var body: some View {
        OpticalCentre {
            ContentUnavailableView {
                Label {
                    if let title {
                        Text(title)
                            .foregroundStyle(DS.Color.primaryText)
                    }
                } icon: {
                    Image(systemName: systemImage)
                        .foregroundStyle(DS.Color.secondaryText)
                        .accessibilityHidden(true)
                }
            } description: {
                if let message {
                    Text(message)
                        .foregroundStyle(DS.Color.secondaryText)
                }
                if let note {
                    Text(note)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.secondaryText)
                        .padding(.top, DS.Spacing.tight)
                }
            } actions: {
                if hasActions {
                    EmptyStateActions { actions }
                }
            }
        }
    }
}

/// One row while the actions fit in 420 pt, else stacked; Italian can run a pill past that.
private struct EmptyStateActions<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Spacing.small) { content }
            VStack(spacing: DS.Spacing.small) { content }
        }
        .frame(maxWidth: 420)
    }
}

/// Splits the free space around its content 2 : 3, so the block lands near 42 % down instead of at the middle.
struct OpticalCentre: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let natural = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? natural.width, height: proposal.height ?? natural.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let size = content.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let free = max(0, bounds.height - size.height)
        content.place(
            at: CGPoint(x: bounds.midX, y: bounds.minY + free * 2 / 5),
            anchor: .top,
            proposal: ProposedViewSize(width: bounds.width, height: size.height)
        )
    }
}

extension EmptyStateView where Actions == EmptyView {
    init(systemImage: String, title: LocalizedStringKey, message: LocalizedStringKey? = nil) {
        self.init(systemImage: systemImage, title: title, message: message) { EmptyView() }
    }
}

/// What a list says when its search or its filters leave nothing: at most one title, and a quiet way back when filters did it.
struct NoResultsView: View {
    /// The source key, so the casing rule can be asserted over it.
    static let title = "No Results"

    var systemImage = "magnifyingglass"
    /// Off where the page's own header already says nothing was found.
    var showsTitle = true
    var message: LocalizedStringKey?
    var clearFilters: (() -> Void)?

    var body: some View {
        EmptyStateView(systemImage: systemImage, title: showsTitle ? LocalizedStringKey(Self.title) : nil, message: message) {
            if let clearFilters {
                Button("Clear Filters", action: clearFilters)
                    .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                    .axLeaf("Button.ClearFilters")
            }
        }
    }
}

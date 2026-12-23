import SwiftUI

/// A group of rows in the inspector, drawn as Settings draws one: the well, with an inset hairline between rows.
struct InspectorWell<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        InspectorRows { content }
            .wellBackground()
    }
}

/// Rows with an inset hairline between them; a row that shows nothing takes no hairline.
struct InspectorRows<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id {
                        InspectorHairline()
                    }
                    row
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct InspectorHairline: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        DS.Palette.divider
            .frame(height: 1 / displayScale)
            .padding(.horizontal, DS.Spacing.regular)
            .accessibilityHidden(true)
    }
}

extension View {
    /// A row inside a well: Settings' side inset, room above and below wrapped text, and never shorter than a Settings row.
    func inspectorRow(vertical: CGFloat = DS.Spacing.snug) -> some View {
        padding(.vertical, vertical)
            .frame(maxWidth: .infinity, minHeight: DS.Layout.inspectorRowHeight, alignment: .leading)
            .padding(.horizontal, DS.Spacing.regular)
    }

    /// What a disclosure row opens, inside the same well under its row.
    func inspectorDisclosureContent() -> some View {
        padding(.horizontal, DS.Spacing.regular)
            .padding(.top, DS.Spacing.tight)
            .padding(.bottom, DS.Spacing.regular)
    }

    /// The pointer's fill on a row, kept clear of the well's rounded corners.
    func inspectorRowHover(_ isLit: Bool) -> some View {
        background(
            RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                .fill(isLit ? DS.Palette.surfaceHover : .clear)
                .padding(.horizontal, DS.Spacing.tight)
                .padding(.vertical, DS.Spacing.hair)
        )
    }
}

/// A row that is one target: its padding is part of what you click, and it lights under the pointer.
struct InspectorRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration)
    }

    private struct Chrome: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .inspectorRow()
                .contentShape(Rectangle())
                .inspectorRowHover(hovering || configuration.isPressed)
                .onHover { hovering = $0 }
                .rowStateAnimation(hovering)
        }
    }
}

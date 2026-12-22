import SwiftUI
import ParolaCore

struct LabelsSection: View {
    @Environment(AppModel.self) private var model
    @State private var draftLabel: String = ""
    @FocusState private var composerFocused: Bool

    private var entry: LibraryEntry? {
        guard let id = model.selectedEntryID else { return nil }
        return model.libraryEntry(id: id)
    }

    private var labels: [String] {
        guard let id = model.selectedEntryID else { return [] }
        return model.labels.labels(for: id)
    }

    var body: some View {
        if entry != nil {
            OverviewSection(title: Text("Labels")) {
                VStack(alignment: .leading, spacing: DS.Spacing.small) {
                    if !labels.isEmpty {
                        chipFlow
                    }
                    composer
                }
                .inspectorRow(vertical: DS.Spacing.small)
            }
            .onTranscriptReplaced { draftLabel = "" }
        }
    }

    private var chipFlow: some View {
        FlowLayout(spacing: 6) {
            ForEach(labels, id: \.self) { label in
                chip(label)
            }
        }
    }

    private func chip(_ label: String) -> some View {
        LabelChip(title: label, tint: model.labels.tint(of: label)) { remove(label) }
    }

    private var composer: some View {
        HStack(spacing: 6) {
            TextField("Add label", text: $draftLabel)
                .textFieldStyle(.plain)
                .focused($composerFocused)
                .compactFieldChrome(focused: composerFocused)
                .onSubmit(addDraft)
                .axLeaf("Labels.TextField.AddLabel")
            if !model.labels.allKnownLabels.isEmpty {
                Menu {
                    ForEach(model.labels.allKnownLabels, id: \.self) { suggestion in
                        Button { add(suggestion) } label: { LabelMenuTitle(suggestion, tint: model.labels.tint(of: suggestion)) }
                    }
                } label: {
                    Image(systemName: "tag")
                }
                .menuStyle(.button)
                .buttonStyle(DSIconChipButtonStyle(side: 24))
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Add label")
                .axLeaf("Labels.Menu.Suggestions")
            }
        }
    }

    private func addDraft() {
        add(draftLabel)
        draftLabel = ""
    }

    private func add(_ label: String) {
        guard let entry else { return }
        model.labels.addLabel(label, to: entry.id)
    }

    private func remove(_ label: String) {
        guard let entry else { return }
        model.labels.removeLabel(label, from: entry.id)
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? x, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private extension View {
    /// `fieldChrome` at the inspector's 24 pt control height.
    func compactFieldChrome(focused: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
        return padding(.horizontal, DS.Spacing.small)
            .frame(height: 24)
            .background(shape.fill(DS.Palette.fieldFill))
            .overlay(shape.strokeBorder(focused ? DS.Color.accent : DS.Palette.divider, lineWidth: focused ? 2 : 1))
    }
}

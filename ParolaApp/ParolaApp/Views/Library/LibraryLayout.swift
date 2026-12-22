import SwiftUI

/// How the Library's browse page lays out its entries: rows, or cards in a grid.
enum LibraryLayout: String, CaseIterable, Identifiable {
    case list
    case grid

    var id: String { rawValue }

    /// The source key, so the header's segment and VoiceOver can share it.
    var title: String {
        switch self {
        case .list: "List"
        case .grid: "Grid"
        }
    }

    /// The View menu's item, as the Finder names its own.
    var menuTitle: String {
        switch self {
        case .list: "as List"
        case .grid: "as Grid"
        }
    }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .grid: "square.grid.2x2"
        }
    }
}

/// The Library header's List | Grid choice. Drawn in SwiftUI, as the Dictations picker is: a system segmented control in this header hung the app under an accessibility client.
struct LibraryLayoutPicker: View {
    let model: AppModel
    var offersTip = true

    var body: some View {
        HStack(spacing: 1) {
            ForEach(LibraryLayout.allCases) { layout in
                segment(layout)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous).fill(DS.Palette.pillFill))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Layout")
        .axLeaf("Picker.LibraryLayout")
        .tip(.libraryGrid, when: offersTip && model.settings.libraryLayout == .list, used: model.settings.libraryLayout == .grid, arrowEdge: .bottom)
    }

    private func segment(_ layout: LibraryLayout) -> some View {
        let selected = model.settings.libraryLayout == layout
        return Button { model.settings.libraryLayout = layout } label: {
            Image(systemName: layout.symbol)
                .font(DS.Font.secondary)
                .foregroundStyle(selected ? DS.Color.primaryText : DS.Color.secondaryText)
                .frame(width: 26, height: 18)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(DS.Palette.page)
                            .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle(reach: .zero, isChosen: selected))
        .help(LocalizedStringKey(layout.title))
        .accessibilityLabel(Text(LocalizedStringKey(layout.title)))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .axLeaf("Button.Layout.\(layout.rawValue.capitalized)")
    }
}

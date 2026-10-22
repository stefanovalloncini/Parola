import SwiftUI
import ParolaCore

struct EntryViewerSearchBar: View {
    @Bindable var find: TranscriptFinder

    @FocusState private var queryFocused: Bool

    var body: some View {
        HStack(spacing: DS.Spacing.regular) {
            BarPill {
                Image(systemName: "magnifyingglass")
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.secondaryText)
                TextField("Find", text: $find.query)
                    .textFieldStyle(.plain)
                    .focused($queryFocused)
                    .onSubmit { find.next() }
                    .axLeaf("TextField.Search")
                if !find.query.isEmpty {
                    Text(verbatim: matchSummary)
                        .font(DS.Font.mono)
                        .foregroundStyle(DS.Color.secondaryText)
                        .padding(.trailing, DS.Spacing.hair)
                }
            }

            HStack(spacing: 0) {
                Button { find.previous() } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(GlyphButtonStyle(tinted: true))
                .disabled(find.matches.isEmpty)
                .help("Previous match")
                .accessibilityLabel("Previous match")
                .axLeaf("Button.PreviousMatch")

                Button { find.next() } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(GlyphButtonStyle(tinted: true))
                .disabled(find.matches.isEmpty)
                .help("Next match")
                .accessibilityLabel("Next match")
                .axLeaf("Button.NextMatch")
            }

            Button { find.toggle() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(DS.Font.heading)
                    .foregroundStyle(DS.Color.secondaryText)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.escape, modifiers: [])
            .help("Close find")
            .accessibilityLabel("Close find")
            .axLeaf("Button.CloseSearch")
        }
        .padding(.horizontal, DS.Spacing.regular)
        .padding(.vertical, DS.Spacing.small)
        .task(id: find.focusRequests) { await $queryFocused.request() }
    }

    private var matchSummary: String {
        if find.matches.isEmpty { return String(localized: "No matches") }
        return String(localized: "\(find.currentMatchIndex + 1) of \(find.matches.count)")
    }
}

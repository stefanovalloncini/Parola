import SwiftUI
import ParolaCore

struct LanguageSearchList: View {
    struct NoLanguageRow {
        let title: String
        var subtitle: String?
        let symbol: String
    }

    let current: String?
    let scope: ParolaCore.SupportedLanguages
    let leading: [String]
    let noLanguage: NoLanguageRow?
    let modelName: String
    /// A language the model can't take is listed with a note and can still be picked; without this it isn't listed.
    let allowsUnsupported: Bool
    var searchLeaf = "LanguagePicker.TextField.Search"
    var focusesSearch = false
    let pick: (String?) -> Void
    @Binding var searchText: String

    var body: some View {
        VStack(spacing: 0) {
            SearchPill(text: $searchText, placeholder: "Search languages", leaf: searchLeaf, focusesOnAppear: focusesSearch)
                .padding(.horizontal, DS.Spacing.small)
                .padding(.top, DS.Spacing.tight)
                .padding(.bottom, DS.Spacing.snug)
            if let noLanguage {
                PillPopoverRow(
                    title: noLanguage.title,
                    subtitle: noLanguage.subtitle,
                    isSelected: current == nil,
                    leading: .symbol(noLanguage.symbol, tint: DS.Color.accent),
                    minHeight: PillPopoverRow.twoLineHeight,
                    action: { pick(nil) }
                )
                Divider()
                    .padding(.horizontal, DS.Spacing.small)
                    .padding(.vertical, DS.Spacing.tight)
            }
            PillPopoverList {
                let sections = LanguageChoices.sections(
                    scope: scope,
                    leading: allowsUnsupported ? leading : leading.filter(scope.allows),
                    query: searchText,
                    name: SupportedLanguages.displayName(for:)
                )
                if sections.top.isEmpty, sections.rest.isEmpty {
                    Text("No languages match")
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.secondaryText)
                        .padding(.horizontal, DS.Spacing.regular)
                        .padding(.vertical, DS.Spacing.small)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(sections.top, id: \.self) { code in row(code) }
                if !sections.top.isEmpty, !sections.rest.isEmpty {
                    Divider()
                        .padding(.horizontal, DS.Spacing.small)
                        .padding(.vertical, DS.Spacing.tight)
                }
                ForEach(sections.rest, id: \.self) { code in row(code) }
            }
        }
        .padding(.horizontal, DS.Spacing.snug)
    }

    private func row(_ code: String) -> some View {
        let note = LanguagePickerPopover.supportNote(for: code, scope: scope, modelName: modelName)
        return PillPopoverRow(
            title: SupportedLanguages.displayName(for: code),
            subtitle: note ?? SupportedLanguages.endonym(for: code),
            subtitleTint: note == nil ? nil : DS.Color.warningText,
            isSelected: code == current,
            isDimmed: note != nil,
            leading: .monogram(code.uppercased()),
            minHeight: PillPopoverRow.twoLineHeight,
            action: { pick(code) }
        )
    }
}

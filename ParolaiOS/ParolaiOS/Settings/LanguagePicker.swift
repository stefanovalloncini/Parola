import SwiftUI

struct LanguageOption: Hashable, Identifiable, Sendable {
    let code: String?
    let labelKey: String
    var id: String { code ?? "auto" }
    var label: LocalizedStringKey { LocalizedStringKey(labelKey) }
}

enum LanguageCatalog {
    static let auto = LanguageOption(code: nil, labelKey: "language.auto")

    static let common: [LanguageOption] = [
        LanguageOption(code: "en", labelKey: "language.en"),
        LanguageOption(code: "it", labelKey: "language.it"),
        LanguageOption(code: "es", labelKey: "language.es"),
        LanguageOption(code: "fr", labelKey: "language.fr"),
        LanguageOption(code: "de", labelKey: "language.de"),
        LanguageOption(code: "pt", labelKey: "language.pt")
    ]

    static let extended: [LanguageOption] = common + [
        LanguageOption(code: "nl", labelKey: "language.nl"),
        LanguageOption(code: "ru", labelKey: "language.ru"),
        LanguageOption(code: "pl", labelKey: "language.pl"),
        LanguageOption(code: "sv", labelKey: "language.sv"),
        LanguageOption(code: "tr", labelKey: "language.tr"),
        LanguageOption(code: "ar", labelKey: "language.ar"),
        LanguageOption(code: "ja", labelKey: "language.ja"),
        LanguageOption(code: "zh", labelKey: "language.zh"),
        LanguageOption(code: "ko", labelKey: "language.ko"),
        LanguageOption(code: "hi", labelKey: "language.hi")
    ]

    /// By name, with the languages this device is set to on top.
    static func listed(_ options: [LanguageOption], preferred: [String] = Locale.preferredLanguages) -> [LanguageOption] {
        let own = preferred.compactMap { Locale(identifier: $0).language.languageCode?.identifier }
        func place(_ option: LanguageOption) -> Int { option.code.flatMap(own.firstIndex) ?? own.count }
        return options.sorted {
            let (left, right) = (place($0), place($1))
            return left == right ? displayName(for: $0).localizedStandardCompare(displayName(for: $1)) == .orderedAscending : left < right
        }
    }

    static func label(for code: String?) -> LocalizedStringKey {
        if code == nil { return auto.label }
        return extended.first(where: { $0.code == code })?.label ?? LocalizedStringKey("language.unknown")
    }

    static func displayName(for option: LanguageOption) -> String {
        String(localized: String.LocalizationValue(option.labelKey))
    }

    static func matches(_ option: LanguageOption, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let needle = trimmed.lowercased()
        if displayName(for: option).lowercased().contains(needle) { return true }
        if let code = option.code, code.lowercased().contains(needle) { return true }
        return false
    }
}

struct LanguagePicker: View {
    @Binding var selection: String?
    let compact: Bool
    @State private var showingFullList = false
    @State private var query = ""

    var body: some View {
        if compact {
            compactPicker
        } else {
            fullList
        }
    }

    private var filteredCommon: [LanguageOption] {
        LanguageCatalog.listed(LanguageCatalog.common).filter { LanguageCatalog.matches($0, query: query) }
    }

    private var filteredOther: [LanguageOption] {
        let commonCodes = Set(LanguageCatalog.common.compactMap(\.code))
        return LanguageCatalog.listed(LanguageCatalog.extended)
            .filter { option in
                guard let code = option.code else { return false }
                return !commonCodes.contains(code)
            }
            .filter { LanguageCatalog.matches($0, query: query) }
    }

    private var hasQuery: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var compactPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            optionRow(LanguageCatalog.auto)
            ForEach(LanguageCatalog.listed(LanguageCatalog.common)) { option in
                optionRow(option)
            }
            Button {
                showingFullList = true
            } label: {
                HStack {
                    Text("language.more")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 14)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
            }
            .buttonStyle(.plain)
        }
        .sheet(isPresented: $showingFullList) {
            NavigationStack {
                fullList
                    .navigationTitle(Text("language.choose"))
                    .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    private var fullList: some View {
        let common = filteredCommon
        let other = filteredOther
        return List {
            if !hasQuery {
                Section { fullListRow(LanguageCatalog.auto) }
            }
            if !common.isEmpty {
                Section {
                    ForEach(common) { fullListRow($0) }
                } header: {
                    if !other.isEmpty { Text("language.section.common") }
                }
            }
            if !other.isEmpty {
                Section {
                    ForEach(other) { fullListRow($0) }
                } header: {
                    Text("language.section.more")
                }
            }
            if hasQuery && common.isEmpty && other.isEmpty {
                Section {
                    ContentUnavailableView.search(text: query)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: Text("language.search.prompt"))
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
    }

    private func optionRow(_ option: LanguageOption) -> some View {
        Button {
            selection = option.code
        } label: {
            HStack {
                Text(option.label)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer()
                if option.code == selection {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(DS.Color.accentInk)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(option.code == selection ? DS.Color.selectionWash : Color(.secondarySystemBackground))
            )
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: selection)
    }

    private func fullListRow(_ option: LanguageOption) -> some View {
        Button {
            selection = option.code
        } label: {
            HStack {
                Text(option.label)
                Spacer()
                if option.code == selection {
                    Image(systemName: "checkmark")
                        .foregroundStyle(DS.Color.accentInk)
                }
            }
        }
        .foregroundStyle(.primary)
    }
}

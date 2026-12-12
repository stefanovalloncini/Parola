import os
import SwiftUI
import ParolaCore
import ParolaDictation

struct WordsPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @State private var query = WordListQuery()
    @State private var selection: FindReplaceRule.ID?
    @State private var pastedList: PastedList?
    @State private var pastedAppliesTo: FindReplaceRule.AppliesTo = .both
    @State private var addedNotice: (count: Int, total: Int)?

    var body: some View {
        let visible = query.arrange(model.ruleLists.wordRules)
        @Bindable var settings = model.settings
        return SettingsForm {
            if model.features.isEnabled(.dictation) {
                SettingsSection {
                    SettingRow("Use in dictation",
                               description: "When off, dictated text goes in without the word list. Transcripts still use it, and each entry keeps its own switch.") {
                        Toggle("", isOn: $settings.dictationCorrectionsEnabled).labelsHidden()
                            .axLeaf("Words.Toggle.Dictation")
                    }
                    SettingRow("Learn from my fixes",
                               description: "When you change a misheard word right after dictating it, the pair joins the list as Learned. A notice offers Undo.") {
                        Toggle("", isOn: $settings.learnsFromFixes).labelsHidden()
                            .axLeaf("Words.Toggle.LearnFromFixes")
                    }
                }
            }
            Section {
                HStack {
                    Button("Paste a List…") { pastedList = .fromClipboard() }
                        .help("Add several words at once, one per line.")
                        .axLeaf("Words.Button.PasteList")
                    if let addedNotice, addedNotice.total == model.ruleLists.wordRules.count {
                        Text("Words added: \(addedNotice.count)")
                            .foregroundStyle(.secondary)
                            .axLeaf("Words.Text.AddedCount")
                    }
                }
            }
            Section {
                if model.ruleLists.wordRules.isEmpty {
                    InlineEmptyText("No words yet")
                } else if visible.isEmpty {
                    InlineEmptyText("No words match.")
                } else {
                    WordColumnTitles()
                    RuleListRows(
                        visible, selection: $selection, leaf: "Words.Row", label: { "\($0.find) → \($0.replace)" },
                        removeLabel: "Remove Word", onRemove: remove,
                        onMove: query.narrowsTheList ? nil : { model.ruleLists.moveWordRules(fromOffsets: $0, toOffset: $1) }
                    ) { rule in
                        if let binding = binding(for: rule.id) {
                            WordRuleRow(rule: binding)
                        }
                    }
                }
                RuleListBar(
                    leafPrefix: "Words", addLabel: "Add Word", removeLabel: "Remove Word",
                    canRemove: visible.contains { $0.id == selection },
                    onAdd: add, onRemove: removeSelected
                ) {
                    Menu("Import Pack") {
                        Button("Tech Terms (English)") { model.ruleLists.importBundledTermPack(named: "tech-terms-en") }
                            .axLeaf("Words.MenuItem.PackTechTermsEn")
                        Button("Termini tecnici (Italiano)") { model.ruleLists.importBundledTermPack(named: "tech-terms-it") }
                            .axLeaf("Words.MenuItem.PackTechTermsIt")
                        Divider()
                        Button("Import from File…") { model.ruleLists.presentTermPackImporter() }
                            .axLeaf("Words.MenuItem.ImportFromFile")
                    }
                    .axLeaf("Words.Menu.ImportPack")
                    Button("Export Pack") { model.ruleLists.presentTermPackExporter() }
                        .disabled(model.ruleLists.wordRules.isEmpty)
                        .axLeaf("Words.MenuItem.ExportPack")
                }
            } header: {
                if query.showsToolbar(ruleCount: model.ruleLists.wordRules.count) {
                    WordListToolbar(query: $query)
                }
            }

            SettingHelper(text: Self.note(dictation: model.features.isEnabled(.dictation)))
            ResetPaneButton(scope: .words)
        }
        .onAppear { model.ruleLists.saveWordRuleHits() }
        .sheet(item: $pastedList) { list in
            PasteListSheet(
                text: list.text,
                instructions: "One entry per line, as heard → written. A tab, a comma, = or -> between the two also works.",
                addTitle: "Add Words", leaf: "Words",
                summary: { Self.pasteSummary(CorrectionList($0, words: model.ruleLists.wordRules)) },
                canAdd: { !CorrectionList($0, words: model.ruleLists.wordRules).pairs.isEmpty },
                accessory: AnyView(
                    Picker("Applies to", selection: $pastedAppliesTo) {
                        ForEach(FindReplaceRule.AppliesTo.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .fixedSize()
                    .axLeaf("Words.Picker.PasteAppliesTo")
                )
            ) { text in
                pastedList = nil
                let added = model.ruleLists.addWords(fromList: text, appliesTo: pastedAppliesTo, undoManager: undoManager)
                addedNotice = (added, model.ruleLists.wordRules.count)
            } cancel: {
                pastedList = nil
            }
        }
        .alert(
            model.ruleLists.pendingRuleImport?.title ?? "",
            isPresented: Binding(
                get: { model.ruleLists.pendingRuleImport != nil },
                set: { if !$0 { model.ruleLists.cancelRuleImport() } }
            ),
            presenting: model.ruleLists.pendingRuleImport
        ) { pending in
            if pending.newRuleCount > 0 {
                Button("Import") { model.ruleLists.confirmRuleImport() }
                    .axLeaf("Words.Button.ImportConfirm")
                Button("Cancel", role: .cancel) { model.ruleLists.cancelRuleImport() }
                    .axLeaf("Words.Button.ImportCancel")
            } else {
                Button("OK", role: .cancel) { model.ruleLists.cancelRuleImport() }
                    .axLeaf("Words.Button.ImportOK")
            }
        } message: { pending in
            Text(verbatim: pending.message)
        }
    }

    /// Without dictation only transcripts use the list, and nothing goes to a speech model.
    static func note(dictation: Bool) -> LocalizedStringKey {
        dictation
            ? "Entries run top to bottom, on dictated text, on transcripts or on both. Dictation entries and starred ones also go to the speech model as vocabulary, so it hears those words right more often. Used counts how many times an entry changed text."
            : "Entries run top to bottom on each new transcript. Used counts how many times an entry changed text."
    }

    static func pasteSummary(_ list: CorrectionList, bundle: Bundle = .main) -> [String] {
        let adding = String(localized: "\(list.pairs.count) words to add", bundle: bundle)
        guard list.skipped > 0 else { return [adding] }
        var reasons: [String] = []
        if list.emptySide > 0 { reasons.append(String(localized: "\(list.emptySide) with an empty side", bundle: bundle)) }
        if list.alreadyThere > 0 { reasons.append(String(localized: "\(list.alreadyThere) already in the list", bundle: bundle)) }
        let skipped = String(localized: "\(list.skipped) lines skipped", bundle: bundle)
        return [adding, skipped + ": " + reasons.joined(separator: ", ")]
    }

    private func add() {
        query.showNewRule()
        let rule = FindReplaceRule(find: "", replace: "")
        model.ruleLists.wordRules.append(rule)
        selection = rule.id
    }

    private func removeSelected() {
        guard let selection else { return }
        remove(selection)
    }

    private func remove(_ id: FindReplaceRule.ID) {
        model.ruleLists.removeRule(id, from: \.wordRules, undoManager: undoManager, actionName: String(localized: "Remove Word"))
        if selection == id { selection = nil }
    }

    // Resolved by id on every access: an index captured at render time can go stale
    // when a row is deleted before a pending write lands.
    private func binding(for id: FindReplaceRule.ID) -> Binding<FindReplaceRule>? {
        guard let current = model.ruleLists.wordRules.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { model.ruleLists.wordRules.first(where: { $0.id == id }) ?? current },
            set: { newValue in
                guard let idx = model.ruleLists.wordRules.firstIndex(where: { $0.id == id }) else { return }
                model.ruleLists.wordRules[idx] = newValue
            }
        )
    }
}

extension FindReplaceRule.AppliesTo {
    var title: LocalizedStringKey {
        switch self {
        case .dictation: return "Dictation"
        case .transcripts: return "Transcripts"
        case .both: return "Both"
        }
    }
}

extension FindReplaceRule {
    static func isEffectivelyEnabled(_ rule: FindReplaceRule) -> Bool {
        let trimmed = rule.find.trimmingCharacters(in: .whitespacesAndNewlines)
        guard rule.enabled, !trimmed.isEmpty else { return false }
        if rule.regex, !CompiledPatterns.shared.compiles(trimmed) { return false }
        return true
    }
}

enum WordListSort: CaseIterable {
    case original, name, mostUsed, newest

    var title: LocalizedStringKey {
        switch self {
        case .original: return "Original Order"
        case .name: return "Name"
        case .mostUsed: return "Most Used"
        case .newest: return "Newest First"
        }
    }
}

/// The search, filters and sort the Words pane applies to its entries.
struct WordListQuery {
    var search = ""
    var filter: RuleEnabledFilter = .all
    var learnedOnly = false
    var starredOnly = false
    var sort: WordListSort = .original

    var narrowsTheList: Bool {
        !search.trimmingCharacters(in: .whitespaces).isEmpty || filter != .all || learnedOnly || starredOnly || sort != .original
    }

    func showsToolbar(ruleCount: Int) -> Bool {
        ruleCount >= RuleListQuery.toolbarThreshold || narrowsTheList
    }

    /// Search matches either side; every sort keeps ties in list order.
    func arrange(_ rules: [FindReplaceRule]) -> [FindReplaceRule] {
        let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
        let kept = rules.enumerated().filter { _, rule in
            filter.includes(FindReplaceRule.isEffectivelyEnabled(rule))
                && (!learnedOnly || rule.source == .learned)
                && (!starredOnly || rule.starred)
                && (needle.isEmpty || rule.find.lowercased().contains(needle) || rule.replace.lowercased().contains(needle))
        }
        let sorted: [(offset: Int, element: FindReplaceRule)]
        switch sort {
        case .original:
            sorted = kept
        case .name:
            sorted = kept.sorted { lhs, rhs in
                let order = lhs.element.find.localizedCaseInsensitiveCompare(rhs.element.find)
                return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
            }
        case .mostUsed:
            sorted = kept.sorted { lhs, rhs in
                lhs.element.hitCount == rhs.element.hitCount ? lhs.offset < rhs.offset : lhs.element.hitCount > rhs.element.hitCount
            }
        case .newest:
            sorted = kept.sorted { lhs, rhs in
                let l = lhs.element.created ?? .distantPast, r = rhs.element.created ?? .distantPast
                return l == r ? lhs.offset < rhs.offset : l > r
            }
        }
        return sorted.map(\.element)
    }

    /// A fresh entry starts empty, so a live search or a filter would hide it.
    mutating func showNewRule() {
        search = ""
        filter = .all
        learnedOnly = false
        starredOnly = false
    }
}

private struct WordListToolbar: View {
    @Binding var query: WordListQuery

    var body: some View {
        HStack(spacing: 8) {
            SearchPill(text: $query.search, placeholder: "Search words…", leaf: "Words.TextField.Search")
                .frame(maxWidth: 200)
            RuleEnabledFilterPicker(filter: $query.filter, leaf: "Words.Picker.Filter")
            Toggle("Learned", isOn: $query.learnedOnly)
                .toggleStyle(.button)
                .axLeaf("Words.Toggle.Learned")
            Toggle("Starred", isOn: $query.starredOnly)
                .toggleStyle(.button)
                .axLeaf("Words.Toggle.Starred")
            Spacer()
            RuleListSortMenu(leaf: "Words.Menu.Sort") {
                Picker("Sort", selection: $query.sort) {
                    ForEach(WordListSort.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
    }
}

private enum WordColumn {
    static let appliesTo: CGFloat = 116
    static let star: CGFloat = 22
    static let used: CGFloat = 40
}

/// The column names over the entries, laid out with the row's own controls held invisible so each name sits over its column.
private struct WordColumnTitles: View {
    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: .constant(false)).labelsHidden().hidden().accessibilityHidden(true)
            Text("Find").frame(maxWidth: .infinity, alignment: .leading)
            Text("→").hidden()
            Text("Replace").frame(maxWidth: .infinity, alignment: .leading)
            Text("Applies To").frame(width: WordColumn.appliesTo, alignment: .leading)
            Image(systemName: "star").frame(width: WordColumn.star)
                .accessibilityLabel(Text("Starred"))
            Text("Used").frame(width: WordColumn.used, alignment: .trailing)
        }
        .font(DS.Font.secondary)
        .foregroundStyle(DS.Color.secondaryText)
        .accessibilityElement(children: .combine)
    }
}

private struct WordRuleRow: View {
    @Binding var rule: FindReplaceRule

    @State private var cachedRegexError: String?

    private var canEnable: Bool {
        !rule.find.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && regexError == nil
    }

    private var regexError: String? {
        guard rule.regex else { return nil }
        let trimmed = rule.find.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return cachedRegexError
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { rule.enabled && canEnable },
            set: { if canEnable { rule.enabled = $0 } }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("Use this entry", isOn: enabledBinding)
                    .labelsHidden()
                    .disabled(!canEnable)
                    .axLeaf("Words.Toggle.RuleEnabled")
                TextField("find", text: $rule.find, prompt: Text("heard"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: .infinity)
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                            .strokeBorder(regexError == nil ? Color.clear : DS.Color.danger.opacity(0.8), lineWidth: 1)
                    )
                    .selectsRuleRowOnFocus()
                    .axLeaf("Words.TextField.Find")
                Text("→").foregroundStyle(DS.Color.secondaryText)
                TextField("replace with", text: $rule.replace, prompt: Text("written"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: .infinity)
                    .selectsRuleRowOnFocus()
                    .axLeaf("Words.TextField.Replace")
                Picker("Applies To", selection: $rule.appliesTo) {
                    ForEach(FindReplaceRule.AppliesTo.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: WordColumn.appliesTo)
                .axLeaf("Words.Picker.AppliesTo")
                Toggle(isOn: $rule.starred) {
                    Image(systemName: rule.starred ? "star.fill" : "star")
                        .foregroundStyle(rule.starred ? Color.yellow : DS.Color.secondaryText)
                }
                .toggleStyle(.button)
                .buttonStyle(.borderless)
                .frame(width: WordColumn.star)
                .help("Starred words go to the speech model first.")
                .accessibilityLabel(Text("Starred"))
                .axLeaf("Words.Toggle.Star")
                Text(rule.hitCount, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(DS.Color.secondaryText)
                    .frame(width: WordColumn.used, alignment: .trailing)
                    .help(lastHitHelp)
                    .accessibilityLabel(Text("Used \(rule.hitCount) times"))
                    .axLeaf("Words.Text.Used")
            }
            HStack(spacing: 16) {
                Toggle("Case-sensitive", isOn: $rule.caseSensitive).toggleStyle(.checkbox)
                    .axLeaf("Words.Toggle.CaseSensitive")
                Toggle("Whole words", isOn: Binding(get: { rule.wholeWord }, set: { rule.setWholeWord($0) }))
                    .toggleStyle(.checkbox)
                    .axLeaf("Words.Toggle.WholeWords")
                Toggle("Regex", isOn: Binding(get: { rule.regex }, set: { rule.setRegex($0) }))
                    .toggleStyle(.checkbox)
                    .axLeaf("Words.Toggle.Regex")
                if rule.source == .learned {
                    Text("Learned")
                        .foregroundStyle(DS.Color.secondaryText)
                        .axLeaf("Words.Text.Learned")
                }
            }
            .font(DS.Font.secondary)
            if let regexError {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(DS.Color.dangerText)
                    Text(regexError)
                        .foregroundStyle(DS.Color.dangerText)
                }
                .font(DS.Font.secondary)
            }
        }
        .onAppear { cachedRegexError = GlobalFindReplace.validate(rule) }
        .onChange(of: rule.find) { cachedRegexError = GlobalFindReplace.validate(rule) }
        .onChange(of: rule.caseSensitive) { cachedRegexError = GlobalFindReplace.validate(rule) }
        .onChange(of: rule.regex) { cachedRegexError = GlobalFindReplace.validate(rule) }
    }

    private var lastHitHelp: String {
        guard let lastHit = rule.lastHit else { return String(localized: "Not used yet") }
        return String(localized: "Last used \(lastHit.formatted(date: .abbreviated, time: .shortened))")
    }
}

/// Whether a pattern compiles, remembered so the rule list doesn't compile every regex again on each pass.
final class CompiledPatterns: Sendable {
    static let shared = CompiledPatterns()
    private static let limit = 256
    private let verdicts = OSAllocatedUnfairLock(initialState: [String: Bool]())
    private let compiled = OSAllocatedUnfairLock(initialState: 0)

    var compilations: Int { compiled.withLock { $0 } }

    func compiles(_ pattern: String) -> Bool {
        if let known = verdicts.withLock({ $0[pattern] }) { return known }
        compiled.withLock { $0 += 1 }
        let verdict = (try? NSRegularExpression(pattern: pattern)) != nil
        verdicts.withLock { table in
            if table.count >= Self.limit { table.removeAll() }
            table[pattern] = verdict
        }
        return verdict
    }
}

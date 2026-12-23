import SwiftUI
import ParolaCore

private struct AddedNotice {
    let count: Int
    let total: Int
}

struct IgnoredSegmentsPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @State private var query = RuleListQuery()
    @State private var selection: IgnoredSegmentRule.ID?
    @State private var addedNotice: AddedNotice?
    @State private var pastedList: PastedList?

    var body: some View {
        let displayed = displayedRules
        return SettingsForm {
            Section {
                HStack {
                    Button("Add Suggested Phrases") {
                        let added = model.ruleLists.addSuggestedIgnoredPhrases()
                        addedNotice = AddedNotice(count: added, total: model.ruleLists.ignoredSegmentRules.count)
                    }
                    .disabled(!hasMissingSuggestions)
                    .help(hasMissingSuggestions ? "" : String(localized: "Every suggested phrase is already in the list."))
                    .axLeaf("IgnoredSegments.Button.AddSuggested")
                    Button("Paste a List…") { pastedList = .fromClipboard() }
                    .help("Add several phrases at once, one per line.")
                    .axLeaf("IgnoredSegments.Button.PasteList")
                    if let addedNotice, addedNotice.total == model.ruleLists.ignoredSegmentRules.count {
                        Text("Phrases added: \(addedNotice.count)")
                            .foregroundStyle(.secondary)
                            .axLeaf("IgnoredSegments.Text.AddedCount")
                    }
                }
            }

            Section {
                if model.ruleLists.ignoredSegmentRules.isEmpty {
                    InlineEmptyText("No phrases yet", example: "For example, “uh”, when that is all a segment says.")
                } else if displayed.isEmpty {
                    InlineEmptyText("No matches")
                } else {
                    RuleListRows(
                        displayed, selection: $selection, leaf: "IgnoredSegments.Row", label: \.pattern,
                        removeLabel: "Remove Phrase", onRemove: remove
                    ) { rule in
                        if let binding = binding(for: rule.id) {
                            IgnoredRuleRow(rule: binding)
                        }
                    }
                }
                RuleListBar(
                    leafPrefix: "IgnoredSegments", addLabel: "Add Phrase", removeLabel: "Remove Phrase",
                    canRemove: displayed.contains { $0.id == selection },
                    onAdd: add, onRemove: removeSelected
                )
            } header: {
                if query.showsToolbar(ruleCount: model.ruleLists.ignoredSegmentRules.count) {
                    RuleListToolbar(query: $query, placeholder: "Search phrases…", leafPrefix: "IgnoredSegments")
                }
            }

            SettingHelper(text: "A segment is removed when its entire text equals a phrase in this list, ignoring case and punctuation around it. Speech models sometimes invent phrases like “Thanks for watching!” or “[Music]” over silence or music; the suggested phrases catch those. Applies to new transcriptions; saved transcripts don't change.")
            ResetPaneButton(scope: .ignoredSegments)
        }
        .sheet(item: $pastedList) { list in
            PasteListSheet(
                text: list.text, instructions: "One phrase per line. Blank lines and phrases already in the list are skipped.",
                addTitle: "Add Phrases", leaf: "Phrases"
            ) { text in
                pastedList = nil
                let added = model.ruleLists.addIgnoredPhrases(fromList: text)
                addedNotice = AddedNotice(count: added, total: model.ruleLists.ignoredSegmentRules.count)
            } cancel: {
                pastedList = nil
            }
        }
    }

    private var hasMissingSuggestions: Bool {
        !SuggestedIgnoredPhrases.missing(from: model.ruleLists.ignoredSegmentRules).isEmpty
    }

    private func add() {
        query.showNewRule()
        let rule = IgnoredSegmentRule(pattern: "")
        model.ruleLists.ignoredSegmentRules.append(rule)
        selection = rule.id
    }

    private func removeSelected() {
        guard let selection else { return }
        remove(selection)
    }

    private func remove(_ id: IgnoredSegmentRule.ID) {
        model.ruleLists.removeRule(id, from: \.ignoredSegmentRules, undoManager: undoManager, actionName: String(localized: "Remove Phrase"))
        if selection == id { selection = nil }
    }

    private var displayedRules: [IgnoredSegmentRule] {
        query.arrange(model.ruleLists.ignoredSegmentRules, fields: { [$0.pattern] }, isEnabled: IgnoredRuleRow.isEffectivelyEnabled)
    }

    // Resolved by id on every access: an index captured at render time can go stale
    // when a row is deleted before a pending write lands.
    private func binding(for id: IgnoredSegmentRule.ID) -> Binding<IgnoredSegmentRule>? {
        guard let current = model.ruleLists.ignoredSegmentRules.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { model.ruleLists.ignoredSegmentRules.first(where: { $0.id == id }) ?? current },
            set: { newValue in
                guard let idx = model.ruleLists.ignoredSegmentRules.firstIndex(where: { $0.id == id }) else { return }
                model.ruleLists.ignoredSegmentRules[idx] = newValue
            }
        )
    }
}

private struct IgnoredRuleRow: View {
    @Binding var rule: IgnoredSegmentRule

    private var canEnable: Bool {
        !rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func isEffectivelyEnabled(_ rule: IgnoredSegmentRule) -> Bool {
        rule.enabled && !rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { Self.isEffectivelyEnabled(rule) },
            set: { if canEnable { rule.enabled = $0 } }
        )
    }

    var body: some View {
        HStack(spacing: 10) {
            Toggle("Use this rule", isOn: enabledBinding)
                .labelsHidden()
                .disabled(!canEnable)
                .axLeaf("IgnoredSegments.Toggle.RuleEnabled")
            TextField("e.g. uh", text: $rule.pattern, prompt: Text("e.g. uh"))
                .labelsHidden()
                .ruleRowField(isEmpty: rule.pattern.isEmpty)
                .axLeaf("IgnoredSegments.TextField.Pattern")
        }
    }
}

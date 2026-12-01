import AppKit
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
                        let added = model.addSuggestedIgnoredPhrases()
                        addedNotice = AddedNotice(count: added, total: model.ignoredSegmentRules.count)
                    }
                    .disabled(!hasMissingSuggestions)
                    .help(hasMissingSuggestions ? "" : String(localized: "Every suggested phrase is already in the list."))
                    .axLeaf("IgnoredSegments.Button.AddSuggested")
                    Button("Paste a List…") {
                        pastedList = PastedList(text: PastedList.prefill(NSPasteboard.general.string(forType: .string) ?? ""))
                    }
                    .help("Add several phrases at once, one per line.")
                    .axLeaf("IgnoredSegments.Button.PasteList")
                    if let addedNotice, addedNotice.total == model.ignoredSegmentRules.count {
                        Text("Phrases added: \(addedNotice.count)")
                            .foregroundStyle(.secondary)
                            .axLeaf("IgnoredSegments.Text.AddedCount")
                    }
                }
            }

            Section {
                if model.ignoredSegmentRules.isEmpty {
                    InlineEmptyText("No patterns yet")
                } else if displayed.isEmpty {
                    InlineEmptyText("No matches")
                } else {
                    RuleListRows(
                        displayed, selection: $selection, leaf: "IgnoredSegments.Row", label: \.pattern,
                        removeLabel: "Remove Pattern", onRemove: remove
                    ) { rule in
                        if let binding = binding(for: rule.id) {
                            IgnoredRuleRow(rule: binding)
                        }
                    }
                }
                RuleListBar(
                    leafPrefix: "IgnoredSegments", addLabel: "Add Pattern", removeLabel: "Remove Pattern",
                    canRemove: displayed.contains { $0.id == selection },
                    onAdd: add, onRemove: removeSelected
                )
            } header: {
                if query.showsToolbar(ruleCount: model.ignoredSegmentRules.count) {
                    RuleListToolbar(query: $query, placeholder: "Search patterns…", leafPrefix: "IgnoredSegments")
                }
            }

            SettingHelper(text: "A segment is removed when its entire text equals a pattern, ignoring case and punctuation around it. Speech models sometimes invent phrases like “Thanks for watching!” or “[Music]” over silence or music; the suggested phrases catch those. Applies to new transcriptions; saved transcripts don't change.")
            ResetPaneButton(scope: .ignoredSegments)
        }
        .sheet(item: $pastedList) { list in
            PasteListSheet(text: list.text) { text in
                pastedList = nil
                let added = model.addIgnoredPhrases(fromList: text)
                addedNotice = AddedNotice(count: added, total: model.ignoredSegmentRules.count)
            } cancel: {
                pastedList = nil
            }
        }
    }

    private var hasMissingSuggestions: Bool {
        !SuggestedIgnoredPhrases.missing(from: model.ignoredSegmentRules).isEmpty
    }

    private func add() {
        query.showNewRule()
        let rule = IgnoredSegmentRule(pattern: "")
        model.ignoredSegmentRules.append(rule)
        selection = rule.id
    }

    private func removeSelected() {
        guard let selection else { return }
        remove(selection)
    }

    private func remove(_ id: IgnoredSegmentRule.ID) {
        model.removeRule(id, from: \.ignoredSegmentRules, undoManager: undoManager, actionName: String(localized: "Remove Pattern"))
        if selection == id { selection = nil }
    }

    private var displayedRules: [IgnoredSegmentRule] {
        query.arrange(model.ignoredSegmentRules, fields: { [$0.pattern] }, isEnabled: IgnoredRuleRow.isEffectivelyEnabled)
    }

    // Resolved by id on every access: an index captured at render time can go stale
    // when a row is deleted before a pending write lands.
    private func binding(for id: IgnoredSegmentRule.ID) -> Binding<IgnoredSegmentRule>? {
        guard let current = model.ignoredSegmentRules.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { model.ignoredSegmentRules.first(where: { $0.id == id }) ?? current },
            set: { newValue in
                guard let idx = model.ignoredSegmentRules.firstIndex(where: { $0.id == id }) else { return }
                model.ignoredSegmentRules[idx] = newValue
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
                .textFieldStyle(.roundedBorder)
                .selectsRuleRowOnFocus()
                .axLeaf("IgnoredSegments.TextField.Pattern")
        }
    }
}

struct PastedList: Identifiable {
    static let lineLimit = 500
    static let characterLimit = 32_000

    let id = UUID()
    let text: String

    static func prefill(_ clipboard: String) -> String {
        var kept: [Substring] = []
        var length = 0
        for line in clipboard.split(maxSplits: lineLimit, omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(lineLimit) {
            length += line.count + (kept.isEmpty ? 0 : 1)
            guard length <= characterLimit else { break }
            kept.append(line)
        }
        return kept.joined(separator: "\n")
    }
}

/// Paste a List…: the clipboard's text to check over first, one phrase per line.
private struct PasteListSheet: View {
    let add: (String) -> Void
    let cancel: () -> Void
    @State private var text: String

    init(text: String, add: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        _text = State(initialValue: text)
        self.add = add
        self.cancel = cancel
    }

    var body: some View {
        SheetFrame(title: "Paste a List", onClose: cancel) {
            VStack(alignment: .leading, spacing: DS.Spacing.small) {
                Text("One phrase per line. Blank lines and phrases already in the list are skipped.")
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $text)
                    .font(DS.Font.body)
                    .frame(height: 180)
                    .axLeaf("TextEditor.Phrases")
            }
            .padding(DS.Spacing.regular)
        } footer: {
            HStack(spacing: DS.Spacing.small) {
                Spacer(minLength: DS.Spacing.small)
                Button("Cancel", action: cancel)
                    .sheetSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                    .axLeaf("Button.Cancel")
                Button("Add Phrases") { add(text) }
                    .sheetPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .axLeaf("Button.AddPhrases")
            }
        }
        .sheetSize(width: 420, minHeight: 0)
        .footerHasCancel()
        .axBranch("PasteList")
    }
}

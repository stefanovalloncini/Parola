import AppKit
import SwiftUI
import ParolaCore
import ParolaDictation

struct SnippetsPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager
    @State private var query = RuleListQuery()
    @State private var selection: Snippet.ID?

    var body: some View {
        let visible = visibleSnippets
        return SettingsForm {
            Section {
                if model.ruleLists.snippets.isEmpty {
                    InlineEmptyText("No snippets yet", example: "For example, say “my address” and Parola writes the whole address.")
                } else if visible.isEmpty {
                    InlineEmptyText("No snippets match.")
                } else {
                    RuleListRows(
                        visible, selection: $selection, leaf: "Snippets.Row", label: { "\($0.trigger) → \($0.replacement)" },
                        removeLabel: "Remove Snippet", onRemove: remove
                    ) { snippet in
                        if let binding = binding(for: snippet.id) {
                            SnippetRow(snippet: binding, isChosen: selection == snippet.id)
                        }
                    }
                }
                RuleListBar(
                    leafPrefix: "Snippets", addLabel: "Add Snippet", removeLabel: "Remove Snippet",
                    canRemove: visible.contains { $0.id == selection },
                    onAdd: add, onRemove: removeSelected
                ) {
                    Button("Import…") { Task { await model.ruleLists.importSnippetsFromFile() } }
                        .axLeaf("Snippets.MenuItem.Import")
                    Button("Export…") { Task { await model.ruleLists.exportSnippetsToFile() } }
                        .disabled(model.ruleLists.snippets.isEmpty)
                        .axLeaf("Snippets.MenuItem.Export")
                }
            } header: {
                if query.showsToolbar(ruleCount: model.ruleLists.snippets.count) {
                    RuleListToolbar(query: $query, placeholder: "Search snippets…", leafPrefix: "Snippets")
                }
            } footer: {
                Text("Say the trigger while you dictate and its text goes in, exactly as written here.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ResetPaneButton(scope: .snippets)
        }
    }

    private func add() {
        query.showNewRule()
        let snippet = Snippet(trigger: "", replacement: "")
        model.ruleLists.snippets.append(snippet)
        selection = snippet.id
    }

    private func removeSelected() {
        guard let selection else { return }
        remove(selection)
    }

    private func remove(_ id: Snippet.ID) {
        model.ruleLists.removeRule(id, from: \.snippets, undoManager: undoManager, actionName: String(localized: "Remove Snippet"))
        if selection == id { selection = nil }
    }

    private var visibleSnippets: [Snippet] {
        query.arrange(model.ruleLists.snippets, fields: { [$0.trigger, $0.replacement] }, isEnabled: SnippetRow.isEffectivelyEnabled)
    }

    // Resolved by id on every access: an index captured at render time can go stale
    // when a row is deleted before a pending write lands.
    private func binding(for id: Snippet.ID) -> Binding<Snippet>? {
        guard let current = model.ruleLists.snippets.first(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { model.ruleLists.snippets.first(where: { $0.id == id }) ?? current },
            set: { newValue in
                guard let idx = model.ruleLists.snippets.firstIndex(where: { $0.id == id }) else { return }
                model.ruleLists.snippets[idx] = newValue
            }
        )
    }
}

private struct SnippetRow: View {
    @Binding var snippet: Snippet
    let isChosen: Bool
    @FocusState private var isEditing: Bool

    private var canEnable: Bool {
        !snippet.trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func isEffectivelyEnabled(_ snippet: Snippet) -> Bool {
        snippet.enabled && !snippet.trigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { Self.isEffectivelyEnabled(snippet) },
            set: { if canEnable { snippet.enabled = $0 } }
        )
    }

    var body: some View {
        HStack(alignment: isEditing ? .firstTextBaseline : .center, spacing: 8) {
            Toggle("Use this snippet", isOn: enabledBinding)
                .labelsHidden()
                .disabled(!canEnable)
                .axLeaf("Snippets.Toggle.SnippetEnabled")
            TextField("trigger phrase", text: $snippet.trigger, prompt: Text("trigger phrase"))
                .labelsHidden()
                .ruleRowField(isEmpty: snippet.trigger.isEmpty)
                .frame(maxWidth: 200)
                .axLeaf("Snippets.TextField.Trigger")
            Text("→").foregroundStyle(DS.Color.secondaryText)
            TextField("replacement", text: $snippet.replacement, prompt: Text("replacement"), axis: .vertical)
                .labelsHidden()
                .lineLimit(isEditing ? 1...8 : 1...1)
                .focused($isEditing)
                .onKeyPress(.return, action: breakLine)
                .ruleRowField(isEmpty: snippet.replacement.isEmpty)
                .help(Text(verbatim: snippet.replacement.contains("\n") ? snippet.replacement : ""))
                .axLeaf("Snippets.TextField.Replacement")
            if isChosen { insertMenu }
        }
    }

    private var insertMenu: some View {
        Menu { variables } label: {
            HStack(spacing: DS.Spacing.tight) {
                Text("Insert")
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.quiet)
        .fixedSize()
        .foregroundStyle(DS.Color.secondaryText)
        .help("Insert text that is filled in as you dictate, such as the date")
        .accessibilityRepresentation { Menu("Insert") { variables } }
        .axLeaf("Snippets.Menu.Insert")
    }

    private var variables: some View {
        ForEach(SnippetVariable.allCases, id: \.self) { variable in
            Button(variable.title) { insert(variable.token) }
                .axLeaf("Snippets.MenuItem.Variable")
        }
    }

    private var editor: NSTextView? {
        isEditing ? NSApp.keyWindow?.firstResponder as? NSTextView : nil
    }

    /// Return would leave the field with its text selected, for the next letter to replace.
    private func breakLine() -> KeyPress.Result {
        guard let editor, !editor.hasMarkedText() else { return .ignored }
        editor.insertNewlineIgnoringFieldEditor(nil)
        return .handled
    }

    /// At the cursor, or at the end when the field isn't being edited.
    private func insert(_ token: String) {
        if let editor {
            editor.insertText(token, replacementRange: editor.selectedRange())
        } else {
            snippet.replacement += token
        }
    }
}

extension SnippetVariable {
    var title: String {
        switch self {
        case .date: String(localized: "Date")
        case .time: String(localized: "Time of day")
        case .isoDate: String(localized: "Date as 2026-12-31")
        case .clipboard: String(localized: "Clipboard")
        case .selection: String(localized: "Selected text")
        case .app: String(localized: "App name")
        case .name: String(localized: "Your name")
        case .firstName: String(localized: "Your first name")
        }
    }
}

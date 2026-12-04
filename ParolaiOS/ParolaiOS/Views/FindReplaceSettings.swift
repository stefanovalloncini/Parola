import SwiftUI
import ParolaCore

struct FindReplaceSettings: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var filter: RuleFilter = .all

    private var showsControls: Bool { model.findReplaceRules.count >= RuleList.controlsThreshold }

    private var visibleRuleIDs: Set<FindReplaceRule.ID> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return Set(
            model.findReplaceRules
                .filter { matches($0, query: trimmed) }
                .map(\.id)
        )
    }

    private func matches(_ rule: FindReplaceRule, query: String) -> Bool {
        guard filter.matches(enabled: rule.enabled, isRegex: rule.regex) else { return false }
        guard !query.isEmpty else { return true }
        return rule.find.localizedCaseInsensitiveContains(query)
            || rule.replace.localizedCaseInsensitiveContains(query)
    }

    var body: some View {
        @Bindable var model = model
        let visible = visibleRuleIDs
        return List {
            Section {
                if visible.isEmpty && !model.findReplaceRules.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach($model.findReplaceRules) { $rule in
                        if visible.contains(rule.id) {
                            NavigationLink {
                                FindReplaceRuleEditor(rule: $rule) {
                                    model.findReplaceRules.removeAll { $0.id == rule.id }
                                }
                            } label: {
                                FindReplaceRuleSummary(rule: $rule)
                            }
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { model.findReplaceRules[$0].id }
                        model.findReplaceRules.removeAll { ids.contains($0.id) }
                    }
                }
                Button {
                    model.findReplaceRules.append(FindReplaceRule(find: "", replace: ""))
                } label: {
                    Label("Add Rule", systemImage: "plus.circle.fill")
                        .foregroundStyle(DS.Color.accentInk)
                }
            } header: {
                Text("Substitutions")
            } footer: {
                Text("Applied to every new transcript before it’s saved.")
            }
        }
        .tint(DS.Color.accentFill)
        .searchable(when: showsControls, text: $query, prompt: "Search rules")
        .toolbar {
            if showsControls {
                ToolbarItem(placement: .topBarTrailing) { RuleFilterMenu(filter: $filter, includesRegex: true) }
            }
        }
    }
}

private struct RegexCheck: ViewModifier {
    let rule: FindReplaceRule
    @Binding var error: String?

    func body(content: Content) -> some View {
        content
            .onAppear { error = GlobalFindReplace.validate(rule) }
            .onChange(of: rule.find) { _, _ in error = GlobalFindReplace.validate(rule) }
            .onChange(of: rule.regex) { _, _ in error = GlobalFindReplace.validate(rule) }
    }
}

private extension FindReplaceRule {
    var canEnable: Bool { !find.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

private struct FindReplaceRuleSummary: View {
    @Binding var rule: FindReplaceRule
    @State private var regexError: String?

    private var shownError: String? { rule.regex && rule.canEnable ? regexError : nil }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { rule.enabled && rule.canEnable && shownError == nil },
            set: { if rule.canEnable, shownError == nil { rule.enabled = $0 } }
        )
    }

    var body: some View {
        HStack(spacing: DS.Spacing.regular) {
            Text(rule.canEnable ? "\(rule.find) → \(rule.replace)" : String(localized: "New rule"))
                .font(.body)
                .foregroundStyle(enabledBinding.wrappedValue ? Color.primary : Color.secondary)
                .lineLimit(1)
            if rule.regex {
                Text("regex")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, DS.Spacing.snug)
                    .padding(.vertical, DS.Spacing.hair)
                    .background(Capsule(style: .continuous).fill(Color(.tertiarySystemFill)))
            }
            Spacer(minLength: 0)
            Toggle("Use this rule", isOn: enabledBinding)
                .labelsHidden()
                .disabled(!rule.canEnable || shownError != nil)
        }
        .modifier(RegexCheck(rule: rule, error: $regexError))
    }
}

private struct FindReplaceRuleEditor: View {
    @Binding var rule: FindReplaceRule
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var regexError: String?

    private var shownError: String? { rule.regex && rule.canEnable ? regexError : nil }

    var body: some View {
        Form {
            Section {
                TextField("find", text: $rule.find)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("replace", text: $rule.replace)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if let shownError {
                    Label(shownError, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .symbolRenderingMode(.multicolor)
                }
            }
            Section {
                Toggle("Case-sensitive", isOn: $rule.caseSensitive)
                Toggle("Whole words", isOn: Binding(get: { rule.wholeWord }, set: { rule.setWholeWord($0) }))
                Toggle("Regex", isOn: Binding(get: { rule.regex }, set: { rule.setRegex($0) }))
            }
            Section {
                Button("Delete Rule", role: .destructive) {
                    onDelete()
                    dismiss()
                }
            }
        }
        .tint(DS.Color.accentFill)
        .navigationTitle("Find & Replace")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(RegexCheck(rule: rule, error: $regexError))
    }
}

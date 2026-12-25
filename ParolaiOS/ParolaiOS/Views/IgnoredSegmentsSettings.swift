import SwiftUI
import ParolaCore

struct IgnoredSegmentsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var filter: RuleFilter = .all
    @State private var added: (count: Int, total: Int)?
    @State private var pastingList = false
    /// The phrase being typed, kept out of the list until it says something.
    @State private var draft: IgnoredSegmentRule?
    /// The phrases Parola came with, listed after the person's own. Settled as the page opens and when one is added or deleted, so a row stays put while its text is edited.
    @State private var suggestedIDs: Set<IgnoredSegmentRule.ID> = []
    @FocusState private var focusedPhrase: IgnoredSegmentRule.ID?

    private var showsControls: Bool { model.ignoredSegmentRules.count >= RuleList.controlsThreshold }

    var body: some View {
        let visible = visibleRules
        let own = visible.filter { !suggestedIDs.contains($0.id) }
        let suggested = visible.filter { suggestedIDs.contains($0.id) }
        return List {
            Section {
                Button {
                    keepDraft()
                    draft = IgnoredSegmentRule(pattern: "")
                } label: {
                    Label("Add Phrase", systemImage: "plus.circle.fill")
                        .foregroundStyle(DS.Color.accentInk)
                }
                if let draft {
                    PhraseRow(rule: Binding(get: { self.draft ?? draft }, set: { self.draft = $0 }), focused: $focusedPhrase)
                        .onAppear { focusedPhrase = draft.id }
                        .id(draft.id)
                }
                Button {
                    pastingList = true
                } label: {
                    Label("Paste a List…", systemImage: "list.clipboard")
                        .foregroundStyle(DS.Color.accentInk)
                }
                if !SuggestedIgnoredPhrases.missing(from: model.ignoredSegmentRules).isEmpty {
                    Button {
                        let count = model.addSuggestedIgnoredPhrases()
                        added = (count, model.ignoredSegmentRules.count)
                    } label: {
                        Label("Add Suggested Phrases", systemImage: "plus.circle.fill")
                            .foregroundStyle(DS.Color.accentInk)
                    }
                }
            } footer: {
                Text(footer)
            }
            if visible.isEmpty, !model.ignoredSegmentRules.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Color.clear)
            }
            if !own.isEmpty { phrases(own, title: "Phrases") }
            if !suggested.isEmpty { phrases(suggested, title: "Suggested") }
        }
        .tint(DS.Color.accentFill)
        .onChange(of: focusedPhrase) { old, _ in
            if old != nil, old == draft?.id { keepDraft() }
        }
        .onAppear { sortOutSuggested() }
        .onChange(of: model.ignoredSegmentRules.count) { _, _ in sortOutSuggested() }
        .onDisappear { keepDraft() }
        .sheet(isPresented: $pastingList) {
            PhraseListSheet { text in
                let count = model.addIgnoredPhrases(fromList: text)
                added = (count, model.ignoredSegmentRules.count)
            }
        }
        .searchable(when: showsControls, text: $query, prompt: "Search phrases")
        .toolbar {
            if !model.ignoredSegmentRules.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { EditButton() }
            }
            if showsControls {
                ToolbarItem(placement: .topBarTrailing) { RuleFilterMenu(filter: $filter) }
            }
        }
    }

    private func phrases(_ rules: [IgnoredSegmentRule], title: LocalizedStringKey) -> some View {
        @Bindable var model = model
        return Section(title) {
            ForEach(rules) { PhraseRow(rule: RuleList.binding(to: $0, in: $model.ignoredSegmentRules), focused: $focusedPhrase) }
                .onDelete { offsets in
                    let ids = offsets.map { rules[$0].id }
                    model.ignoredSegmentRules.removeAll { ids.contains($0.id) }
                }
        }
    }

    private func sortOutSuggested() {
        let known = Set(SuggestedIgnoredPhrases.defaults)
        suggestedIDs = Set(model.ignoredSegmentRules.filter { known.contains($0.pattern) }.map(\.id))
    }

    private func keepDraft() {
        if let draft, !draft.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.ignoredSegmentRules.append(draft)
        }
        draft = nil
    }

    private var footer: String {
        let base = String(localized: "Segments whose text exactly matches a phrase, ignoring case and punctuation around it, are removed from the transcript before it’s saved. Suggested phrases are ones speech models sometimes invent over silence or music.")
        guard let added, added.total == model.ignoredSegmentRules.count else { return base }
        return base + " " + String(localized: "Phrases added: \(added.count).")
    }

    private var visibleRules: [IgnoredSegmentRule] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return model.ignoredSegmentRules.filter {
            filter.matches(enabled: $0.enabled) && (trimmed.isEmpty || $0.pattern.lowercased().contains(trimmed))
        }
    }
}

private struct PhraseRow: View {
    @Binding var rule: IgnoredSegmentRule
    @FocusState.Binding var focused: IgnoredSegmentRule.ID?

    var body: some View {
        HStack(spacing: DS.Spacing.regular) {
            TextField("e.g. uh, um, hmm", text: $rule.pattern)
                .focused($focused, equals: rule.id)
                .font(.body)
                .foregroundStyle(rule.enabled ? Color.primary : Color.secondary)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Toggle("Use this phrase", isOn: $rule.enabled).labelsHidden()
        }
    }
}

/// Paste a List…: one phrase per line, checked over before it's added.
private struct PhraseListSheet: View {
    let add: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 180)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } footer: {
                    Text("One phrase per line. Blank lines and phrases already in the list are skipped.")
                }
            }
            .navigationTitle("Paste a List")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        add(text)
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItem(placement: .bottomBar) {
                    PasteButton(payloadType: String.self) { strings in
                        let pasted = strings.joined(separator: "\n")
                        Task { @MainActor in text = text.isEmpty ? pasted : text + "\n" + pasted }
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
        }
        // The settings' tint comes along and would color the words in the bar.
        .tint(nil)
        .halfHeightForm()
    }
}

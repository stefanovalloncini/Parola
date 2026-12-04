import SwiftUI
import ParolaCore

struct IgnoredSegmentsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var filter: RuleFilter = .all
    @State private var added: (count: Int, total: Int)?

    private var showsControls: Bool { model.ignoredSegmentRules.count >= RuleList.controlsThreshold }

    var body: some View {
        @Bindable var model = model
        return List {
            Section {
                if filteredRuleIDs.isEmpty, !model.ignoredSegmentRules.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach($model.ignoredSegmentRules) { $rule in
                        if filteredRuleIDs.contains(rule.id) {
                            HStack(spacing: DS.Spacing.regular) {
                                TextField("e.g. uh, um, hmm", text: $rule.pattern)
                                    .font(.body)
                                    .foregroundStyle(rule.enabled ? Color.primary : Color.secondary)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                Toggle("Use this pattern", isOn: $rule.enabled).labelsHidden()
                            }
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { model.ignoredSegmentRules[$0].id }
                        model.ignoredSegmentRules.removeAll { ids.contains($0.id) }
                    }
                }
                Button {
                    model.ignoredSegmentRules.append(IgnoredSegmentRule(pattern: ""))
                } label: {
                    Label("Add Pattern", systemImage: "plus.circle.fill")
                        .foregroundStyle(DS.Color.accentInk)
                }
                Button {
                    let count = model.addSuggestedIgnoredPhrases()
                    added = (count, model.ignoredSegmentRules.count)
                } label: {
                    Label("Add Suggested Phrases", systemImage: "plus.circle.fill")
                        .foregroundStyle(DS.Color.accentInk)
                }
                .disabled(SuggestedIgnoredPhrases.missing(from: model.ignoredSegmentRules).isEmpty)
            } header: {
                Text("Patterns")
            } footer: {
                Text(footer)
            }
        }
        .tint(DS.Color.accentFill)
        .searchable(when: showsControls, text: $query, prompt: "Search patterns")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            if showsControls {
                ToolbarItem(placement: .topBarTrailing) { RuleFilterMenu(filter: $filter) }
            }
        }
    }

    private var footer: String {
        let base = String(localized: "Segments whose text exactly matches a pattern, ignoring case and punctuation around it, are removed from the transcript before it’s saved. Suggested phrases are ones speech models sometimes invent over silence or music.")
        guard let added, added.total == model.ignoredSegmentRules.count else { return base }
        return base + " " + String(localized: "Phrases added: \(added.count).")
    }

    private var filteredRuleIDs: Set<IgnoredSegmentRule.ID> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Set(
            model.ignoredSegmentRules
                .filter { filter.matches(enabled: $0.enabled) }
                .filter { rule in
                    guard !trimmed.isEmpty else { return true }
                    return rule.pattern.lowercased().contains(trimmed)
                }
                .map(\.id)
        )
    }
}

import SwiftUI

enum RuleFilter: String, CaseIterable, Identifiable {
    case all, enabled, disabled, regex

    var id: String { rawValue }

    var label: LocalizedStringResource {
        switch self {
        case .all: "All"
        case .enabled: "Enabled"
        case .disabled: "Disabled"
        case .regex: "Regex"
        }
    }

    func matches(enabled: Bool, isRegex: Bool = false) -> Bool {
        switch self {
        case .all: true
        case .enabled: enabled
        case .disabled: !enabled
        case .regex: isRegex
        }
    }
}

struct RuleFilterMenu: View {
    @Binding var filter: RuleFilter
    var includesRegex = false

    var body: some View {
        Menu {
            Picker("Show", selection: $filter) {
                ForEach(RuleFilter.allCases.filter { includesRegex || $0 != .regex }) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: filter == .all
                  ? "line.3.horizontal.decrease.circle"
                  : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel(Text("Filter"))
    }
}

enum RuleList {
    static let controlsThreshold = 8

    /// Found by id each time: the index in a row's own binding goes stale when an entry is deleted from its page.
    static func binding<Rule: Identifiable & Sendable>(to rule: Rule, in rules: Binding<[Rule]>) -> Binding<Rule> {
        Binding(
            get: { rules.wrappedValue.first { $0.id == rule.id } ?? rule },
            set: { changed in
                guard let index = rules.wrappedValue.firstIndex(where: { $0.id == rule.id }) else { return }
                rules.wrappedValue[index] = changed
            }
        )
    }

    /// For an entry being added: it joins the list with its first content and leaves it when emptied again.
    static func binding<Rule: Identifiable & Sendable>(
        adding draft: Binding<Rule>, to rules: Binding<[Rule]>, isBlank: @escaping @Sendable (Rule) -> Bool
    ) -> Binding<Rule> {
        Binding(
            get: { rules.wrappedValue.first { $0.id == draft.wrappedValue.id } ?? draft.wrappedValue },
            set: { changed in
                draft.wrappedValue = changed
                let index = rules.wrappedValue.firstIndex { $0.id == changed.id }
                if isBlank(changed) {
                    if let index { rules.wrappedValue.remove(at: index) }
                } else if let index {
                    rules.wrappedValue[index] = changed
                } else {
                    rules.wrappedValue.append(changed)
                }
            }
        )
    }
}

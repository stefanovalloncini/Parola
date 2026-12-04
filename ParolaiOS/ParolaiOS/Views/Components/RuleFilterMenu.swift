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
}

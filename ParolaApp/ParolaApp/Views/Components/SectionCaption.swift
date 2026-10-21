import SwiftUI

/// The caption that heads a group of rows or a section of a panel; `tint` is for the few that carry their own colour.
struct SectionCaption: View {
    enum Level {
        /// Lists, the inspector, Statistics, the Queue and panes.
        case section
        /// A caption under a section header, such as Insights' Speaking time.
        case nested
    }

    private let text: Text
    private let level: Level
    private let tint: Color?

    init(_ title: LocalizedStringKey, level: Level = .section, tint: Color? = nil) {
        self.text = Text(title)
        self.level = level
        self.tint = tint
    }

    init(_ text: Text, level: Level = .section, tint: Color? = nil) {
        self.text = text
        self.level = level
        self.tint = tint
    }

    var body: some View {
        text
            .font(level == .section ? DS.Font.sectionHeader : DS.Font.caption)
            .foregroundStyle(tint ?? DS.Color.secondaryText)
            .accessibilityAddTraits(.isHeader)
    }
}

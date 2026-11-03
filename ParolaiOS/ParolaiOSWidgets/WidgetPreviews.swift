import WidgetKit

private extension ParolaWidgetEntry {
    static func sample(_ recording: WidgetRecordingMode) -> ParolaWidgetEntry {
        ParolaWidgetEntry(date: .now, snapshot: .placeholder, recording: recording)
    }
}

#Preview("Small", as: .systemSmall) { ParolaQuickActionsWidget() } timeline: {
    ParolaWidgetEntry.sample(.idle)
    ParolaWidgetEntry.sample(.running(since: .now.addingTimeInterval(-754)))
    ParolaWidgetEntry.sample(.still(elapsed: 754, isPaused: true))
}
#Preview("Medium", as: .systemMedium) { ParolaQuickActionsWidget() } timeline: {
    ParolaWidgetEntry.sample(.idle)
    ParolaWidgetEntry.sample(.running(since: .now.addingTimeInterval(-754)))
    ParolaWidgetEntry.sample(.still(elapsed: 754, isPaused: true))
}
#Preview("Large", as: .systemLarge) { ParolaQuickActionsWidget() } timeline: {
    ParolaWidgetEntry.sample(.idle)
    ParolaWidgetEntry.sample(.running(since: .now.addingTimeInterval(-754)))
    ParolaWidgetEntry.sample(.still(elapsed: 754, isPaused: true))
}
#Preview("Circular", as: .accessoryCircular) { ParolaQuickActionsWidget() } timeline: {
    ParolaWidgetEntry.sample(.idle)
    ParolaWidgetEntry.sample(.running(since: .now.addingTimeInterval(-754)))
    ParolaWidgetEntry.sample(.still(elapsed: 754, isPaused: true))
}
#Preview("Rectangular", as: .accessoryRectangular) { ParolaQuickActionsWidget() } timeline: {
    ParolaWidgetEntry.sample(.idle)
    ParolaWidgetEntry.sample(.running(since: .now.addingTimeInterval(-754)))
    ParolaWidgetEntry.sample(.still(elapsed: 754, isPaused: true))
}
#Preview("This week", as: .systemSmall) { ParolaWeekWidget() } timeline: {
    ParolaWidgetEntry.sample(.idle)
    ParolaWidgetEntry.sample(.running(since: .now.addingTimeInterval(-754)))
    ParolaWidgetEntry.sample(.still(elapsed: 754, isPaused: true))
}

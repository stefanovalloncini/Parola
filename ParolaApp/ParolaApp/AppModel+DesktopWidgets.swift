import Foundation
import ParolaCore

extension AppModel {
    /// The snapshot's facts read here, its build run off the main actor; nil until the first scan, whose empty list would blank the widgets.
    func desktopWidgetSource() -> (@Sendable () -> DesktopWidgetSnapshot)? {
        guard libraryLoaded else { return nil }
        let entries = libraryEntries
        let showsTitles = defaults.bool(.showTitlesInWidgets)
        let latestText = showsTitles ? DesktopWidgetSnapshot.latestEntry(in: entries).map { desktopWidgetText($0) } : nil
        let showsDictation = features.isEnabled(.dictation)
        let canRecord = features.isEnabled(.micRecording)
        let take = Self.desktopWidgetTake(recording)
        return {
            DesktopWidgetSnapshot.make(
                entries: entries, latestText: latestText, showsTitles: showsTitles, showsDictation: showsDictation,
                canRecord: canRecord, take: take
            )
        }
    }

    /// The facts the snapshot changes with; the publisher builds again only when one of them moves.
    var desktopWidgetInputs: DesktopWidgetInputs {
        DesktopWidgetInputs(
            libraryLoaded: libraryLoaded,
            libraryVersion: libraryVersion,
            excerptsVersion: libraryExcerptsVersion,
            take: Self.desktopWidgetTake(recording),
            showsAITitles: settings.showAITitles,
            showsAISummaries: settings.showAISummaries
        )
    }

    /// The title and preview the library row shows, so the widget reads like the row it opens.
    private func desktopWidgetText(_ entry: LibraryEntry) -> DesktopWidgetSnapshot.LatestText {
        let row = LibraryRowDisplay(
            entry: entry, excerpt: libraryExcerpts[entry.id], showsAITitle: settings.showAITitles, showsAISummary: settings.showAISummaries
        )
        return DesktopWidgetSnapshot.LatestText(id: entry.id, title: row.displayTitle, firstLine: row.excerpt)
    }

    /// A take counts once its capture is up; its clock leaves out the pauses, as the Stage's does.
    nonisolated static func desktopWidgetTake(_ take: RecordingSession?) -> DesktopWidgetSnapshot.Take? {
        guard let take, take.isCapturing, let startedAt = take.startedAt else { return nil }
        if case .paused(let since) = take.state { return .paused(elapsed: take.elapsed(at: since)) }
        return .running(clockStart: startedAt.addingTimeInterval(take.pausedTotal))
    }
}

struct DesktopWidgetInputs: Equatable {
    let libraryLoaded: Bool
    let libraryVersion: Int
    let excerptsVersion: Int
    let take: DesktopWidgetSnapshot.Take?
    let showsAITitles: AITitles
    let showsAISummaries: Bool
}

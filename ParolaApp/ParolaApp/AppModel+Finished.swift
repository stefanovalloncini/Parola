import Foundation
import ParolaCore

/// A watched file the lane finished, and how long its audio runs.
struct LaneFile {
    let entry: LibraryEntry?
    let seconds: Double
}

extension AppModel {
    /// A run has finished: the finish sound rings if it is on, and the notification follows when Parola is in the background and the run is long enough.
    /// In front VoiceOver hears it here, unless a notice of its own says so.
    func runFinished(_ run: FinishedRun?, hasNotice: Bool = false) {
        playCompletionSound()
        if let run, !hasNotice, appIsActive() { announce(FinishedNotifier.spoken(run)) }
        guard let run, settings.notifyWhenFinished, !appIsActive(), run.reachesMinimum(minutes: settings.notifyWhenFinishedMinutes) else { return }
        finishedNotifier?.post(run)
    }

    /// Work that stopped while Parola was in the background: the window says it, and so does a notification.
    func tellOutOfSight(_ run: FinishedRun) {
        guard settings.notifyWhenFinished, !appIsActive() else { return }
        finishedNotifier?.post(run)
    }

    /// The seconds of audio an entry's run covered: the entry's own length, else the transcript's.
    func runSeconds(of entry: LibraryEntry, transcript: Transcript) -> Double {
        entry.durationSeconds ?? transcript.durationSeconds ?? 0
    }

    func finishedEntryRun(_ entry: LibraryEntry, transcript: Transcript) -> FinishedRun {
        .entry(
            id: entry.id,
            title: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles),
            seconds: runSeconds(of: entry, transcript: transcript),
            speakers: Set(transcript.segments.compactMap(\.speaker)).count
        )
    }

    /// A take failed while Parola was in the background: once its audio is saved, a notification says so, with Retry.
    func takeFailedOutOfSight(_ failure: RecordingSession.Failure) {
        guard settings.notifyWhenFinished, !appIsActive() else { return }
        Task { [weak self] in
            guard let entry = try? await failure.save?.value, let self, !self.appIsActive() else { return }
            self.finishedNotifier?.post(.failed(id: entry.id, title: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: self.settings.showAITitles)))
        }
    }

    /// The batch run that just ended, counted from the jobs that finished in it and not from what an earlier run left in the list.
    func finishedBatchRun() -> FinishedRun? {
        let present = Set(batchJobs.map(\.id))
        let outcomes = batchRunOutcomes.filter { present.contains($0.key) }
        batchRunOutcomes = [:]
        let done = outcomes.values.filter { $0 }.count
        let failed = outcomes.count - done
        return done + failed == 0 ? nil : .batch(done: done, failed: failed)
    }

    /// The files the lane finished since it last ran dry: one reads as a single run, several as a stretch.
    func finishedLaneRun() -> FinishedRun? {
        let files = laneFinished
        laneFinished = []
        if files.count == 1, let entry = files[0].entry {
            return .entry(
                id: entry.id,
                title: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles),
                seconds: files[0].seconds
            )
        }
        return files.isEmpty ? nil : .watchedFolders(files: files.count, seconds: files.reduce(0) { $0 + $1.seconds })
    }
}

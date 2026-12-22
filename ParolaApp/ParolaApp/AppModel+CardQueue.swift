import Foundation
import ParolaCore

extension AppModel {
    /// One card at a time; the timeout starts when the card runs, not when it was queued.
    @discardableResult
    func enqueueCardMetadata(for id: LibraryEntry.ID, transcript: Transcript) -> Task<Void, Never> {
        guard settings.generatesCardMetadata, features.isEnabled(.ai) else { return Task {} }
        return queueCardJob(id: id, transcript: transcript, isRetry: false, forced: false)
    }

    /// An explicit request for several entries: it skips the generation toggle, as Regenerate does, and waits its turn behind the cards already queued.
    func generateCardMetadata(for ids: [LibraryEntry.ID]) {
        guard features.isEnabled(.ai), isAIAvailable(for: .cardMetadata) else { return }
        var seen = Set<LibraryEntry.ID>()
        for id in ids where libraryEntry(id: id) != nil && seen.insert(id).inserted {
            queueCardJob(id: id, transcript: nil, isRetry: false, forced: true)
        }
    }

    /// Waits for every card queued so far, retries included.
    func awaitCardMetadataQueue() async {
        while cardJobsPending > 0 || cardRetryTask != nil {
            await cardMetadataTail?.value
            await cardRetryTask?.value
        }
    }

    @discardableResult
    private func queueCardJob(id: LibraryEntry.ID, transcript: Transcript?, isRetry: Bool, forced: Bool) -> Task<Void, Never> {
        let previous = cardMetadataTail
        let timeout = cardMetadataTimeout
        let clock = clock
        cardJobsPending += 1
        aiJobs.begin()
        beginCardMetadataRun(for: id)
        let job = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer { self.endCardMetadataRun(for: id) }
            var outcome: CardMetadataOutcome = .skipped
            if forced || self.settings.generatesCardMetadata {
                await self.localModels.waitForRoom(toLoad: self.resolvedLanguageModelChoice(for: .cardMetadata))
            }
            // The toggle may have gone off while this card waited its turn.
            if forced || self.settings.generatesCardMetadata, let source = await self.cardSource(transcript, for: id) {
                let run = await AsyncTimeout.run(timeout, clock: clock) { [weak self] in
                    await self?.runCardMetadata(for: id, transcript: source, freshWording: false) ?? CardMetadataRun(outcome: .skipped)
                } ?? CardMetadataRun(outcome: .failed)
                self.recordCardFailure(run, for: id)
                outcome = run.outcome
            }
            if case .failed = outcome, !isRetry {
                self.cardRetryIDs.append(id)
            }
            self.cardJobsPending -= 1
            self.aiJobs.end()
            if self.cardJobsPending == 0 { self.scheduleCardRetries() }
        }
        cardMetadataTail = job
        return job
    }

    /// A retry reads the transcript back from the library rather than keeping every failed one in memory.
    private func cardSource(_ transcript: Transcript?, for id: LibraryEntry.ID) async -> Transcript? {
        if let transcript { return transcript }
        return try? await library.load(id).document.transcript
    }

    /// Once the queue drains, each card that failed or timed out gets one more try after a pause.
    private func scheduleCardRetries() {
        guard !cardRetryIDs.isEmpty, cardRetryTask == nil else { return }
        let delay = cardRetryDelay
        let clock = clock
        cardRetryTask = Task { [weak self] in
            try? await clock.sleep(for: delay, tolerance: nil)
            guard let self else { return }
            self.cardRetryTask = nil
            let ids = self.cardRetryIDs
            self.cardRetryIDs = []
            guard self.settings.generatesCardMetadata, self.features.isEnabled(.ai) else { return }
            for id in ids {
                self.queueCardJob(id: id, transcript: nil, isRetry: true, forced: false)
            }
        }
    }
}

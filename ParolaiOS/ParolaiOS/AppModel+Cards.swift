import Foundation
import ParolaCore

extension AppModel {
    static let cardMetadataTimeout = Duration.seconds(30)
    static let cardRetriesPerActivation = 3
    private static let cardTakePollInterval = Duration.seconds(2)

    @discardableResult
    func queueCardMetadata(for id: LibraryEntry.ID) -> Task<Void, Never> {
        let previous = cardMetadataTail
        let task = Task { [weak self] in
            await previous?.value
            await self?.writeCardMetadata(for: id)
        }
        cardMetadataTail = task
        return task
    }

    /// A card whose job was cut short, say by the app being suspended, gets another go; one that settled (written, too short, no model) doesn't.
    @discardableResult
    func retryMissingCardMetadata() async -> [LibraryEntry.ID] {
        guard settings.generatesCardMetadata, !coordinator.hasTake, await cardModelIsAvailable() else { return [] }
        let candidates = await library.list()
            .filter { entry in
                !cardsSettled.contains(entry.id) && entry.category != .dictation
                    && entry.aiTitle == nil && entry.shortSummary == nil
                    && entry.manifest.titleSource != .user
                    && (entry.wordCount ?? Int.max) >= Self.minimumCardWords
            }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(Self.cardRetriesPerActivation)
            .map(\.id)
        for id in candidates { queueCardMetadata(for: id) }
        return Array(candidates)
    }

    private static let minimumCardWords = 8

    private func writeCardMetadata(for id: LibraryEntry.ID) async {
        guard settings.generatesCardMetadata, await cardModelIsAvailable() else { return }
        while coordinator.hasTake {
            guard (try? await Task.sleep(for: Self.cardTakePollInterval)) != nil else { return }
        }
        guard let transcript = try? await library.load(id).document.transcript else { return }
        let generate = generateCardMetadata
        let run = await AsyncTimeout.run(Self.cardMetadataTimeout) { () async -> Result<CardMetadata, any Error> in
            do { return .success(try await generate(transcript)) } catch { return .failure(error) }
        }
        guard let run else { return }
        cardsSettled.insert(id)
        guard let meta = try? run.get(), !meta.title.isEmpty, !meta.summary.isEmpty else { return }
        guard (try? await library.setCardMetadata(aiTitle: meta.title, shortSummary: meta.summary, for: id)) != nil else { return }
        refreshLibrary()
    }
}

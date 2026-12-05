import Foundation
import Observation
import ParolaCore
import ParolaDictation

/// Mirrors the history store for the page and the menu. Disk work runs on the store actor through one ordered queue, so a delete never passes the write it undoes.
@MainActor
@Observable
final class DictationHistoryModel {
    /// Newest first, by each take's own end time.
    private(set) var records: [DictationRecord] = []
    private(set) var revision = 0
    private(set) var audioPending: Set<UUID> = []
    private(set) var transcribing: Set<UUID> = []
    /// A line a row shows for this session after an action on it did nothing, keyed by record.
    private(set) var notices: [UUID: String] = [:]
    /// Shown for this session only: their records couldn't be written, as on a full disk.
    private(set) var unsaved: Set<UUID> = []
    var retention: DictationHistoryRetention = .thirtyDays {
        didSet {
            guard oldValue != retention else { return }
            revision += 1
            enqueue { [store, retention] in await store?.setRetention(retention) }
        }
    }

    @ObservationIgnored let store: DictationHistoryStore?
    @ObservationIgnored private var persisting: Set<UUID> = []
    @ObservationIgnored private var queue: Task<Void, Never>?

    init(store: DictationHistoryStore?) {
        self.store = store
    }

    var hasUnsavedRecords: Bool {
        !unsaved.isEmpty && records.contains { unsaved.contains($0.id) }
    }

    func visibleRecords(now: Date = Date()) -> [DictationRecord] {
        records.filter { retention.keepsText(of: $0.date, now: now) }
    }

    func record(id: UUID) -> DictationRecord? {
        records.first { $0.id == id }
    }

    func hasAudio(_ record: DictationRecord, now: Date = Date()) -> Bool {
        record.audioFileName != nil && (record.isInterrupted || retention.keepsAudio(of: record.date, now: now))
    }

    func audioURL(for record: DictationRecord) async -> URL? {
        await store?.audioURL(for: record)
    }

    /// Waits for every queued disk operation, so a caller can read the folder afterwards.
    func settle() async {
        await queue?.value
    }

    func load() {
        enqueue { [self] in
            guard let store else { return }
            let loaded = await store.load()
            let fresh = records.filter { persisting.contains($0.id) || unsaved.contains($0.id) }
            records = (loaded.filter { stored in !fresh.contains { $0.id == stored.id } } + fresh).sorted { $0.date > $1.date }
            revision += 1
        }
    }

    /// Shows the take at once and keeps it behind the ordered queue. A take the policy refuses still goes through the store so its scratch audio is deleted.
    @discardableResult
    func took(_ report: DictationTakeReport) -> UUID? {
        let id = UUID()
        var shown: UUID?
        if let record = DictationHistoryPolicy.record(for: report, id: id) {
            insert(record)
            shown = id
            if store != nil {
                persisting.insert(id)
                if report.details.audioURL != nil { audioPending.insert(id) }
            }
        }
        guard let store else {
            if let audio = report.details.audioURL { DictationHistoryStore.deleteScratch(audio) }
            return shown
        }
        enqueue { [self] in
            let stored = await store.keep(report, id: id)
            persisting.remove(id)
            audioPending.remove(id)
            guard let index = records.firstIndex(where: { $0.id == id }) else { return }
            if let stored {
                records[index].audioFileName = stored.record.audioFileName
                if !stored.saved { unsaved.insert(id) }
            } else {
                records.remove(at: index)
            }
            revision += 1
        }
        return shown
    }

    /// A take cut off before it finished: shown at once, its scratch audio kept with it behind the ordered queue.
    func adoptInterrupted(_ record: DictationRecord, audio: URL) {
        insert(record)
        guard let store else { return }
        persisting.insert(record.id)
        audioPending.insert(record.id)
        enqueue { [self] in
            let stored = await store.persist(record, audio: audio)
            persisting.remove(record.id)
            audioPending.remove(record.id)
            guard let index = records.firstIndex(where: { $0.id == record.id }) else { return }
            if let stored {
                records[index].audioFileName = stored.record.audioFileName
                if !stored.saved { unsaved.insert(record.id) }
            } else {
                records.remove(at: index)
            }
            revision += 1
        }
    }

    func seed(_ added: [DictationRecord]) {
        for record in added { insert(record) }
        revision += 1
        enqueue { [store] in
            for record in added { await store?.update(record) }
        }
    }

    func change(_ id: UUID, _ edit: (inout DictationRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        edit(&records[index])
        revision += 1
        enqueue { [self] in
            guard let current = record(id: id) else { return }
            await store?.update(current)
        }
    }

    func setNotice(_ id: UUID, _ notice: String?) {
        guard notices[id] != notice else { return }
        notices[id] = notice
        revision += 1
    }

    func setTranscribing(_ id: UUID, _ on: Bool) {
        if on { transcribing.insert(id) } else { transcribing.remove(id) }
        revision += 1
    }

    @discardableResult
    func delete(_ ids: Set<UUID>) -> [DictationRecord] {
        let gone = records.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return [] }
        records.removeAll { ids.contains($0.id) }
        revision += 1
        enqueue { [store] in
            for record in gone { await store?.delete(record.id) }
        }
        return gone
    }

    func restore(_ restored: [DictationRecord]) {
        for record in restored { insert(record) }
        revision += 1
        enqueue { [self] in
            guard let store else { return }
            for record in restored {
                let back = await store.restore(record)
                if let index = records.firstIndex(where: { $0.id == back.id }) { records[index].audioFileName = back.audioFileName }
            }
            revision += 1
        }
    }

    func clear() {
        records = []
        audioPending = []
        persisting = []
        unsaved = []
        revision += 1
        enqueue { [store] in await store?.clear() }
    }

    func removeAllAudio() {
        for index in records.indices where !records[index].isInterrupted { records[index].audioFileName = nil }
        revision += 1
        enqueue { [store] in _ = await store?.removeAllAudio() }
    }

    func sweep(now: Date = Date()) {
        let limit = retention
        records.removeAll { !limit.keepsText(of: $0.date, now: now) && !persisting.contains($0.id) }
        revision += 1
        enqueue { [self] in
            guard let store else { return }
            let kept = await store.sweep(now: now)
            let audio = Dictionary(uniqueKeysWithValues: kept.map { ($0.id, $0.audioFileName) })
            let onlyHere = persisting.union(unsaved)
            records.removeAll { audio[$0.id] == nil && !onlyHere.contains($0.id) }
            for index in records.indices where !onlyHere.contains(records[index].id) {
                records[index].audioFileName = audio[records[index].id] ?? nil
            }
            revision += 1
        }
    }

    private func insert(_ record: DictationRecord) {
        records.removeAll { $0.id == record.id }
        let index = records.firstIndex { $0.date < record.date } ?? records.endIndex
        records.insert(record, at: index)
        revision += 1
    }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        guard store != nil else { return }
        let previous = queue
        queue = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }
}

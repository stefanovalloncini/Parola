import Foundation

/// The voices Parola knows, by person, and what voice recognition did to each entry, in two files in the folder that
/// holds `People.json`. A file of another version or model, or one that doesn't read, loads as empty and stays on
/// disk as it is until the store next writes that file.
public actor SpeakerVoiceStore {
    public static let voicesFileName = "Voices.json"
    public static let stateFileName = "VoiceState.json"

    public static var defaultDirectory: URL {
        AppVariant.current.applicationSupport
    }

    struct VoicesFile: Codable {
        static let currentVersion = 1

        var version = VoicesFile.currentVersion
        var model = VoiceSample.currentModel
        var people: [String: [VoiceSample]]
    }

    struct StateFile: Codable {
        static let currentVersion = 1

        var version = StateFile.currentVersion
        var entries: [String: EntryVoiceState]
    }

    private let settings: VoiceMatching
    private let voicesURL: URL
    private let stateURL: URL
    public private(set) var voices: [UUID: [VoiceSample]]
    private var entries: [String: EntryVoiceState]

    public init(directory: URL = SpeakerVoiceStore.defaultDirectory, settings: VoiceMatching = .standard) {
        self.settings = settings
        voicesURL = directory.appending(path: Self.voicesFileName)
        stateURL = directory.appending(path: Self.stateFileName)
        voices = Self.readVoices(at: voicesURL)
        entries = Self.readState(at: stateURL)
    }

    // MARK: - Voices

    /// Adds a sample to a person's voice. A sample from the same entry and speaker name takes the old one's place,
    /// and past `samplesPerKind` of its kind the oldest of that kind goes.
    public func add(_ sample: VoiceSample, for person: UUID) {
        var samples = voices[person, default: []]
        samples.removeAll { $0.entryID == sample.entryID && $0.speaker == sample.speaker }
        samples.append(sample)
        voices[person] = capped(samples)
        saveVoices()
    }

    /// Drops every sample taken from that entry under that speaker name, whoever it belongs to.
    @discardableResult
    public func removeSamples(entryID: String, speaker: String) -> Int {
        var removed = 0
        for (person, samples) in voices {
            let kept = samples.filter { !($0.entryID == entryID && $0.speaker == speaker) }
            guard kept.count != samples.count else { continue }
            removed += samples.count - kept.count
            voices[person] = kept.isEmpty ? nil : kept
        }
        if removed > 0 { saveVoices() }
        return removed
    }

    public func samples(for person: UUID) -> [VoiceSample] {
        voices[person] ?? []
    }

    public func hasVoice(_ person: UUID) -> Bool {
        !(voices[person] ?? []).isEmpty
    }

    public func forget(_ person: UUID) {
        guard voices.removeValue(forKey: person) != nil else { return }
        saveVoices()
    }

    public func forgetAll() {
        guard !voices.isEmpty else { return }
        voices = [:]
        saveVoices()
    }

    /// Folds `source`'s voice into `target`'s, keeping the newest `samplesPerKind` of each kind, and points the entries that
    /// named or rejected `source` at `target`.
    public func merge(_ source: UUID, into target: UUID) {
        guard source != target else { return }
        if let moved = voices.removeValue(forKey: source) {
            voices[target] = capped(voices[target, default: []] + moved)
            saveVoices()
        }
        var changed = false
        for (id, state) in entries {
            var updated = state
            for (speaker, named) in state.named where named.person == source {
                updated.named[speaker]?.person = target
            }
            if updated.rejected.remove(source) != nil { updated.rejected.insert(target) }
            if updated != state {
                entries[id] = updated
                changed = true
            }
        }
        if changed { saveState() }
    }

    // MARK: - Entries

    public func state(for entryID: String) -> EntryVoiceState {
        entries[entryID] ?? EntryVoiceState()
    }

    public func markNamedByVoice(
        entryID: String, speaker: String, person: UUID, similarity: Float, previousSpeaker: String, at date: Date = Date()
    ) {
        entries[entryID, default: EntryVoiceState()].named[speaker] = NamedByVoice(
            person: person, similarity: similarity, date: date, previousSpeaker: previousSpeaker
        )
        saveState()
    }

    /// The user agrees with a voice name: the mark goes, and the name stays as if typed.
    @discardableResult
    public func confirm(entryID: String, speaker: String) -> NamedByVoice? {
        guard let named = entries[entryID]?.named.removeValue(forKey: speaker) else { return nil }
        dropIfEmpty(entryID)
        saveState()
        return named
    }

    /// The user says the voice name is wrong: the mark goes and that person is not offered for this entry again.
    /// Returns the mark, whose `previousSpeaker` is the label to put back.
    @discardableResult
    public func reject(entryID: String, speaker: String) -> NamedByVoice? {
        guard let named = entries[entryID]?.named.removeValue(forKey: speaker) else { return nil }
        entries[entryID]?.rejected.insert(named.person)
        saveState()
        return named
    }

    public func clear(entryID: String) {
        guard entries.removeValue(forKey: entryID) != nil else { return }
        saveState()
    }

    /// Drops the state of every entry not in `entryIDs`, for entries purged while the store wasn't told.
    public func prune(keeping entryIDs: Set<String>) {
        let before = entries.count
        entries = entries.filter { entryIDs.contains($0.key) }
        if entries.count != before { saveState() }
    }

    private func dropIfEmpty(_ entryID: String) {
        if entries[entryID]?.isEmpty == true { entries[entryID] = nil }
    }

    // MARK: - Files

    private func capped(_ samples: [VoiceSample]) -> [VoiceSample] {
        let keep = Set([true, false].flatMap { farSide in
            samples.indices.filter { samples[$0].source.isFarSide == farSide }
                .sorted { samples[$0].date == samples[$1].date ? $0 > $1 : samples[$0].date > samples[$1].date }
                .prefix(settings.samplesPerKind)
        })
        return samples.indices.filter(keep.contains).map { samples[$0] }
    }

    static func readVoices(at url: URL) -> [UUID: [VoiceSample]] {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(VoicesFile.self, from: data),
              file.version == VoicesFile.currentVersion, file.model == VoiceSample.currentModel else { return [:] }
        var voices: [UUID: [VoiceSample]] = [:]
        for (key, samples) in file.people {
            guard let id = UUID(uuidString: key),
                  samples.allSatisfy({ $0.embedding.count == VoiceSample.dimension && $0.model == file.model })
            else { return [:] }
            voices[id] = samples
        }
        return voices
    }

    static func readState(at url: URL) -> [String: EntryVoiceState] {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(StateFile.self, from: data),
              file.version == StateFile.currentVersion else { return [:] }
        return file.entries
    }

    private func saveVoices() {
        let people = Dictionary(uniqueKeysWithValues: voices.map { ($0.key.uuidString, $0.value) })
        Self.write(VoicesFile(people: people), to: voicesURL)
    }

    private func saveState() {
        Self.write(StateFile(entries: entries), to: stateURL)
    }

    private static func write(_ value: some Encodable, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

import Foundation

/// The voices Parola knows, by person, and what voice recognition did to each entry, in two files in the folder that
/// holds `People.json`. A bad sample on disk is dropped alone; a file that can't be read at all is moved aside with a
/// `.damaged` suffix; a file from a newer version is left as it is and this store writes nothing to it. Only the app
/// process makes one: each store writes its whole snapshot, so two processes writing would lose each other's changes.
public actor SpeakerVoiceStore {
    public static let voicesFileName = "Voices.json"
    public static let stateFileName = "VoiceState.json"

    public static var defaultDirectory: URL {
        AppVariant.current.applicationSupport
    }

    /// Why a file was not read as it stands.
    public enum FileProblem: Sendable, Equatable {
        /// Written by a newer Parola: left untouched, and this store refuses to write it.
        case newerVersion(Int)
        /// Could not be read at all: moved to this URL, and the store started empty.
        case movedAside(URL)
    }

    struct VoicesFile: Codable {
        static let currentVersion = 1

        var version = VoicesFile.currentVersion
        var people: [String: [VoiceSample]]
        var notRecognized: [String] = []
    }

    struct StateFile: Codable {
        static let currentVersion = 1

        var version = StateFile.currentVersion
        var entries: [String: EntryVoiceState]
    }

    private struct StoredVoices: Decodable {
        var people: [String: [Lossy<VoiceSample>]]
        var notRecognized: [String]?
    }

    private struct StoredState: Decodable {
        var entries: [String: Lossy<EntryVoiceState>]
    }

    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
    }

    private struct Envelope: Decodable {
        let version: Int
    }

    public private(set) var voicesFileProblem: FileProblem?
    public private(set) var stateFileProblem: FileProblem?

    private let settings: VoiceMatching
    private let voicesURL: URL
    private let stateURL: URL
    public private(set) var voices: [UUID: [VoiceSample]]
    private var notRecognized: Set<UUID>
    private var entries: [String: EntryVoiceState]

    public init(directory: URL = SpeakerVoiceStore.defaultDirectory, settings: VoiceMatching = .standard) {
        self.settings = settings
        voicesURL = directory.appending(path: Self.voicesFileName)
        stateURL = directory.appending(path: Self.stateFileName)
        let storedVoices = Self.load(StoredVoices.self, at: voicesURL, version: VoicesFile.currentVersion)
        voices = storedVoices.file.map(Self.usableVoices) ?? [:]
        notRecognized = Set((storedVoices.file?.notRecognized ?? []).compactMap(UUID.init(uuidString:)))
        voicesFileProblem = storedVoices.problem
        let storedState = Self.load(StoredState.self, at: stateURL, version: StateFile.currentVersion)
        entries = storedState.file.map { $0.entries.compactMapValues(\.value) } ?? [:]
        stateFileProblem = storedState.problem
    }

    // MARK: - Voices

    /// Adds a sample to a person's voice. A sample from the same entry takes the old one's place, and past
    /// `samplesPerKind` of its kind the oldest of that kind goes. Refuses a sample of the wrong length or model, with a
    /// number that isn't finite or with no sound, a sample for a person whose recognition is off, and any write to a
    /// voices file from a newer version.
    @discardableResult
    public func add(_ sample: VoiceSample, for person: UUID) -> Bool {
        guard voicesWritable, !notRecognized.contains(person) else { return false }
        guard Self.isUsable(sample) else {
            ParolaLog.notice(.models, "voice sample refused", [.count: .int(sample.embedding.count)])
            return false
        }
        var samples = voices[person, default: []]
        samples.removeAll { $0.entryID == sample.entryID }
        samples.append(sample)
        voices[person] = capped(samples)
        saveVoices()
        return true
    }

    /// Drops the sample a person's voice took from one entry.
    @discardableResult
    public func removeSample(entryID: String, person: UUID) -> Bool {
        guard let samples = voices[person], samples.contains(where: { $0.entryID == entryID }) else { return false }
        let kept = samples.filter { $0.entryID != entryID }
        voices[person] = kept.isEmpty ? nil : kept
        saveVoices()
        return true
    }

    /// A person's samples, oldest first.
    public func samples(for person: UUID) -> [VoiceSample] {
        voices[person] ?? []
    }

    /// Whether a person has at least one sample to be matched against.
    public func hasVoice(_ person: UUID) -> Bool {
        !(voices[person] ?? []).isEmpty
    }

    /// Forget This Voice and its undo: off deletes the person's samples and keeps them from being learned again until
    /// it is turned back on.
    public func setRecognition(_ isOn: Bool, for person: UUID) {
        guard voicesWritable else { return }
        if isOn {
            guard notRecognized.remove(person) != nil else { return }
        } else {
            let hadSamples = voices.removeValue(forKey: person) != nil
            guard notRecognized.insert(person).inserted || hadSamples else { return }
        }
        saveVoices()
    }

    /// Whether a person's voice may be learned and matched.
    public func recognizes(_ person: UUID) -> Bool {
        !notRecognized.contains(person)
    }

    /// The people whose recognition is off.
    public var peopleNotRecognized: Set<UUID> {
        notRecognized
    }

    /// Deletes every sample of every person; whose recognition is off stays as it is.
    public func forgetAll() {
        guard !voices.isEmpty else { return }
        voices = [:]
        saveVoices()
    }

    /// Drops a person entirely, for a person deleted from the directory: their samples, the entries' marks naming
    /// them and the rejections of them.
    public func removePerson(_ person: UUID) {
        let hadSamples = voices.removeValue(forKey: person) != nil
        if notRecognized.remove(person) != nil || hadSamples { saveVoices() }
        rewriteEntries { state in
            state.named[person] = nil
            state.rejected.remove(person)
        }
    }

    /// Folds `source` into `target`: samples (one per entry, the newest `samplesPerKind` of each kind), marks and
    /// rejections. An entry that ends up naming `target` twice keeps the closer mark, and a mark for a person the
    /// entry rejected goes. When `target`'s recognition is off the moved samples are dropped.
    public func merge(_ source: UUID, into target: UUID) {
        guard source != target else { return }
        let wasOff = notRecognized.remove(source) != nil
        let moved = voices.removeValue(forKey: source)
        if let moved, !notRecognized.contains(target) {
            let movedEntries = Set(moved.map(\.entryID))
            let kept = voices[target, default: []].filter { !movedEntries.contains($0.entryID) }
            voices[target] = capped(kept + moved)
        }
        if wasOff || moved != nil { saveVoices() }
        rewriteEntries { state in
            if state.rejected.remove(source) != nil { state.rejected.insert(target) }
            if let mark = state.named.removeValue(forKey: source),
               mark.similarity > state.named[target]?.similarity ?? -.infinity {
                state.named[target] = mark
            }
            if state.rejected.contains(target) { state.named[target] = nil }
        }
    }

    // MARK: - Entries

    /// What voice recognition did to every entry it touched.
    public var entryStates: [String: EntryVoiceState] {
        entries
    }

    /// What voice recognition did to one entry; empty for an entry it never touched.
    public func state(for entryID: String) -> EntryVoiceState {
        entries[entryID] ?? EntryVoiceState()
    }

    /// Records that a person's name in an entry came from their voice, and the label it replaced.
    public func markNamedByVoice(
        entryID: String, person: UUID, similarity: Float, previousSpeaker: String, at date: Date = Date()
    ) {
        entries[entryID, default: EntryVoiceState()].named[person] = NamedByVoice(
            similarity: similarity, date: date, previousSpeaker: previousSpeaker
        )
        saveState()
    }

    /// The user agrees with a voice name: the mark goes, and the name stays as if typed.
    @discardableResult
    public func confirm(entryID: String, person: UUID) -> NamedByVoice? {
        guard let named = entries[entryID]?.named.removeValue(forKey: person) else { return nil }
        dropIfEmpty(entryID)
        saveState()
        return named
    }

    /// Not Them: the mark and the entry's sample for that person go, and the person is not offered for this entry
    /// again. Returns the mark, whose `previousSpeaker` is the label to put back, when there was one.
    @discardableResult
    public func reject(entryID: String, person: UUID) -> NamedByVoice? {
        removeSample(entryID: entryID, person: person)
        let named = entries[entryID, default: EntryVoiceState()].named.removeValue(forKey: person)
        entries[entryID]?.rejected.insert(person)
        saveState()
        return named
    }

    /// A person is no longer in an entry (Unassign): the mark and the entry's sample for them go, rejections stay.
    @discardableResult
    public func unassign(entryID: String, person: UUID) -> NamedByVoice? {
        removeSample(entryID: entryID, person: person)
        guard let named = entries[entryID]?.named.removeValue(forKey: person) else { return nil }
        dropIfEmpty(entryID)
        saveState()
        return named
    }

    /// The undo of Not Them: the person may be offered for the entry again.
    public func liftRejection(entryID: String, person: UUID) {
        guard entries[entryID]?.rejected.remove(person) != nil else { return }
        dropIfEmpty(entryID)
        saveState()
    }

    /// Drops an entry's voice marks and keeps its rejections, for speakers detected or transcribed again.
    public func clearNamed(entryID: String) {
        guard entries[entryID]?.named.isEmpty == false else { return }
        entries[entryID]?.named = [:]
        dropIfEmpty(entryID)
        saveState()
    }

    /// Drops everything kept for a purged entry: its marks, its rejections and the samples taken from it.
    public func purge(entryID: String) {
        dropSamples { $0.entryID == entryID }
        if entries.removeValue(forKey: entryID) != nil { saveState() }
    }

    /// Drops the state and samples of every entry not in `entryIDs`, for entries purged while the store wasn't told.
    public func prune(keeping entryIDs: Set<String>) {
        dropSamples { !entryIDs.contains($0.entryID) }
        let before = entries.count
        entries = entries.filter { entryIDs.contains($0.key) }
        if entries.count != before { saveState() }
    }

    private func dropIfEmpty(_ entryID: String) {
        if entries[entryID]?.isEmpty == true { entries[entryID] = nil }
    }

    private func dropSamples(where shouldDrop: (VoiceSample) -> Bool) {
        var changed = false
        for (person, samples) in voices {
            let kept = samples.filter { !shouldDrop($0) }
            guard kept.count != samples.count else { continue }
            voices[person] = kept.isEmpty ? nil : kept
            changed = true
        }
        if changed { saveVoices() }
    }

    private func rewriteEntries(_ change: (inout EntryVoiceState) -> Void) {
        var changed = false
        for (id, state) in entries {
            var updated = state
            change(&updated)
            guard updated != state else { continue }
            entries[id] = updated.isEmpty ? nil : updated
            changed = true
        }
        if changed { saveState() }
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

    static func isUsable(_ sample: VoiceSample) -> Bool {
        sample.model == VoiceSample.currentModel && sample.embedding.count == VoiceSample.dimension
            && sample.embedding.allSatisfy(\.isFinite) && sample.embedding.contains { $0 != 0 }
            && sample.seconds.isFinite
    }

    private static func usableVoices(_ stored: StoredVoices) -> [UUID: [VoiceSample]] {
        var voices: [UUID: [VoiceSample]] = [:]
        for (key, samples) in stored.people {
            guard let id = UUID(uuidString: key) else { continue }
            let usable = samples.compactMap(\.value).filter(isUsable)
            if !usable.isEmpty { voices[id] = usable }
        }
        return voices
    }

    private static func load<File: Decodable>(
        _ type: File.Type, at url: URL, version current: Int
    ) -> (file: File?, problem: FileProblem?) {
        guard let data = try? Data(contentsOf: url) else { return (nil, nil) }
        let version = (try? JSONDecoder().decode(Envelope.self, from: data))?.version
        if let version, version > current { return (nil, .newerVersion(version)) }
        if version == current, let file = try? JSONDecoder().decode(File.self, from: data) { return (file, nil) }
        let aside = url.deletingLastPathComponent().appending(path: url.lastPathComponent + ".damaged")
        try? FileManager.default.removeItem(at: aside)
        do {
            try FileManager.default.moveItem(at: url, to: aside)
        } catch {
            ParolaLog.error(.models, "voice file could not be moved aside", [.error: .error(error)])
        }
        ParolaLog.notice(.models, "voice file unreadable, moved aside")
        return (nil, .movedAside(aside))
    }

    private var voicesWritable: Bool {
        if case .newerVersion = voicesFileProblem { return false }
        return true
    }

    private var stateWritable: Bool {
        if case .newerVersion = stateFileProblem { return false }
        return true
    }

    private func saveVoices() {
        guard voicesWritable else { return }
        let people = Dictionary(uniqueKeysWithValues: voices.map { ($0.key.uuidString, $0.value) })
        let off = notRecognized.map(\.uuidString).sorted()
        Self.write(VoicesFile(people: people, notRecognized: off), to: voicesURL)
    }

    private func saveState() {
        guard stateWritable else { return }
        Self.write(StateFile(entries: entries), to: stateURL)
    }

    private static func write(_ value: some Encodable, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

import Foundation
import ParolaCore

/// Holds the Mac's clock, which can be set, against one that can't.
struct TakeClockWatch<Steady: Clock<Duration>> {
    private let steady: Steady
    private var wall: Date
    private var instant: Steady.Instant

    init(beside steady: Steady, wall: Date = Date()) {
        self.steady = steady
        self.wall = wall
        instant = steady.now
    }

    /// How far the two have come apart since the last time that was told, once it is enough to misplace a marker.
    mutating func jump(wall now: Date = Date()) -> TimeInterval? {
        let steadyNow = steady.now
        let apart = now.timeIntervalSince(wall) - instant.duration(to: steadyNow) / .seconds(1)
        guard abs(apart) > 0.25 else { return nil }
        wall = now
        instant = steadyNow
        return apart
    }
}

struct RecordingSession: Equatable, Sendable {
    /// Why a take's text zone has no live words: the transcript comes after Stop, or the session stopped partway.
    enum LiveTextNote: Equatable, Sendable {
        case unavailable(String)
        case stopped
        /// The take records while the live model is still loading; its words follow.
        case loading
    }

    /// A model still downloading under a take that is already recording.
    struct ModelDownload: Equatable, Sendable {
        var name: String
        var fraction: Double
    }

    enum Arming: Equatable, Sendable {
        case countIn(remaining: Int)
        case startingCapture
        case preparingModel(name: String, download: Double?)
    }

    enum State: Equatable, Sendable {
        case arming(Arming)
        case recording
        case paused(since: Date)
        case finishing
        case transcribing(progress: Double?)
        case done(entryID: String?)
        case failed(message: String)
    }

    /// What a failed take was doing when it failed, so its banner can say whether the recording or its transcription went wrong.
    enum FailedWhile: Equatable, Sendable {
        case starting
        case recording
        case transcribing
    }

    /// A privacy permission a take was refused for, so its banner can open the pane that grants it.
    enum Permission: Equatable, Sendable {
        case microphone
        case screenRecording
        case systemAudioRecording
    }

    /// What Retry needs of a take whose audio was saved but not transcribed.
    struct Failure: Equatable, Sendable {
        let audioURL: URL
        /// The save that put the take in the library, so Retry fills in that entry instead of adding a twin.
        let save: Task<LibraryEntry, any Error>?
        /// The take's checkpoint, which a Retry from the working file retires once its own is on disk.
        let recovery: Int?
        let title: String
        let category: EntryCategory
        let source: EntrySource
        var annotations: AppModel.TakeAnnotations
    }

    private static let markerDedupeWindow: TimeInterval = 1

    let takeID: Int
    let source: AppModel.RecordSource
    var category: EntryCategory
    var title: String
    /// `.user` once the title is one the user typed; nil while it is the generated name.
    var titleSource: TitleSource?
    /// The moment the generated name is stamped with: when the take began.
    let titleDate: Date
    var device: String?
    var sourceAppBundleID: String?
    /// The recording asked for while this one finishes; another press of the shortcut, or Cancel, takes it back.
    var nextStart: Task<Void, Never>?
    /// The library folder the take was started in; it lands there.
    var folderID: UUID?
    /// The guests of the calendar event the take started during, offered first when its speakers are named.
    var speakerCandidates: [SpeakerCandidate] = []
    var isStreaming: Bool
    /// The take's Stop saves its audio without a transcript, so no words show while it records.
    var savesAudioOnly = false
    /// A Mac take shows its words as it records; its own flag, so `isStreaming` keeps meaning a take that streams from the mic.
    var hasLiveText = false
    /// A mic take on a model that can't stream shows its words from a session beside its capture; the full pass at Stop writes its transcript.
    var livePreview = false
    var liveTextNote: LiveTextNote?
    var modelDownload: ModelDownload?
    /// The live session has more than 20 s of heard audio it hasn't decoded yet.
    var liveBehind = false
    var audioURL: URL?
    /// Set with a failure that kept audio, for its Retry; it lasts as long as the session.
    var failure: Failure?
    var missingPermission: Permission?
    /// The refusal may be a grant macOS shows as on but no longer honours, so the banner offers Reset and ask again.
    var permissionMayBeStale = false
    /// The model that didn't load, so the banner offers to download it again.
    var brokenModel: String?
    private(set) var state: State
    private(set) var startedAt: Date?
    private(set) var pausedTotal: TimeInterval
    private(set) var endedElapsed: TimeInterval?
    private(set) var markers: [TimeInterval]
    /// One per marker, in the same order; nil for a plain marker.
    private(set) var markerLabels: [String?]
    private(set) var pauses: [TimeInterval]
    /// What the notepad holds, in the order the lines were begun.
    private(set) var notes: [TakeNote]
    /// The save that took the take to the library, notes and all, or the last write of what was typed after it.
    private(set) var save: Task<LibraryEntry, any Error>?
    /// The lines written, changed or emptied since a save took the notes.
    private(set) var unsavedNotes: Set<TakeNote.ID>
    /// The checkpoint that follows the take once Stop let go of its capture, so what is typed while it transcribes is in it too.
    var recovery: Int?
    private(set) var failedWhile: FailedWhile?
    /// The notepad has the keyboard.
    var notepadHasKeyboard = false
    /// The take landed while it did: its Stage stays up until the notepad lets go.
    private(set) var waitsForNotepad = false

    init(
        takeID: Int, source: AppModel.RecordSource, category: EntryCategory, title: String, isStreaming: Bool, arming: Arming,
        titleDate: Date = Date()
    ) {
        self.takeID = takeID
        self.source = source
        self.category = category
        self.title = title
        self.titleSource = nil
        self.titleDate = titleDate
        self.device = nil
        self.sourceAppBundleID = nil
        self.isStreaming = isStreaming
        self.audioURL = nil
        self.failure = nil
        self.missingPermission = nil
        self.permissionMayBeStale = false
        self.state = .arming(arming)
        self.startedAt = nil
        self.pausedTotal = 0
        self.endedElapsed = nil
        self.markers = []
        self.markerLabels = []
        self.pauses = []
        self.notes = []
        self.save = nil
        self.unsavedNotes = []
        self.failedWhile = nil
    }

    var isArming: Bool {
        if case .arming = state { return true }
        return false
    }

    /// Counting in: the take hasn't named or opened its input yet.
    var isCountingIn: Bool {
        if case .arming(.countIn) = state { return true }
        return false
    }

    var isPaused: Bool {
        if case .paused = state { return true }
        return false
    }

    var isCapturing: Bool {
        state == .recording || isPaused
    }

    var isRunning: Bool {
        isArming || state == .recording || isPaused || state == .finishing
    }

    var isTranscribing: Bool {
        if case .transcribing = state { return true }
        return false
    }

    /// The take's one generated name, from when it began and its category now.
    var generatedTitle: String {
        AppModel.liveRecordingTitle(category: category, endedAt: titleDate)
    }

    var isOver: Bool {
        switch state {
        case .done, .failed: return true
        default: return false
        }
    }

    var failureMessage: String? {
        guard case .failed(let message) = state else { return nil }
        return message
    }

    func elapsed(at now: Date) -> TimeInterval {
        if let endedElapsed { return endedElapsed }
        guard let startedAt else { return 0 }
        let runningPause: TimeInterval
        if case .paused(let since) = state {
            runningPause = max(0, now.timeIntervalSince(since))
        } else {
            runningPause = 0
        }
        return max(0, now.timeIntervalSince(startedAt) - pausedTotal - runningPause)
    }

    /// The Stage lays the take out for words coming in as it records, whichever session brings them.
    var wordsShowLive: Bool { isStreaming || livePreview }

    /// Finishing counts as recording while a take's file is still closing; a live take finishes its words then, so a failure there is its transcription's.
    private var failurePoint: FailedWhile {
        if isArming { return .starting }
        if isTranscribing || (state == .finishing && isStreaming) { return .transcribing }
        return .recording
    }

    /// A title the user typed becomes the take's own; an empty one gives it its generated name back.
    mutating func rename(_ typed: String) {
        if typed.isEmpty {
            guard titleSource != nil else { return }
            titleSource = nil
            title = generatedTitle
        } else if typed != title {
            title = typed
            titleSource = .user
        }
    }

    @discardableResult
    mutating func arm(_ arming: Arming) -> Bool {
        guard isArming else { return false }
        state = .arming(arming)
        return true
    }

    @discardableResult
    mutating func markCapturing(at date: Date) -> Bool {
        guard isArming else { return false }
        if case .arming(.preparingModel(let name, let fraction?)) = state { modelDownload = ModelDownload(name: name, fraction: fraction) }
        startedAt = date
        state = .recording
        return true
    }

    /// The Mac's clock was set, or the Mac slept: the take's own dates move along, so its time, markers and notes go on from where they were.
    mutating func clockMoved(by jump: TimeInterval) {
        startedAt = startedAt?.addingTimeInterval(jump)
        if case .paused(let since) = state { state = .paused(since: since.addingTimeInterval(jump)) }
    }

    @discardableResult
    mutating func pause(at date: Date) -> Bool {
        guard state == .recording else { return false }
        pauses.append(elapsed(at: date))
        state = .paused(since: date)
        return true
    }

    @discardableResult
    mutating func resume(at date: Date) -> Bool {
        guard case .paused(let since) = state else { return false }
        pausedTotal += date.timeIntervalSince(since)
        state = .recording
        return true
    }

    @discardableResult
    mutating func addMarker(at date: Date, label: String? = nil) -> TimeInterval? {
        guard state == .recording || isPaused else { return nil }
        let mark = elapsed(at: date)
        if let last = markers.last, abs(mark - last) < Self.markerDedupeWindow { return nil }
        markers.append(mark)
        markerLabels.append(MarkerLabels.cleaned(label))
        return mark
    }

    /// The notepad takes words from the take's first sound until it lands, and on after a failure.
    var takesNotes: Bool {
        switch state {
        case .recording, .paused, .finishing, .transcribing: true
        case .failed: failedWhile != .starting
        case .done: waitsForNotepad
        case .arming: false
        }
    }

    /// A line gets its time with its first character and keeps it; one emptied stays until it is left.
    @discardableResult
    mutating func writeNote(_ id: TakeNote.ID, text: String, at date: Date) -> Bool {
        guard takesNotes else { return false }
        if let index = notes.firstIndex(where: { $0.id == id }) {
            guard notes[index].text != text else { return false }
            notes[index].text = text
        } else {
            guard text.contains(where: { !$0.isWhitespace }) else { return false }
            notes.append(TakeNote(id: id, time: elapsed(at: date), text: text))
        }
        unsavedNotes.insert(id)
        failure?.annotations.notes = notes.tidied()
        return true
    }

    mutating func dropBlankNotes() {
        notes.removeAll { !$0.text.contains { !$0.isWhitespace } }
    }

    /// `save` takes the notes as they stand.
    mutating func notesGo(with save: Task<LibraryEntry, any Error>) {
        self.save = save
        unsavedNotes = []
    }

    /// What the save since the last change left out; a line that is gone comes as a blank one.
    var lateNotes: [TakeNote] {
        let kept = notes.filter { unsavedNotes.contains($0.id) }
        return kept + unsavedNotes.subtracting(kept.map(\.id)).map { TakeNote(id: $0, time: 0, text: "") }
    }

    mutating func notesStayUnsaved(_ lines: [TakeNote]) {
        unsavedNotes.formUnion(lines.map(\.id))
    }

    mutating func waitForNotepad() {
        if notepadHasKeyboard, !isOver { waitsForNotepad = true }
    }

    mutating func stopWaitingForNotepad() {
        waitsForNotepad = false
    }

    var newestMarkerLabel: String? {
        markerLabels.last ?? nil
    }

    @discardableResult
    mutating func finish(at date: Date) -> Bool {
        guard state == .recording || isPaused else { return false }
        endedElapsed = elapsed(at: date)
        state = .finishing
        return true
    }

    @discardableResult
    mutating func transcribing(progress: Double?) -> Bool {
        switch state {
        case .finishing, .transcribing:
            state = .transcribing(progress: progress)
            return true
        default:
            return false
        }
    }

    mutating func land(entryID: String?, at date: Date = Date()) {
        if case .failed = state { return }
        if isCapturing { endedElapsed = elapsed(at: date) }
        state = .done(entryID: entryID)
    }

    mutating func fail(_ message: String, at date: Date = Date()) {
        if case .done = state, !waitsForNotepad { return }
        waitsForNotepad = false
        if !isOver { failedWhile = failurePoint }
        if isCapturing { endedElapsed = elapsed(at: date) }
        state = .failed(message: message)
    }
}

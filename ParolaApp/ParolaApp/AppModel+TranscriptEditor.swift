import Foundation
import ParolaCore

extension AppModel {
    var canEditTranscriptText: Bool {
        transcriptEditorEnabled && selectedEntryID != nil && hasTranscript && !transcriptIsEmpty && !keyWindowIsViewer
            && transcriptEditLockReason == nil
    }

    var transcriptEditLockReason: String? {
        guard let entryID = selectedEntryID else { return nil }
        if entryTrims.isBusy(entryID) { return String(localized: "You can edit once the trim finishes.") }
        guard retranscribeRequest?.entryID == entryID else { return nil }
        return String(localized: "You can edit once Transcribe Again finishes.")
    }

    func setEditingTranscriptText(_ editing: Bool) {
        guard editing else {
            isEditingTranscriptText = false
            return
        }
        guard canEditTranscriptText else { return }
        if settings.transcriptDisplayMode != .transcript || transcriptPaneMode != .transcript { showTranscriptLayout(.transcript) }
        isEditingTranscriptText = true
    }

    var transcriptChecksSpelling: Bool {
        get { transcriptSpellingChoice ?? defaults.bool(forKey: TranscriptEditorTextView.spellCheckKey) }
        set {
            transcriptSpellingChoice = newValue
            defaults.set(newValue, forKey: TranscriptEditorTextView.spellCheckKey)
        }
    }

    func flushTranscriptText() {
        transcriptTextFlush?.run()
    }

    @discardableResult
    func commitTranscriptText(
        entryID: LibraryEntry.ID?, runs: [TranscriptTextRun], layout: TranscriptParagraphBuilder.Options, actionName: String,
        basis: [TranscriptSegment]? = nil, resume: TranscriptTextReconcile.Resume? = nil
    ) -> TranscriptTextReconcile.Outcome? {
        guard entryID == selectedEntryID, var t = transcript else { return nil }
        var runs = runs
        if let basis, basis != t.segments {
            guard let moved = Self.moved(runs, from: basis, to: t.segments) else {
                exportNotice = ExportNotice(
                    message: String(localized: "The transcript changed while you were typing. Your last words aren't in it."),
                    failures: [], folder: nil, tone: .failure
                )
                return nil
            }
            runs = moved
        }
        let resume = basis == t.segments ? resume : nil
        guard var outcome = TranscriptTextReconcile.apply(segments: t.segments, runs: runs, layout: layout, resume: resume) else { return nil }
        outcome.segments = Self.keepingOneSegment(outcome.segments, from: t.segments)
        t.segments = outcome.segments
        t.updateTranslations { translation in
            var translation = outcome.remaps.reduce(translation) { $1.translation($0) ?? $0 }
            for id in outcome.retextedIDs { translation.segments[id] = nil }
            return translation
        }
        let favorites = favoriteSegmentIDs
        let notes = segmentNotesByID
        if let current = currentSegmentID, !outcome.segments.contains(where: { $0.id == current }) { currentSegmentID = nil }
        applyTranscriptEdit(
            t,
            actionName: actionName,
            favorites: (favorites, outcome.remaps.reduce(favorites) { $1.favorites($0) }),
            notes: (notes, outcome.remaps.reduce(notes) { $1.notes($0) })
        )
        return outcome
    }
}

extension AppModel {
    /// Text typed on `old` for the segments that took its place: nil when one of them no longer says the same, else with the speakers they have now.
    nonisolated static func moved(
        _ runs: [TranscriptTextRun], from old: [TranscriptSegment], to new: [TranscriptSegment]
    ) -> [TranscriptTextRun]? {
        let ids = Set(runs.map(\.segmentID))
        let before = Dictionary(old.lazy.filter { ids.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let now = Dictionary(new.lazy.filter { ids.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var moved = runs
        for index in runs.indices {
            guard let was = before[runs[index].segmentID] else { continue }
            guard let current = now[was.id], current.text == was.text, current.start == was.start else { return nil }
            if runs[index].speaker == was.speaker { moved[index].speaker = current.speaker }
        }
        return moved
    }

    // Text deleted down to nothing leaves one blank segment over the old span, so the editor keeps a paragraph to type into.
    nonisolated static func keepingOneSegment(_ segments: [TranscriptSegment], from old: [TranscriptSegment]) -> [TranscriptSegment] {
        func hasText(_ segment: TranscriptSegment) -> Bool { !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !segments.contains(where: hasText), let first = old.first(where: hasText), let last = old.last(where: hasText) else { return segments }
        let id = (old.map(\.id) + segments.map(\.id)).max().map { $0 + 1 } ?? 0
        return [TranscriptSegment(id: id, start: first.start, end: last.end, text: "", speaker: first.speaker)] + segments
    }

    func observeTranscriptEditorDefault() {
        transcriptEditorEnabled = defaults.bool(forKey: Self.transcriptEditorEnabledKey)
        transcriptEditorObserver = DefaultsKeyObserver(defaults: defaults, key: Self.transcriptEditorEnabledKey) { [weak self] in
            guard let self else { return }
            let enabled = defaults.bool(forKey: Self.transcriptEditorEnabledKey)
            guard enabled != transcriptEditorEnabled else { return }
            transcriptEditorEnabled = enabled
            if !enabled { isEditingTranscriptText = false }
        }
    }
}

final class DefaultsKeyObserver: NSObject {
    private let defaults: UserDefaults
    private let key: String
    private let changed: @MainActor @Sendable () -> Void

    init(defaults: UserDefaults, key: String, changed: @escaping @MainActor @Sendable () -> Void) {
        self.defaults = defaults
        self.key = key
        self.changed = changed
        super.init()
        defaults.addObserver(self, forKeyPath: key, options: [.new], context: nil)
    }

    deinit {
        defaults.removeObserver(self, forKeyPath: key)
    }

    override func observeValue(
        forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?
    ) {
        let changed = changed
        Task { @MainActor in changed() }
    }
}

struct TranscriptTextFlush {
    let owner: ObjectIdentifier
    let run: @MainActor () -> Void
}

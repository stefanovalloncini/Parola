import AppKit
import ParolaCore

/// Flags and chapters the user sets while listening: flags live on the library entry, chapters on the transcript.
extension AppModel {
    // MARK: - Flags

    /// Flags are kept on the library entry, so a batch result, fetched subtitles or a restored take has nowhere to put them.
    var canAddFlags: Bool { selectedEntryID != nil && transcript != nil }

    /// In full screen a badge says so, since the faded controls show nothing.
    func addFlagAtPlayhead() {
        guard canAddFlags, let flag = addFlag(at: playback.playerTime) else { return }
        fullscreenVideo.showBadge(VideoBadge(kind: .flagAdded, time: flag.time))
    }

    @discardableResult
    func addFlag(at seconds: Double) -> EntryFlag? {
        guard canAddFlags, seconds.isFinite else { return nil }
        let flag = EntryFlag(time: max(0, seconds))
        replaceFlags(selectedEntryFlags + [flag], actionName: String(localized: "Add Flag"))
        return flag
    }

    func deleteFlag(_ id: EntryFlag.ID) {
        replaceFlags(selectedEntryFlags.filter { $0.id != id }, actionName: String(localized: "Delete Flag"))
    }

    func renameFlag(_ id: EntryFlag.ID, to label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let flags = selectedEntryFlags.map { flag in
            guard flag.id == id else { return flag }
            var renamed = flag
            renamed.label = trimmed.isEmpty ? nil : trimmed
            return renamed
        }
        replaceFlags(flags, actionName: String(localized: "Rename Flag"))
    }

    /// The one write path for the open entry's flags: shown at once, written in order, and undone by putting the list back.
    func replaceFlags(_ flags: [EntryFlag], actionName: String) {
        guard let entryID = selectedEntryID else { return }
        let before = selectedEntryFlags
        let after = flags.sortedByTime()
        guard before != after else { return }
        registerUndoStep(actionName: actionName, target: flagUndoTarget) { model in
            guard model.selectedEntryID == entryID else { return }
            model.replaceFlags(before, actionName: actionName)
        }
        selectedEntryFlags = after
        pendingFlags = (entryID, after)
        segmentMarkWritesInFlight += 1
        flagWritesInFlight += 1
        let previous = flagWrites
        flagWrites = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                try await library.setFlags(after, for: entryID)
            } catch {
                warn(FailureText.message(for: error), title: .flagNotSaved)
                flagWriteFailed = true
            }
            segmentMarkWritesInFlight -= 1
            flagWritesInFlight -= 1
            guard flagWritesInFlight == 0 else { return }
            // The screen goes back to the disk, so the flag steps would undo lists that never landed.
            if flagWriteFailed {
                flagWriteFailed = false
                undoManager?.removeAllActions(withTarget: flagUndoTarget)
            }
            // Read back what the disk holds; a failed write changes no entry, so the refresh alone wouldn't run the mirror.
            pendingFlags = nil
            await refreshLibraryAndWait()
            updateSelectedEntryMirrors()
        }
    }

    /// Next or previous flag in the window with the keys, keeping play or pause as it was.
    func jumpToFlag(forward: Bool) {
        let playback = keyWindowPlayback
        guard playback.player != nil else { return }
        let flags = keyViewerSession?.flags ?? selectedEntryFlags
        let now = playback.playerTime
        let target = forward ? flags.next(after: now) : flags.previous(before: now)
        guard let target else { return }
        playback.jump(toSeconds: target.time)
    }

    var keyWindowHasFlags: Bool {
        !(keyViewerSession?.flags ?? selectedEntryFlags).isEmpty
    }

    /// The key window's flags, one line each with the chapter or the words there, as a video description takes them.
    func copyFlagsAsTimestamps(pasteboard: NSPasteboard = .general) {
        let session = keyViewerSession
        let flags = session?.flags ?? selectedEntryFlags
        guard !flags.isEmpty else { return }
        let chapters = session.map { $0.transcript?.chapters ?? [] } ?? smartChapters
        let segments = session.map { $0.transcript?.segments ?? [] } ?? transcript?.segments ?? []
        PersonalDataHider.copy(
            FlagTimestamps.text(for: flags, chapters: chapters, segments: segments), of: session.map(\.transcript) ?? transcript, from: self, to: pasteboard
        )
    }

    // MARK: - Times

    /// The playhead as text, 12:34 or 1:02:03; in full screen a badge says so, elsewhere nothing does, as with Copy Link.
    func copyTime(of playback: TranscriptPlayback, pasteboard: NSPasteboard = .general) {
        // Rounded as the time labels round it, so a click on one copies what it reads.
        let time = playback.playerTime.rounded()
        TranscriptPasteboard.write(Timecode.format(time), to: pasteboard)
        if playback === self.playback { fullscreenVideo.showBadge(VideoBadge(kind: .copied, time: time)) }
        noteTipUsed(.copyTime)
    }

    func copyPlayheadTime() {
        copyTime(of: keyWindowPlayback)
    }

    func copyTimestamp(of segment: TranscriptSegment, pasteboard: NSPasteboard = .general) {
        TranscriptPasteboard.write(Timecode.format(segment.start), to: pasteboard)
        noteTipUsed(.copyTime)
    }

    // MARK: - Chapters

    /// Chapters live on the transcript, so the main window can mark them on anything it shows; a saved entry keeps them.
    var canEditChapters: Bool { transcript != nil }

    /// Starts a chapter at `seconds` and puts its heading's name field up; a start already taken renames that chapter instead.
    /// From anywhere but the line itself, the transcript scrolls to the heading first, so the field opens where it can be seen.
    func startChapter(at seconds: Double, title: String, revealing: Bool = true) {
        guard canEditChapters, seconds.isFinite else { return }
        let start = max(0, seconds)
        let chapter = smartChapters.first { abs($0.start - start) < 0.5 }
            ?? Chapter(id: "user-\(UUID().uuidString)", title: title, start: start)
        if !smartChapters.contains(chapter) {
            replaceChapters(smartChapters + [chapter], actionName: String(localized: "Start Chapter"))
        }
        // Past the last spoken line a chapter has no heading to hold a name field; the inspector shows it instead.
        guard let transcript, let opening = ChapterPlacement.openings(chapters: [chapter], segments: transcript.segments).keys.first else {
            if revealing { revealInInspector(.chapters) }
            return
        }
        if revealing { pendingRevealSegmentID = opening }
        renamingChapterID = chapter.id
    }

    /// From a line's own menu: its heading lands right above it, already on screen.
    func startChapter(at segment: TranscriptSegment) {
        startChapter(at: segment.start, title: Self.chapterTitle(openingWith: segment.text), revealing: false)
    }

    func startChapterAtPlayhead() {
        let time = playback.playerTime
        let segment = transcript?.segments.first { $0.end > time && !$0.text.allSatisfy(\.isWhitespace) }
        startChapter(at: time, title: segment.map { Self.chapterTitle(openingWith: $0.text) } ?? String(localized: "New Chapter"))
    }

    func renameChapter(_ id: Chapter.ID, to title: String) {
        if renamingChapterID == id { renamingChapterID = nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        replaceChapters(smartChapters.map { chapter in
            guard chapter.id == id else { return chapter }
            var renamed = chapter
            renamed.title = trimmed
            return renamed
        }, actionName: String(localized: "Rename Chapter"))
    }

    func deleteChapter(_ id: Chapter.ID) {
        if renamingChapterID == id { renamingChapterID = nil }
        replaceChapters(smartChapters.filter { $0.id != id }, actionName: String(localized: "Delete Chapter"))
    }

    /// Moves the chapter's start to where the main window's playhead stands.
    func moveChapterStartToPlayhead(_ id: Chapter.ID) {
        let time = max(0, playback.playerTime)
        replaceChapters(smartChapters.map { chapter in
            guard chapter.id == id else { return chapter }
            var moved = chapter
            moved.start = time
            return moved
        }, actionName: String(localized: "Move Chapter Start"))
    }

    /// The one edit path for the chapter list, AI chapters included: shown at once, saved, and undone by putting the list back.
    func replaceChapters(_ chapters: [Chapter], actionName: String) {
        guard transcript != nil else { return }
        let entryID = selectedEntryID
        let artifacts = derivedArtifactsGeneration
        let before = smartChapters
        let after = chapters.sorted { $0.start < $1.start }
        guard before != after else { return }
        registerUndoStep(actionName: actionName) { model in
            guard model.isOnScreen(entryID, askedAt: artifacts) else { return }
            model.replaceChapters(before, actionName: actionName)
        }
        smartChapters = after
        persistChapters(after)
    }

    /// The opening words of the line a chapter starts at, as its first name.
    static func chapterTitle(openingWith text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
        let title = words.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return title.isEmpty ? String(localized: "New Chapter") : title
    }
}

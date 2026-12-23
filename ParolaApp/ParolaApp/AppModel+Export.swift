import AppKit
import Foundation
import ParolaCore

extension AppModel {
    // MARK: - Export

    func openExportSheet() {
        guard transcript != nil else { return }
        // The sheet reopens where it was left this session; the first opening starts from the top preset.
        if !hasChosenExportSpec {
            setExportSpec(exportPresets.first?.spec ?? .standard(for: .txt))
        }
        exportSheetOpen = true
    }

    /// A row's Export…: the entry opens in the main window with the export sheet over it.
    func exportEntryFromLibrary(_ id: LibraryEntry.ID) {
        let opening = loadEntry(id)
        Task { [weak self] in
            guard (try? await opening.value) != nil, let self, selectedEntryID == id else { return }
            openExportSheet()
        }
    }

    func closeExportSheet() {
        exportSheetOpen = false
    }

    /// The one way the sheet's spec changes: the style follows the format and the options the format
    /// cannot honour are dropped, so the preview and the file never disagree.
    func setExportSpec(_ spec: ExportSpec) {
        exportSheetSpec = spec.changing(format: spec.format)
        hasChosenExportSpec = true
    }

    /// `leaving` are the findings the review left as they are; they count for this export alone.
    func exportFromSheet(leaving findings: Set<PersonalDataFinding.ID> = []) {
        exportSheetOpen = false
        var spec = exportSheetSpec
        spec.options.leavesFindings = findings
        pendingExport = spec
    }

    func exportWithPreset(_ id: UUID) {
        guard transcript != nil, let preset = exportPreset(id: id) else { return }
        pendingExport = preset.spec
    }

    func saveExportSheetSpecAsPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        addExportPreset(name: trimmed, spec: exportSheetSpec)
    }

    /// The pasteboard is a parameter, not `.general` reached for inside: a test that wants to read
    /// back what was copied must not have to take the user's clipboard to do it.
    /// The task answers whether the text reached the pasteboard, so the sheet can say Copied.
    @discardableResult
    func copyExportToPasteboard(pasteboard: NSPasteboard, leaving findings: Set<PersonalDataFinding.ID> = []) -> Task<Bool, Never>? {
        guard let transcript = exportSource(for: exportSheetSpec) else { return nil }
        // docx and pdf have no text to paste; the clipboard gets what the preview shows.
        var titled = exportSheetSpec.textRendering
        titled.options.documentTitle = currentTranscriptTitle
        titled.options.leavesFindings = findings
        let rendering = titled
        let entryID = selectedEntryID
        return Task { [weak self] in
            guard let self else { return false }
            var spec = rendering
            spec.options.takeNotes = await storedTakeNotes(of: entryID)
            let outgoing = await PersonalDataHider(self).outgoing(transcript, of: self.transcript, as: spec)
            do {
                let text = try await OffMain.io { try Exporters.exporter(for: outgoing.spec).renderText(outgoing.transcript) }
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                return true
            } catch {
                ParolaLog.error(.export, "copy failed as \(spec.format)", [.error: .error(error)])
                exportNotice = exportFailed(error)
                return false
            }
        }
    }

    /// The loaded transcript as the spec covers it: all of it, or the favorite segments.
    func exportSource(for spec: ExportSpec) -> Transcript? {
        transcript.map { spec.covering($0, favorites: favoriteSegmentIDs) }
    }

    /// Writes the transcript to `url` as the spec describes it. The bridge and the save panel share this.
    /// The count says how much was hidden in it, and is nil while personal data isn't hidden.
    @discardableResult
    func exportTranscript(spec: ExportSpec, to url: URL) async throws -> PersonalDataCount? {
        let outgoing = try await outgoingExport(spec)
        try await Self.write(outgoing.spec, of: outgoing.transcript, to: url)
        return outgoing.count
    }

    /// What an export of the open transcript writes: titled, with its notes, and with personal data hidden when it is to be.
    private func outgoingExport(_ spec: ExportSpec) async throws -> (spec: ExportSpec, transcript: Transcript, count: PersonalDataCount?) {
        guard let transcript = exportSource(for: spec) else { throw ParolaError.ioError("No transcript to export.") }
        var spec = spec
        spec.options.documentTitle = currentTranscriptTitle
        spec.options.takeNotes = await storedTakeNotes(of: selectedEntryID)
        return await PersonalDataHider(self).outgoing(transcript, of: self.transcript, as: spec)
    }

    private static func write(_ spec: ExportSpec, of transcript: Transcript, to url: URL) async throws {
        try await OffMain.io {
            let data = try Exporters.exporter(for: spec).render(transcript)
            try data.write(to: url, options: .atomic)
            OutputMarker.mark(url)
        }
    }

    /// What was written about the recording on screen, as the Markdown export ends with.
    var selectedEntryTakeNotes: [TakeNote] {
        selectedEntryID.flatMap { libraryEntry(id: $0) }?.takeNotes ?? []
    }

    /// An entry's notes as the library keeps them: it has a line at every keystroke, the list in memory only once the keyboard leaves it.
    func storedTakeNotes(of entryID: LibraryEntry.ID?) async -> [TakeNote] {
        guard let entryID else { return [] }
        if let loaded = try? await library.load(entryID) { return loaded.entry.takeNotes }
        return libraryEntry(id: entryID)?.takeNotes ?? []
    }

    /// The notes on lines and the ones written about the recording, in one list by time.
    func exportSegmentNotesAsMarkdown() {
        guard let transcript,
              let entryID = selectedEntryID,
              let entry = libraryEntry(id: entryID) else {
            return
        }
        let notes = entry.segmentNotes
        // The heading is read, the file name is written: only the latter has characters to lose.
        let title = LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles)
        Task { [weak self] in
            guard let self else { return }
            let content = PersonalDataContent(
                transcript: transcript, title: title, takeNotes: await self.storedTakeNotes(of: entryID), segmentNotes: notes
            )
            let outgoing = await PersonalDataHider(self).outgoing(content)
            let fileName = TranscriptShareFile.safeName(for: outgoing.title)
            guard let url = await self.filePicker.chooseSaveDestination(
                suggestedName: "\(fileName)-notes.md",
                allowedTypes: [.plainText]
            ) else { return }
            let body = NotesMarkdownRenderer.render(
                transcript: outgoing.transcript, notes: outgoing.content.segmentNotes, takeNotes: outgoing.content.takeNotes, title: outgoing.title
            )
            await self.tellSaving(url, hiding: outgoing.count, orLog: "notes export failed", failed: self.exportFailed) {
                try await OffMain.io {
                    try Data(body.utf8).write(to: url, options: .atomic)
                    OutputMarker.mark(url)
                }
            }
        }
    }

    /// Writes a file the person asked for and tells how it goes: under way once it takes a while, saved with the way to it, or why it isn't.
    func tellSaving(
        _ file: URL, hiding count: PersonalDataCount? = nil, orLog message: LogMessage, failed: (any Error) -> ExportNotice = { .failed($0) },
        _ write: () async throws -> Void
    ) async {
        let job = sideWork.begin(String(localized: "Saving “\(file.lastPathComponent)”…"))
        defer { sideWork.end(job) }
        do {
            try await write()
            show(.saved(file, hiding: count))
        } catch {
            ParolaLog.error(.export, message, [.error: .error(error)])
            exportNotice = failed(error)
        }
    }

    /// A failed export of the open transcript, tied to its entry so opening another one clears it.
    func exportFailed(_ error: Error) -> ExportNotice {
        var notice = ExportNotice.failed(error)
        notice.entryID = selectedEntryID
        return notice
    }

    /// The failed export of an entry that is no longer open goes, and so does one waiting behind another notice.
    func dropExportNotice(ofOtherThan entryID: LibraryEntry.ID?) {
        if let owner = coveredNotice?.entryID, owner != entryID { coveredNotice = nil }
        if let owner = exportNotice?.entryID, owner != entryID { exportNotice = nil }
    }

    func dismissExportNotice() {
        exportNotice = nil
    }

    /// The Stage on screen with a take has no room for the page's notices and toasts; they wait for the page after it.
    var noticesWaitForStage: Bool { route == .recording && stageHoldsTake }

    /// Raises a notice over the one that is up, which comes back after it if it still waits for the person.
    func show(_ notice: ExportNotice) {
        let covered = exportNotice
        exportNotice = notice
        keepCovered(covered, take: nil)
    }

    /// Keeps what a newer notice went over, to come back once the strip is clear: one that waits to be dismissed, about something other than `takeID`, the newer one's take.
    func keepCovered(_ covered: ExportNotice?, take takeID: Int?) {
        guard let covered, covered.id != exportNotice?.id, !covered.autoDismisses else { return }
        // One that lasts only while a take runs comes back only for the take it names, and only while that take still runs.
        guard !covered.whileTakeRuns || (covered.takeID != nil && covered.takeID == recording?.takeID && takeIsRunning) else { return }
        guard takeID == nil || covered.takeID != takeID else { return }
        coveredNotice = covered
    }

    /// A notice's button: the notice goes first, then its action runs.
    func performNoticeAction(_ action: ExportNotice.Action) {
        dismissExportNotice()
        switch action.handler {
        case .openEntry(let id):
            openEntryFromLibrary(id, inNewWindow: false)
        case .transcribeEntry(let id):
            Task { [weak self] in
                guard let self, (try? await self.openEntry(id)) != nil else { return }
                self.transcribeLoadedEntry()
            }
        case .retryTake(let takeID):
            guard recording?.takeID == takeID else { return }
            retryFailedTake()
        case .showTake(let takeID):
            guard recording?.takeID == takeID else { return }
            showStage()
        case .resumeTake(let takeID):
            guard recording?.takeID == takeID, recording?.isPaused == true else { return }
            resumeTake()
        case .finishTake(let takeID):
            guard recording?.takeID == takeID, recording?.isCapturing == true else { return }
            stopTake()
        case .retrySavedTake(let failure):
            guard !takeIsRunning else {
                noteRunWaitsForTake()
                return
            }
            retryTake(failure)
        case .showSavedTake(let failure):
            Task { [weak self] in
                guard let entry = try? await failure.save?.value else { return }
                self?.openEntryFromLibrary(entry.id, inNewWindow: false)
            }
        case .openRecentlyDeleted:
            openRecentlyDeleted()
        case .revealFile(let file):
            NSWorkspace.shared.activateFileViewerSelecting([file])
        case .retryRun(let retry):
            retryRun(retry)
        case .exportAs(let spec):
            guard transcript != nil else { return }
            setExportSpec(spec)
            exportSheetOpen = true
        case .showAnswer(let answer, let entryID):
            Task { [weak self] in
                guard let self, (try? await self.openEntry(entryID)) != nil else { return }
                self.promptOutput = answer
            }
        case .saveAgain(let unsaved):
            saveAgain(unsaved)
        }
    }

    /// A failed run's Retry, from its notice: the run starts again on its page, or waits for a take as a file or a link handed over during it does, so the Retry outlives its notice.
    func retryRun(_ retry: RunRetry) {
        switch retry {
        case .file(let url, let translateOverride):
            guard !takeIsRunning else {
                deferredArrivals.append(url)
                noteRunWaitsForTake()
                return
            }
            // As for a file handed over now: a run beside the batch would fight it for the phase.
            guard !batchIsRunning else {
                importBatchFiles([url])
                return
            }
            showRunPage()
            beginFileTranscription(fileURL: url, translateOverride: translateOverride)
        case .link(.transcribe(let link)):
            showLinkRunPage()
            transcribeYouTube(urlString: link)
        case .link(.subtitles(let link)):
            showLinkRunPage()
            fetchYouTubeSubs(urlString: link)
        case .watched(let arrival):
            requeueWatchedFile(arrival)
        case .rerun(let rerun, _):
            Task { [weak self] in
                guard let self else { return }
                if !foregroundIsHeld { _ = try? await openEntry(rerun.entryID) }
                runDeferredRerun(rerun)
                guard deferredReruns.contains(rerun) else { return }
                if takeIsRunning { noteRunWaitsForTake() } else { noteArrivalWaitsForRun() }
            }
        }
    }

    func jumpToNextSpeaker() {
        guard let transcript, !transcript.segments.isEmpty else { return }
        let segments = transcript.segments
        let startIdx: Int
        if let current = currentSegmentID,
           let idx = segments.firstIndex(where: { $0.id == current }) {
            startIdx = idx
        } else {
            startIdx = -1
        }
        let currentSpeaker = startIdx >= 0 ? segments[startIdx].speaker : nil
        for offset in 1..<segments.count {
            let idx = (startIdx + offset) % segments.count
            if segments[idx].speaker != currentSpeaker, segments[idx].speaker != nil {
                seek(to: segments[idx])
                return
            }
        }
    }

    /// A take still playing from its working file goes by its own title, never the file's name.
    var transcriptHeaderTitle: String {
        let entry = selectedEntryID.flatMap { libraryEntry(id: $0) }
        return recordedTakeTitle(playing: sourceFileURL) ?? Self.transcriptDisplayTitle(
            sourceFileURL: sourceFileURL,
            entry: entry,
            showsAITitle: settings.showAITitles,
            fallback: String(localized: "Untitled"),
            entryIsTheTranscript: entry != nil && entry?.id == savedTranscriptEntryID
        )
    }

    /// The transcript's name while the main window shows it; nil on any other page.
    var shownTranscriptTitle: String? {
        guard route == .transcript, hasTranscript, !isBrowsingLibrary, case .ready = transcriptRoutePhase else { return nil }
        return transcriptHeaderTitle
    }

    var currentTranscriptTitle: String {
        let entry = selectedEntryID.flatMap { libraryEntry(id: $0) }
        return recordedTakeTitle(playing: sourceFileURL) ?? Self.transcriptDisplayTitle(
            sourceFileURL: sourceFileURL,
            entry: entry,
            showsAITitle: settings.showAITitles,
            fallback: String(localized: "Transcript"),
            entryIsTheTranscript: entry != nil && entry?.id == savedTranscriptEntryID
        )
    }

    func shareTranscriptViaMail() {
        guard let transcript else { return }
        let title = currentTranscriptTitle
        Task {
            let outgoing = await PersonalDataHider(self).outgoing(transcript, title: title)
            openMailDraft(title: outgoing.title, body: await TranscriptMail.body(of: outgoing.transcript))
            PersonalDataHider.note(outgoing.count, on: self)
        }
    }

    /// A draft in Mail with the text as its message, or as an attached file when it is too long for one.
    func openMailDraft(title: String, body: String) {
        if TranscriptMail.fitsInBody(body) {
            openMailMessage(title: title, body: body)
        } else {
            composeMail(title: title, attaching: body)
        }
    }

    private func openMailMessage(title: String, body: String) {
        guard let url = TranscriptMail.mailtoURL(title: title, body: body) else { return }
        NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in
                ParolaLog.error(.export, "mail failed", [.error: .error(error)])
                self?.exportNotice = .mailFailed(error)
            }
        }
    }

    private func composeMail(title: String, attaching text: String) {
        let fileURL: URL
        do {
            fileURL = try TranscriptShareFile.write(title: title, text: text)
        } catch {
            ParolaLog.error(.export, "mail attachment failed", [.error: .error(error)])
            exportNotice = exportFailed(error)
            return
        }
        guard let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: [fileURL]) else {
            showSharePicker(for: fileURL)
            return
        }
        service.subject = title
        service.perform(withItems: [fileURL])
    }

    func shareTranscriptAsTextFile() {
        guard let transcript else { return }
        let title = currentTranscriptTitle
        Task {
            let outgoing = await PersonalDataHider(self).outgoing(transcript, title: title)
            let text = await Self.plainText(of: outgoing.transcript)
            let fileURL: URL
            do {
                fileURL = try TranscriptShareFile.write(title: outgoing.title, text: text)
            } catch {
                ParolaLog.error(.export, "share file failed", [.error: .error(error)])
                exportNotice = exportFailed(error)
                return
            }
            PersonalDataHider.note(outgoing.count, on: self)
            showSharePicker(for: fileURL)
        }
    }

    private func showSharePicker(for fileURL: URL) {
        guard let anchorView = (NSApp.keyWindow ?? NSApp.mainWindow)?.contentView else { return }
        let picker = NSSharingServicePicker(items: [fileURL])
        let anchor = NSRect(x: anchorView.bounds.midX, y: anchorView.bounds.maxY - 1, width: 1, height: 1)
        picker.show(relativeTo: anchor, of: anchorView, preferredEdge: .minY)
    }

    /// Copy Transcript's text, which Share… hands out too; a long one is built off the main actor.
    static func plainText(of transcript: Transcript) async -> String {
        guard transcript.segments.count > TranscriptDerive.synchronousCap else {
            return TranscriptParagraphRule.plainText(of: transcript)
        }
        return await Task.detached(priority: .userInitiated) { TranscriptParagraphRule.plainText(of: transcript) }.value
    }

    func copyTranscriptAsPlainText(_ transcript: Transcript, to pasteboard: NSPasteboard = .general) async {
        let outgoing = await PersonalDataHider(self).outgoing(transcript)
        let text = await Self.plainText(of: outgoing.transcript)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        PersonalDataHider.note(outgoing.count, on: self)
    }

    /// The web address a link transcription came from; nil for an entry made from a file or a recording.
    nonisolated static func sourceLink(of entry: LibraryEntry) -> URL? {
        entry.sourceLink.flatMap(URL.init(string:))
    }

    func copySourceLink(of entryID: LibraryEntry.ID, to pasteboard: NSPasteboard = .general) {
        guard let link = libraryEntry(id: entryID).flatMap(Self.sourceLink) else { return }
        pasteboard.clearContents()
        pasteboard.setString(link.absoluteString, forType: .string)
        pasteboard.setString(link.absoluteString, forType: .URL)
    }

    func copyTranscript(to pasteboard: NSPasteboard = .general) async {
        guard let transcript else { return }
        await copyTranscriptAsPlainText(transcript, to: pasteboard)
    }

    func copyTranscriptToPasteboard(withTimestamps: Bool, favoritesOnly: Bool = false, pasteboard: NSPasteboard) {
        guard let transcript else { return }
        let favorites = favoriteSegmentIDs
        Task {
            var chosen = transcript
            if favoritesOnly {
                chosen.segments = chosen.segments.filter { favorites.contains($0.id) }
            }
            let outgoing = await PersonalDataHider(self).outgoing(
                PersonalDataContent(transcript: chosen), within: favoritesOnly ? PersonalDataContent(transcript: transcript) : nil
            )
            do {
                let text = try await OffMain.io({
                    withTimestamps ? TranscriptTimestampedText.render(outgoing.transcript) : outgoing.transcript.text
                })
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                PersonalDataHider.note(outgoing.count, on: self)
            } catch {
                ParolaLog.error(.export, "copy failed", [.error: .error(error)])
                exportNotice = exportFailed(error)
            }
        }
    }

    func copyTranscriptAsFormat(_ format: ExportFormat, pasteboard: NSPasteboard = .general) {
        guard let transcript else { return }
        let title = currentTranscriptTitle
        let entryID = selectedEntryID
        Task {
            let exporter = makeExporter(for: format, documentTitle: title, takeNotes: await storedTakeNotes(of: entryID))
            let outgoing = await PersonalDataHider(self).outgoing(transcript, as: exporter.spec)
            do {
                let data = try await OffMain.io({ try Exporters.exporter(for: outgoing.spec).render(outgoing.transcript) })
                guard let text = String(data: data, encoding: .utf8) else { return }
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
                PersonalDataHider.note(outgoing.count, on: self)
            } catch {
                ParolaLog.error(.export, "copy failed as \(format)", [.error: .error(error)])
                exportNotice = exportFailed(error)
            }
        }
    }

    func printTranscript() {
        guard let transcript else { return }
        let title = currentTranscriptTitle
        guard PersonalDataHider(self).isOn else {
            showPrintPanel(for: transcript, title: title)
            return
        }
        Task {
            let outgoing = await PersonalDataHider(self).outgoing(transcript, title: title)
            PersonalDataHider.note(outgoing.count, on: self)
            showPrintPanel(for: outgoing.transcript, title: outgoing.title)
        }
    }

    private func showPrintPanel(for transcript: Transcript, title: String) {
        let attributed = Self.makePrintableAttributedString(for: transcript, title: title)

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 612, height: 792))
        textView.isEditable = false
        textView.textContainerInset = NSSize(width: 36, height: 48)
        textView.textStorage?.setAttributedString(attributed)

        let printInfo = NSPrintInfo.shared
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        printInfo.topMargin = 36
        printInfo.bottomMargin = 36
        printInfo.leftMargin = 36
        printInfo.rightMargin = 36

        let operation = NSPrintOperation(view: textView, printInfo: printInfo)
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.jobTitle = title
        operation.run()
    }

    private static func makePrintableAttributedString(for transcript: Transcript, title: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 18),
            .foregroundColor: NSColor.labelColor,
        ]
        result.append(NSAttributedString(string: title + "\n\n", attributes: titleAttrs))

        let stampAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.labelColor,
        ]
        let speakerAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ]

        for segment in transcript.segments {
            result.append(NSAttributedString(string: Timecode.format(segment.start) + "  ", attributes: stampAttrs))
            if let speaker = segment.speaker {
                result.append(NSAttributedString(string: speaker + ": ", attributes: speakerAttrs))
            }
            result.append(NSAttributedString(string: segment.text.trimmingCharacters(in: .whitespaces) + "\n\n", attributes: bodyAttrs))
        }
        return result
    }

    func performExport(_ spec: ExportSpec) {
        guard transcript != nil else { return }
        let entryID = selectedEntryID
        Task { [weak self] in
            guard let self else { return }
            // The panel's file name waits for the search that hides personal data in it.
            let preparing = self.sideWork.begin(String(localized: "Preparing…"), holdsQuit: false)
            let prepared = try? await self.outgoingExport(spec)
            self.sideWork.end(preparing)
            guard let outgoing = prepared else { return }
            let name = TranscriptShareFile.safeName(for: outgoing.spec.options.documentTitle ?? "")
            guard let url = await self.filePicker.chooseSaveDestination(
                suggestedName: "\(name).\(spec.format.fileExtension)",
                // Unconstrained: most export formats (docx, pdf, csv, srt, ...) don't conform to
                // .plainText, and a constrained panel rewrites their extension to .txt.
                allowedTypes: []
            ) else { return }
            let failed: (any Error) -> ExportNotice = { error in
                var notice = ExportNotice.failed(error, exporting: spec)
                notice.entryID = entryID
                return notice
            }
            await self.tellSaving(url, hiding: outgoing.count, orLog: "export failed as \(spec.format)", failed: failed) {
                try await Self.write(outgoing.spec, of: outgoing.transcript, to: url)
            }
        }
    }

    /// The spec the saved export settings describe for a format.
    func exportSpec(for format: ExportFormat, includeTimestamps: Bool? = nil) -> ExportSpec {
        var spec = ExportSpec.standard(for: format)
        switch format {
        case .txt:
            spec.options.timestamps = includeTimestamps ?? settings.txtExportTimestamps
        case .md:
            spec.options.timestamps = includeTimestamps ?? settings.markdownTimestamps
        case .html:
            spec.options.timestamps = includeTimestamps ?? spec.options.timestamps
            spec.options.htmlTheme = HtmlExportTheme(rawValue: settings.htmlExportThemeRaw) ?? .light
        case .srt, .vtt:
            spec.options.captionLength = settings.subtitleCaptionLength
        default:
            break
        }
        return spec
    }

    func makeExporter(
        for format: ExportFormat, includeTimestamps: Bool? = nil, documentTitle: String? = nil, takeNotes: [TakeNote] = []
    ) -> TranscriptExporter {
        var spec = exportSpec(for: format, includeTimestamps: includeTimestamps)
        spec.options.documentTitle = documentTitle
        spec.options.takeNotes = takeNotes
        return Exporters.exporter(for: spec)
    }
}

import Foundation
import ParolaCore

/// A dismissible strip over whatever page is open: an export's count, a failed library mutation, or a failure from another page.
struct ExportNotice: Equatable, Identifiable {
    enum Tone: Equatable {
        case success, info, failure
    }

    struct Failure: Equatable {
        let name: String
        let reason: String
    }

    struct Action: Equatable, Identifiable {
        enum Handler: Equatable {
            case openEntry(LibraryEntry.ID)
            case transcribeEntry(LibraryEntry.ID)
            /// A failed take's Retry, for that take only.
            case retryTake(Int)
            /// Back to a failed take's Stage.
            case showTake(Int)
            /// Picks up a paused take where it stopped.
            case resumeTake(Int)
            /// Stops a take, as its Stop does.
            case finishTake(Int)
            /// Retry for a failed take a newer take has replaced on the Stage: it runs again from what the failure saved.
            case retrySavedTake(RecordingSession.Failure)
            /// Opens what a failed take saved, once a newer take has replaced it on the Stage.
            case showSavedTake(RecordingSession.Failure)
            case openRecentlyDeleted
            /// Reveals a file in the Finder, as a microphone track Parola keeps.
            case revealFile(URL)
            /// Runs again a file or link run that failed after the user moved on.
            case retryRun(AppModel.RunRetry)
            /// Reopens the export sheet in the format a failed export used, to pick another place.
            case exportAs(ExportSpec)
            /// Shows a prompt's answer that came while another page was up, over the transcript it was asked of.
            case showAnswer(AppModel.PromptOutput, LibraryEntry.ID)
            /// Writes a transcript the library couldn't take once more.
            case saveAgain(UnsavedTranscript)

            var takeID: Int? {
                switch self {
                case .retryTake(let id), .showTake(let id), .resumeTake(let id), .finishTake(let id): id
                case .openEntry, .transcribeEntry, .retrySavedTake, .showSavedTake, .openRecentlyDeleted, .revealFile, .retryRun, .exportAs, .showAnswer, .saveAgain: nil
                }
            }

            var isRetry: Bool {
                switch self {
                case .retryTake, .retrySavedTake, .retryRun, .saveAgain: true
                default: false
                }
            }
        }

        let id = UUID()
        let title: String
        let handler: Handler
    }

    let id = UUID()
    let message: String
    let failures: [Failure]
    /// Where an export wrote, for Reveal: the folder of a bulk one, the file of a single one.
    let folder: URL?
    let tone: Tone
    var offersFolderChoice = false
    var actions: [Action] = []
    /// The take a notice is about when it has no button for it.
    var forTake: Int?
    /// Only true while a take records, so it goes when the take stops: one that waited behind the Stage never shows after it.
    var whileTakeRuns = false
    /// The entry a failed export was of: its buttons act on the open transcript, so opening another one clears it.
    var entryID: LibraryEntry.ID?
    /// A second line, for a notice without failures.
    var detail: String?
    /// The entry whose changes the library couldn't take; the notice goes once a save takes them.
    var unsavedEntryID: LibraryEntry.ID?

    var succeeded: Bool { tone == .success }
    /// The take a notice is about, or its buttons act on; the notice lasts only as long as that take's session.
    var takeID: Int? { forTake ?? actions.lazy.compactMap(\.handler.takeID).first }
    /// A notice with actions waits to be dismissed or acted on, whatever its tone.
    var autoDismisses: Bool { tone != .failure && actions.isEmpty }

    static func saved(_ file: URL, hiding count: PersonalDataCount? = nil) -> ExportNotice {
        let place = FileManager.default.displayName(atPath: file.deletingLastPathComponent().path)
        return ExportNotice(
            message: String(localized: "Saved “\(file.lastPathComponent)” in \(place)"), failures: [], folder: file, tone: .success,
            detail: count.map { PersonalDataText.hiddenWithCaution($0) }
        )
    }

    static func notSaved(_ title: String, _ error: any Error, of entryID: LibraryEntry.ID, retry: UnsavedTranscript?) -> ExportNotice {
        ExportNotice(
            message: String(localized: "Changes to “\(title)” aren't saved"), failures: [], folder: nil, tone: .failure,
            actions: retry.map { [Action(title: String(localized: "Retry"), handler: .saveAgain($0))] } ?? [],
            detail: FailureText.message(for: error), unsavedEntryID: entryID
        )
    }

    /// The answer to a prompt whose transcript isn't on screen any more: it is kept nowhere else.
    static func answerReady(_ answer: AppModel.PromptOutput, of entryID: LibraryEntry.ID, titled title: String) -> ExportNotice {
        ExportNotice(
            message: String(localized: "“\(answer.promptName)” is ready"), failures: [], folder: nil, tone: .success,
            actions: [Action(title: String(localized: "Show"), handler: .showAnswer(answer, entryID))], detail: title
        )
    }

    static func failed(_ error: Error) -> ExportNotice {
        ExportNotice(message: AppModel.exportFailureMessage(for: error), failures: [], folder: nil, tone: .failure)
    }

    static func mailFailed(_ error: Error) -> ExportNotice {
        ExportNotice(
            message: String(localized: "Couldn't open a mail message: \(FailureText.message(for: error))"),
            failures: [], folder: nil, tone: .failure
        )
    }

    /// A failure to write the file: a folder that isn't there or won't take it, so Export As… is the way on.
    static func failed(_ error: Error, exporting spec: ExportSpec) -> ExportNotice {
        var notice = failed(error)
        if isWriteFailure(error) {
            notice.actions = [Action(title: String(localized: "Export As…"), handler: .exportAs(spec))]
        }
        return notice
    }

    static func isWriteFailure(_ error: Error) -> Bool {
        let error = error as NSError
        switch error.domain {
        case NSCocoaErrorDomain:
            return [
                CocoaError.fileWriteNoPermission, .fileWriteVolumeReadOnly, .fileNoSuchFile, .fileWriteOutOfSpace,
                .fileWriteInvalidFileName, .fileWriteFileExists, .fileWriteUnknown,
            ].contains { $0.rawValue == error.code }
        case NSPOSIXErrorDomain:
            return [EACCES, EPERM, EROFS, ENOENT, ENOSPC, EDQUOT].contains(Int32(error.code))
        default:
            return false
        }
    }

    static var autoExportFolderMissing: ExportNotice {
        ExportNotice(
            message: String(localized: "Auto-export skipped this transcript: recordings and links save to an auto-export folder, and none is chosen yet. Choose one in Settings › Export › Auto-Export."),
            failures: [], folder: nil, tone: .failure, offersFolderChoice: true
        )
    }

    static var autoExportFolderUnavailable: ExportNotice {
        ExportNotice(
            message: String(localized: "Auto-export can't reach its folder. Choose it again in Settings › Export › Auto-Export."),
            failures: [], folder: nil, tone: .failure, offersFolderChoice: true
        )
    }

    static func autoExportFailed(_ error: Error) -> ExportNotice {
        ExportNotice(
            message: String(localized: "Auto-export couldn't write to its folder: \(FailureText.message(for: error))"),
            failures: [], folder: nil, tone: .failure, offersFolderChoice: true
        )
    }

    static func sidecarsFailed(beside source: URL, error: Error) -> ExportNotice {
        ExportNotice(
            message: String(localized: "Auto-export couldn't save next to \(source.lastPathComponent): \(FailureText.message(for: error))"),
            failures: [], folder: nil, tone: .failure
        )
    }

    static func bulk(exported: Int, of total: Int, failures: [Failure], folder: URL) -> ExportNotice {
        ExportNotice(
            message: String(localized: "Exported \(exported) of \(total)"),
            failures: failures,
            folder: folder,
            tone: failures.isEmpty ? .success : .failure
        )
    }

    static func audioDeleted(_ deleted: Int, failures: [Failure]) -> ExportNotice {
        var message = String(localized: "Deleted the audio of \(deleted) transcripts")
        if !failures.isEmpty { message += " · " + QueueCount.failedLabel(failures.count) }
        return ExportNotice(message: message, failures: failures, folder: nil, tone: failures.isEmpty ? .success : .failure)
    }
}

/// A transcript as it stood when the library couldn't take it, with the stars and notes an edit moved.
struct UnsavedTranscript: Equatable {
    let id: LibraryEntry.ID
    var transcript: Transcript
    var favorites: Set<Int>?
    var notes: [Int: String]?
    let content: ContentStamp?
    /// The `derivedArtifactsGeneration` of the page it was on: that page still holds it, and holds what was changed since.
    var install: Int?

    /// The same words, with what was written about the transcript since they were left.
    func keepingResults(of stored: Transcript) -> UnsavedTranscript {
        var kept = self
        kept.transcript.summary = transcript.summary ?? stored.summary
        kept.transcript.chapters = transcript.chapters ?? stored.chapters
        kept.transcript.actionItems = transcript.actionItems ?? stored.actionItems
        kept.transcript.chatHistory = stored.chatHistory ?? transcript.chatHistory
        kept.transcript.translation = transcript.translation ?? stored.translation
        kept.transcript.otherTranslations = transcript.otherTranslations ?? stored.otherTranslations
        return kept
    }
}

/// The folder a take's or a link's auto-exports go to: a bookmark, so a moved folder is still found.
struct AutoExportFolder: Codable, Equatable, Sendable {
    var bookmark: Data
    var path: String
}

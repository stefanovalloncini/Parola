import SwiftUI
import ParolaCore

/// A take that landed on its own Stage, and the entry it became.
struct TakeSavedNotice: Equatable, Identifiable {
    let id = UUID()
    let entryID: LibraryEntry.ID
    /// The entry's title as the library shows it.
    let title: String
    let category: EntryCategory
    /// The folder the take was filed in, as a path; named in place of the page the kind goes to.
    var folderName: String?

    /// Long enough to reach for Summarize or Copy; the pointer resting on the toast holds it longer.
    static let lifetime: Duration = .seconds(5)
}

/// "Saved “Weekly sync” to Meetings" under the transcript a take just became, with Summarize and Copy; it goes a few seconds after its window shows it.
struct TakeSavedToast: View {
    @Environment(AppModel.self) private var model
    let notice: TakeSavedNotice

    var body: some View {
        ToastCard(
            status: .success,
            message: Text(verbatim: Self.message(title: notice.title, category: notice.category, folder: notice.folderName)),
            actions: actions,
            axPrefix: "TakeSaved",
            dismiss: { model.dismissTakeSaved() }
        )
        .background(WindowShownReader { if $0 { model.takeSavedCameOnScreen() } }.id(notice.id))
        .onHover { model.holdTakeSaved($0) }
        .onDisappear { model.holdTakeSaved(false) }
        .axBranch("TakeSavedToast")
    }

    private var actions: [ToastAction] {
        var actions: [ToastAction] = []
        if Self.offersSummary(model) {
            actions.append(ToastAction(id: "Summarize", title: "Summarize") { model.summarizeSavedTake(notice.entryID) })
        }
        actions.append(ToastAction(id: "Copy", title: "Copy", help: "Copy Transcript") {
            Task { await model.copySavedTake(notice.entryID) }
        })
        return actions
    }

    /// The take, and the library page it went to, named as the sidebar names it.
    nonisolated static func message(title: String, category: EntryCategory, folder: String? = nil, bundle: Bundle = .main) -> String {
        if let folder { return String(localized: "Saved “\(title)” to \(folder)", bundle: bundle) }
        switch category {
        case .transcription: return String(localized: "Saved “\(title)” to Transcriptions", bundle: bundle)
        case .meeting: return String(localized: "Saved “\(title)” to Meetings", bundle: bundle)
        case .dictation: return String(localized: "Saved “\(title)” to Dictations", bundle: bundle)
        }
    }

    /// Hidden while nothing can write a summary: the feature is off, or the model the summary runs on isn't ready.
    static func offersSummary(_ model: AppModel) -> Bool {
        model.features.isEnabled(.ai) && model.isAIAvailable(for: .summary)
    }
}

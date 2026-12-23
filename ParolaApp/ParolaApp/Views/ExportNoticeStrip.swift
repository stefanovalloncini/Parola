import AppKit
import SwiftUI

/// A clean bulk export's count goes away on its own; anything that failed waits to be dismissed.
struct ExportNoticeStrip: View {
    @Environment(AppModel.self) private var model
    let notice: ExportNotice

    static let dismissAfter: Duration = .seconds(6)

    var body: some View {
        ToastCard(
            status: status,
            message: Text(verbatim: notice.message),
            detail: detail,
            actions: actions,
            axPrefix: "ExportNotice",
            dismiss: { model.dismissExportNotice() }
        )
        .task(id: notice.id) {
            guard notice.autoDismisses else { return }
            try? await Task.sleep(for: Self.dismissAfter)
            guard !Task.isCancelled, model.exportNotice?.id == notice.id else { return }
            model.dismissExportNotice()
        }
        .axBranch("ExportNotice")
    }

    private var status: ToastStatus {
        switch notice.tone {
        case .success: .success
        case .info: .info
        case .failure: .failure
        }
    }

    /// What a bulk export left undone: the first failure, and how many more there are. Without one, the notice's own second line.
    private var detail: String? {
        guard let first = notice.failures.first else { return notice.detail }
        var lines = ["\(first.name): \(first.reason)"]
        if notice.failures.count > 1 {
            lines.append(String(localized: "and \(notice.failures.count - 1) more"))
        }
        return lines.joined(separator: "\n")
    }

    /// The notice's own buttons first, then the folder's; a card holds two.
    private var actions: [ToastAction] {
        var actions = notice.actions.map { action in
            ToastAction(id: axName(for: action.handler), verbatim: action.title, kind: action.handler.isRetry ? .primary : .quiet) {
                model.performNoticeAction(action)
            }
        }
        if notice.offersFolderChoice {
            actions.append(ToastAction(id: "ChooseFolder", title: "Choose Folder…") {
                model.dismissExportNotice()
                model.chooseAutoExportFolder()
            })
        }
        if let folder = notice.folder {
            actions.append(ToastAction(id: "Reveal", title: "Reveal") { NSWorkspace.shared.activateFileViewerSelecting([folder]) })
        }
        return actions
    }

    /// Only a failure's sign adds to its message; the system reads the others as Info and Selected, which say nothing or mislead.
    nonisolated static func iconIsSpoken(_ tone: ExportNotice.Tone) -> Bool {
        tone == .failure
    }

    nonisolated static func iconName(for tone: ExportNotice.Tone) -> String {
        switch tone {
        case .success: "checkmark.circle.fill"
        case .info: "info.circle.fill"
        case .failure: "exclamationmark.triangle.fill"
        }
    }

    private var iconColor: Color {
        switch notice.tone {
        case .success: DS.Palette.success
        case .info: DS.Color.secondaryText
        case .failure: DS.Color.danger
        }
    }

    private func axName(for handler: ExportNotice.Action.Handler) -> String {
        switch handler {
        case .openEntry: "Open"
        case .transcribeEntry: "Transcribe"
        case .retryTake, .retrySavedTake, .retryRun, .saveAgain: "Retry"
        case .showTake, .showSavedTake, .showAnswer: "Show"
        case .resumeTake: "Resume"
        case .finishTake: "Finish"
        case .openRecentlyDeleted: "RecentlyDeleted"
        case .revealFile: "RevealInFinder"
        case .exportAs: "ExportAs"
        }
    }
}

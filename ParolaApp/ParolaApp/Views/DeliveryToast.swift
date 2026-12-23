import AppKit
import SwiftUI
import ParolaCore

/// The card a send raises. It never blocks the window; it leaves after a few seconds unless the send failed for good.
struct DeliveryToast: View {
    @Environment(AppModel.self) private var model
    let notice: DeliveryNotice

    static let dismissAfter: Duration = .seconds(6)

    var body: some View {
        ToastCard(
            status: status,
            message: messageText,
            detail: hiddenText ?? titleElsewhere,
            actions: actions,
            axPrefix: "Delivery",
            dismiss: { model.delivery.dismissDeliveryNotice() }
        )
        .task(id: notice) {
            // VoiceOver hears the toast before it can reach its button, so it waits.
            guard notice.autoDismisses, actions.isEmpty || !model.voiceOverIsRunning else { return }
            try? await Task.sleep(for: Self.dismissAfter)
            guard !Task.isCancelled, model.delivery.deliveryNotice == notice else { return }
            model.delivery.dismissDeliveryNotice()
        }
        .axBranch("DeliveryToast")
    }

    /// Which transcript this is about, unless it is the one on screen.
    private var titleElsewhere: String? {
        guard notice.entryID != model.selectedEntryID, let entry = model.libraryEntry(id: notice.entryID) else { return nil }
        return LibraryEntryDisplay.listTitle(for: entry, showsAITitle: model.settings.showAITitles)
    }

    private var hiddenText: String? {
        guard case .sent = notice.state else { return nil }
        return notice.hidden.map { PersonalDataText.hiddenWithCaution($0) }
    }

    private var actions: [ToastAction] {
        switch notice.state {
        case .sent(let location):
            guard let location else { return [] }
            if !location.isFileURL {
                guard location.scheme?.lowercased() == "https" else { return [] }
                return [ToastAction(id: "Open", title: "Open") { NSWorkspace.shared.open(location) }]
            }
            var actions = [ToastAction(id: "Reveal", title: "Reveal") { NSWorkspace.shared.activateFileViewerSelecting([location]) }]
            if Self.obsidianIsInstalled, let url = ObsidianVaultFolderDestination.openInObsidianURL(for: location) {
                actions.append(ToastAction(id: "OpenInObsidian", title: "Open in Obsidian") { NSWorkspace.shared.open(url) })
            }
            return actions
        case .queued, .failed:
            return [ToastAction(id: "Retry", title: "Retry", kind: .primary) { Task { await model.delivery.retryDelivery() } }]
        }
    }

    private var messageText: Text {
        // The reason comes from the failure, not the catalog, and a path in it must not be read as markdown.
        Text(verbatim: Self.message(for: notice))
    }

    nonisolated static func message(for notice: DeliveryNotice, bundle: Bundle = .main) -> String {
        switch notice.state {
        case .sent:
            String(localized: "Sent to \(notice.destinationName)", bundle: bundle)
        case .queued(let nextAt):
            String(localized: "Couldn't send to \(notice.destinationName), retrying \(retryText(for: nextAt))", bundle: bundle)
        case .failed(let message):
            message
        }
    }

    private var status: ToastStatus {
        switch notice.state {
        case .sent: .success
        case .queued: .warning
        case .failed: .failure
        }
    }

    nonisolated static func retryText(for date: Date) -> String {
        date.formatted(.relative(presentation: .numeric, unitsStyle: .wide))
    }

    /// Obsidian answers the `obsidian://` scheme; without it the Open button would land nowhere.
    static var obsidianIsInstalled: Bool {
        guard let scheme = URL(string: "obsidian://") else { return false }
        return NSWorkspace.shared.urlForApplication(toOpen: scheme) != nil
    }
}

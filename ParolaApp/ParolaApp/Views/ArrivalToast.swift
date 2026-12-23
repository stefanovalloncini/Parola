import SwiftUI
import ParolaCore

/// Says what a watched-folder file out of sight is doing; it never takes the window.
struct ArrivalToast: View {
    @Environment(AppModel.self) private var model
    let notice: ArrivalNotice
    var dismissAfter: Duration = DeliveryToast.dismissAfter
    @State private var isOnScreen = false

    private struct Countdown: Equatable {
        let notice: ArrivalNotice
        let shown: Bool
    }

    var body: some View {
        ToastCard(
            status: status,
            message: title,
            detail: notice.reason,
            actions: actions,
            axPrefix: "Arrival",
            dismiss: {
                if notice.state == .running {
                    model.hideRunningArrival()
                } else {
                    model.dismissArrivalNotice()
                }
            }
        )
        .background(WindowShownReader { isOnScreen = $0 })
        // Counts down only while its window is on screen, so one raised out of sight waits for the user, and never while VoiceOver has to reach its button.
        .task(id: Countdown(notice: notice, shown: isOnScreen)) {
            guard notice.dismissesItself, isOnScreen, !model.voiceOverIsRunning else { return }
            await model.dismissArrivalNotice(notice, after: dismissAfter)
        }
        .axBranch("ArrivalToast")
    }

    private var actions: [ToastAction] {
        switch notice.state {
        case .saved:
            [ToastAction(id: "Open", title: "Open") { model.openArrivalNotice() }]
        case .queued:
            [ToastAction(id: "OpenBatch", title: "Open Queue") { model.openBatchFromNotice() }]
        case .exported(let file):
            file == nil ? [] : [ToastAction(id: "Reveal", title: "Reveal", help: "Reveal in Finder") { model.revealExportedArrival() }]
        case .running:
            [ToastAction(id: "Stop", title: "Stop") { model.stopBackgroundArrival() }]
        case .paused, .unsaved:
            [retry]
        case .failed:
            [retry, ToastAction(id: "Reveal", title: "Reveal", help: "Reveal in Finder") { model.revealFailedArrival() }]
        }
    }

    private var retry: ToastAction {
        ToastAction(id: "Retry", title: "Retry", kind: .primary) { model.retryArrivalNotice() }
    }

    private var title: Text {
        Text(verbatim: notice.title())
    }

    private var status: ToastStatus {
        switch notice.state {
        case .running: .running(nil)
        case .saved, .exported: .success
        case .queued: .info
        case .failed: .failure
        case .paused, .unsaved: .warning
        }
    }
}

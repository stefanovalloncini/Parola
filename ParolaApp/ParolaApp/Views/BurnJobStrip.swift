import AppKit
import SwiftUI

/// The burn running in the background, or how the last one ended, as the page's one toast.
struct BurnJobStrip: View {
    @Environment(AppModel.self) private var model
    let job: BurnJob

    var body: some View {
        ToastCard(
            status: status,
            message: message,
            actions: actions,
            axPrefix: "BurnStrip",
            dismiss: job.isRunning ? nil : { model.burn.dismissBurnJob() }
        )
        .axBranch("BurnStrip")
    }

    private var message: Text {
        let name = job.output.lastPathComponent
        switch job.state {
        case .running: return Text("Burning subtitles into \(name)")
        case .finished: return Text("Subtitles burned into \(name)")
        case .failed(let reason): return Text(verbatim: reason)
        }
    }

    private var actions: [ToastAction] {
        switch job.state {
        case .running:
            [ToastAction(id: "Cancel", title: "Cancel") { model.burn.cancelBurn() }]
        case .finished:
            [ToastAction(id: "Reveal", title: "Reveal") { NSWorkspace.shared.activateFileViewerSelecting([job.output]) }]
        case .failed:
            []
        }
    }

    private var status: ToastStatus {
        switch job.state {
        case .running(let progress): .running(progress)
        case .finished: .success
        case .failed: .failure
        }
    }
}

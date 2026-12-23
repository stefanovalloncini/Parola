import SwiftUI

/// Work without a page of its own, while it runs. What came of it is told by the notice or the sheet it ends in.
struct SideWorkToast: View {
    @Environment(AppModel.self) private var model
    let job: SideWork.Job

    var body: some View {
        ToastCard(
            status: .running(job.fraction),
            message: Text(verbatim: job.title),
            actions: job.canStop ? [ToastAction(id: "Stop", title: "Stop") { model.sideWork.stop(job.id) }] : [],
            axPrefix: "SideWork"
        )
        .axBranch("SideWorkToast")
    }
}

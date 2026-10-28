import SwiftUI

/// Batch is the Queue now; a route still set to it moves over.
struct BatchView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear
            .onAppear { model.openBatch() }
            .axBranch("Batch")
    }
}

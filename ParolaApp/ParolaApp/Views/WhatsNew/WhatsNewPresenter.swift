import AppKit
import SwiftUI

/// The main window at rest: nothing runs, asks or was begun this launch, so a page that comes up by itself covers nothing.
@MainActor
enum WhatsNewMoment {
    static func isRight(_ model: AppModel) -> Bool {
        !model.isHeadless && !model.introduction.isPresented && !model.introduction.isDeferred
            && model.isIdleForMove && !model.dictationController.hasTakeInFlight
            && !model.sheetIsUp && model.nonFatalWarning == nil && model.quickSearch.host == nil
            && NSApp.modalWindow == nil && model.mainWindow?.attachedSheet == nil
    }
}

private struct WhatsNewPresenter: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.controlActiveState) private var activeState

    /// Long enough for the questions a launch asks to come first.
    private static let settling = Duration.seconds(1)

    func body(content: Content) -> some View {
        @Bindable var whatsNew = model.introduction.whatsNew
        content
            .sheet(item: $whatsNew.page) { page in
                WhatsNewSheet(page: page) { whatsNew.close() }
            }
            .background {
                if whatsNew.page != nil { WhatsNewYield() }
            }
            .task(id: activeState == .key) {
                guard activeState == .key, whatsNew.owed != nil else { return }
                try? await Task.sleep(for: Self.settling)
                guard !Task.isCancelled, WhatsNewMoment.isRight(model) else { return }
                whatsNew.showOwed()
            }
            .onDisappear { whatsNew.close() }
    }
}

/// Puts the page away when a recording, a transcription or a question needs the window under it.
private struct WhatsNewYield: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Color.clear
            .onChange(of: model.recordingActive || model.transcribeTaskRunning || model.sheetIsUp) { _, isNeeded in
                if isNeeded { model.introduction.whatsNew.close() }
            }
    }
}

extension View {
    /// The main window's What's New page: by itself once after an update, or from the Help menu.
    func whatsNewSheet() -> some View {
        modifier(WhatsNewPresenter())
    }
}

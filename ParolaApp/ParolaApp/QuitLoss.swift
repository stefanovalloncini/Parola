import AppKit
import ParolaCore

/// Work a quit would throw away, with nothing kept of it and nothing to take it up again at the next launch.
/// A recording asks its own question, and the queue and the watched folders go on after a quit.
enum QuitLoss: Equatable {
    case transcription(name: String)
    case translation(title: String)
    case video(name: String)
    /// A send or an export under way, as its toast says it.
    case work(title: String)

    @MainActor
    static func current(in model: AppModel) -> QuitLoss? {
        if model.visibleArrivalID == nil, let name = model.rerunEntryTitle ?? model.runRowName { return .transcription(name: name) }
        if let job = model.burn.burnJob, job.isRunning { return .video(name: job.output.lastPathComponent) }
        if model.translationCoordinator.isRunning, let id = model.translationCoordinator.activeEntryID, let entry = model.libraryEntry(id: id) {
            return .translation(title: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: model.settings.showAITitles))
        }
        return model.sideWork.holdingQuit.map { .work(title: $0.title) }
    }

    func question(bundle: Bundle = .main) -> String {
        switch self {
        case .transcription(let name): String(localized: "“\(name)” is still being transcribed", bundle: bundle)
        case .translation(let title): String(localized: "“\(title)” is still being translated", bundle: bundle)
        case .video(let name): String(localized: "Subtitles are still being burned into “\(name)”", bundle: bundle)
        case .work: String(localized: "Parola is still working", bundle: bundle)
        }
    }

    func detail(bundle: Bundle = .main) -> String {
        let stops = String(localized: "If you quit now, it stops and has to start again from the beginning.", bundle: bundle)
        if case .work(let title) = self { return title + "\n" + stops }
        return stops
    }

    /// True when the person quits anyway. A Mac that is shutting down, restarting or logging out isn't held up.
    @MainActor
    static func ask(_ loss: QuitLoss) -> Bool {
        guard !sessionIsEnding else { return true }
        NSApp.activate(ignoringOtherApps: true)
        return loss.alert().runModal() == .alertSecondButtonReturn
    }

    /// Return keeps the work: only a click on the other button ends it.
    @MainActor
    func alert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = question()
        alert.informativeText = detail()
        alert.addButton(withTitle: String(localized: "Don't Quit"))
        alert.addButton(withTitle: String(localized: "Quit Anyway")).hasDestructiveAction = true
        return alert
    }

    @MainActor
    private static var sessionIsEnding: Bool {
        NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
    }
}

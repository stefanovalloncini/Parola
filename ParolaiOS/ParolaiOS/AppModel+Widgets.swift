import Foundation
import Observation
import ParolaCore

extension AppModel {
    func startWidgetPublishing() {
        widgets.start { [weak self] in
            guard let self else { return { .empty } }
            let entries = libraryEntries
            let liveCaptionsOn = widgets.liveCaptionsOpen
            return {
                WidgetSnapshot.make(
                    entries: entries,
                    liveCaptionsOn: liveCaptionsOn,
                    title: { LibraryEntryDisplay.listTitle(for: $0, showsAITitle: true) }
                )
            }
        }
        observeWidgetState()
    }

    private func observeWidgetState() {
        withObservationTracking {
            _ = libraryEntries
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.widgets.schedule()
                self?.observeWidgetState()
            }
        }
    }
}

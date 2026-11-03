import Foundation
import os
import Testing
import ParolaCore
@testable import Parola

@MainActor
@Suite("Widget publisher")
struct WidgetPublisherTests {
    @Test("with no App Group container nothing reloads and nothing crashes")
    func noContainerSkipsReload() async {
        var reloads = 0
        let publisher = WidgetPublisher()
        publisher.isLibraryLoaded = true
        publisher.write = { _ in false }
        publisher.reload = { reloads += 1 }

        await publisher.publish()

        #expect(reloads == 0)
    }

    @Test("an unchanged snapshot is written and reloaded once")
    func unchangedSnapshotReloadsOnce() async {
        let writes = OSAllocatedUnfairLock(initialState: 0)
        var reloads = 0
        let publisher = WidgetPublisher()
        publisher.isLibraryLoaded = true
        publisher.write = { _ in writes.withLock { $0 += 1 }; return true }
        publisher.reload = { reloads += 1 }

        await publisher.publish()
        await publisher.publish()

        #expect(writes.withLock { $0 } == 1)
        #expect(reloads == 1)
    }

    @Test("nothing is written before the library has loaded, so a slow start can't blank the widgets")
    func waitsForTheLibrary() async {
        let writes = OSAllocatedUnfairLock(initialState: 0)
        var reloads = 0
        let publisher = WidgetPublisher()
        publisher.write = { _ in writes.withLock { $0 += 1 }; return true }
        publisher.reload = { reloads += 1 }

        await publisher.publish()

        #expect(writes.withLock { $0 } == 0)
        #expect(reloads == 0)
    }

    @Test("a control toggle before the library loads keeps the stored recents and flips only the flag")
    func toggleKeepsStoredRecents() async {
        let stored = WidgetSnapshot(
            recents: [.init(id: "a", title: "Standup", date: Date(timeIntervalSince1970: 0), durationSeconds: 60, summary: nil)],
            week: .init(words: 1, minutes: 1, start: .distantPast, end: .distantFuture),
            liveCaptionsOn: false
        )
        let written = OSAllocatedUnfairLock<WidgetSnapshot?>(initialState: nil)
        var reloads = 0
        let publisher = WidgetPublisher()
        publisher.readStored = { stored }
        publisher.write = { snapshot in written.withLock { $0 = snapshot }; return true }
        publisher.reload = { reloads += 1 }

        await publisher.setLiveCaptions(true)

        #expect(written.withLock { $0?.recents } == stored.recents)
        #expect(written.withLock { $0?.liveCaptionsOn } == true)
        #expect(reloads == 1)
    }
}

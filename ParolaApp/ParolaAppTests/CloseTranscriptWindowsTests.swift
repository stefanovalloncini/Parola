import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Close All Transcript Windows", .serialized)
struct CloseTranscriptWindowsTests {
    private func menu(_ model: AppModel) -> NSMenu {
        let menu = NSHostingMenu(rootView: WindowCommands(model: model))
        menu.update()
        return menu
    }

    private func window() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        return window
    }

    @Test("Window holds Close All Transcript Windows under Manage People…, off while no transcript has a window")
    func itemSitsUnderManagePeople() throws {
        let model = EntryWindowTestSupport.makeModel("close-all-menu")
        let items = menu(model).items
        let titles = items.map { $0.isSeparatorItem ? "—" : $0.title }
        #expect(titles == ["Manage People…", "—", "Close All Transcript Windows"])
        let closeAll = try #require(items.last)
        #expect(!closeAll.isEnabled)
    }

    @Test("Close All Transcript Windows closes every transcript window and leaves the main window open")
    func closesEveryTranscriptWindow() async throws {
        let model = EntryWindowTestSupport.makeModel("close-all-windows")
        let first = try await EntryWindowTestSupport.seed(model, texts: ["one"], speakers: [nil], audio: nil)
        let second = try await EntryWindowTestSupport.seed(model, texts: ["two"], speakers: [nil], audio: nil)
        let main = window()
        model.mainWindow = main
        var viewers: [NSWindow] = []
        for id in [first.id, second.id] {
            let viewer = window()
            model.entryWindowSession(for: id).window = viewer
            viewers.append(viewer)
        }
        let closed = ClosedWindows()
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: nil) { note in
            if let window = note.object as? NSWindow { MainActor.assumeIsolated { closed.windows.append(window) } }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let menu = menu(model)
        let index = try #require(menu.items.firstIndex { $0.title == "Close All Transcript Windows" })
        #expect(menu.items[index].isEnabled)
        menu.performActionForItem(at: index)

        let closedViewers = viewers.filter { viewer in closed.windows.contains { $0 === viewer } }
        #expect(closedViewers.count == 2)
        let mainClosed = closed.windows.contains { $0 === main }
        #expect(!mainClosed)
    }
}

@MainActor
private final class ClosedWindows {
    var windows: [NSWindow] = []
}

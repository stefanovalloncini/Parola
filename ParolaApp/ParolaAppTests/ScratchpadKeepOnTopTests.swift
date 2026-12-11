import AppKit
import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Scratchpad keep on top", .serialized)
struct ScratchpadKeepOnTopTests {
    @Test("the Scratchpad stays on top until its pin is turned off, and a reopened one remembers")
    func pinSetsTheLevel() throws {
        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("scratchpad-pin"))
        let scratchpad = ScratchpadController(autosaveName: nil)
        scratchpad.model = model
        #expect(model.settings.scratchpadKeepOnTop)

        scratchpad.toggle()
        let panel = try #require(scratchpad.panelWindow)
        #expect(panel.level == .floating)

        scratchpad.toggleKeepOnTop()
        #expect(!model.settings.scratchpadKeepOnTop)
        #expect(defaults.object(forKey: SettingKey.scratchpadKeepOnTop.rawValue) as? Bool == false)
        #expect(panel.level == .normal)

        scratchpad.toggle()
        scratchpad.toggle()
        #expect(scratchpad.panelWindow?.level == .normal)
        scratchpad.toggleKeepOnTop()
        #expect(scratchpad.panelWindow?.level == .floating)
        scratchpad.toggle()
        #expect(scratchpad.panelWindow == nil)
    }
}

import SwiftUI
import ParolaCore

/// The commands the palette lists, built from the same model state the menus read.
@MainActor
enum CommandRegistry {
    nonisolated static let emptyStateIDs = ["newRecording", "openSettings", "scratchpad", "openFiles"]

    static func commands(for model: AppModel) -> [AppCommand] {
        let idle = !model.introduction.isPresented
        var commands: [AppCommand] = []

        if model.features.isEnabled(.micRecording) {
            commands.append(AppCommand(
                id: "newRecording", title: String(localized: "New Recording"), symbol: DS.Symbol.microphone,
                shortcut: CommandShortcut("n"),
                isEnabled: model.canStartTake(.microphone) && idle
            ) { record(.microphone, model) })
        }
        if model.features.isEnabled(.meetings) {
            commands.append(AppCommand(
                id: "newSystemAudioRecording", title: String(localized: "New System Audio Recording"), symbol: DS.Symbol.systemAudio,
                shortcut: CommandShortcut("n", [.command, .option]),
                isEnabled: model.canStartTake(.systemAudio) && idle
            ) { record(.systemAudio, model) })
        }
        commands.append(AppCommand(
            id: "openFiles", title: String(localized: "Open Files…"), symbol: DS.Symbol.openFiles,
            shortcut: CommandShortcut("o"), isEnabled: idle
        ) { model.presentOpenPanel(into: model.menuIntakeFolder) })
        if model.features.isEnabled(.youtube) {
            commands.append(AppCommand(
                id: "transcribeLink", title: String(localized: "Transcribe Link…"), symbol: "link", isEnabled: idle
            ) {
                model.bringMainWindowForward()
                model.openLinkSheet(prefill: nil)
            })
        }
        if model.features.isEnabled(.batch) {
            commands.append(AppCommand(
                id: "addToQueue", title: String(localized: "Add to Queue…"), symbol: DS.Symbol.queue, isEnabled: idle
            ) {
                model.bringMainWindowForward()
                model.presentBatchOpenPanel()
            })
        }
        commands.append(AppCommand(
            id: "newFolder", title: String(localized: "New Folder…"), symbol: "folder.badge.plus", isEnabled: idle
        ) {
            model.bringMainWindowForward()
            model.askForNewFolder(.folder)
        })
        if model.features.isEnabled(.dictation), let scratchpad = model.scratchpad {
            commands.append(AppCommand(
                id: "scratchpad",
                title: scratchpad.isOpen ? String(localized: "Hide Scratchpad") : String(localized: "Show Scratchpad"),
                symbol: "square.and.pencil", shortcut: CommandShortcut("k", [.command, .shift]), isEnabled: idle
            ) { scratchpad.toggle() })
        }

        commands.append(AppCommand(
            id: "find", title: String(localized: "Find…"), symbol: "magnifyingglass",
            shortcut: CommandShortcut("f"), isEnabled: model.findCommandEnabled
        ) { model.beginFind() })
        let searchTitle = model.searchMenuTitle
        commands.append(AppCommand(
            id: "searchLibrary", title: searchTitle ?? String(localized: "Search Library"), symbol: "magnifyingglass",
            shortcut: CommandShortcut("f", [.command, .option]), isEnabled: idle && searchTitle != nil
        ) { model.focusLibrarySearch() })

        commands.append(contentsOf: goCommands(model, idle: idle))

        let transcript = model.mainTranscriptCommandsEnabled
        commands.append(AppCommand(
            id: "export", title: String(localized: "Export…"), symbol: DS.Symbol.export,
            shortcut: CommandShortcut("e", [.command, .shift]), isEnabled: transcript
        ) { model.openExportSheet() })
        commands.append(AppCommand(
            id: "copyTranscript", title: String(localized: "Copy Transcript"), symbol: "doc.on.doc",
            shortcut: CommandShortcut("c", [.command, .shift]), isEnabled: transcript
        ) { Task { await model.copyTranscript() } })
        commands.append(AppCommand(
            id: "printTranscript", title: String(localized: "Print Transcript…"), symbol: "printer",
            shortcut: CommandShortcut("p"), isEnabled: transcript
        ) { model.printTranscript() })
        commands.append(AppCommand(
            id: "rename", title: String(localized: "Rename…"), symbol: "pencil", isEnabled: model.canRenameOpenTranscript
        ) { model.renameRequests &+= 1 })
        commands.append(AppCommand(
            id: "openInNewWindow", title: String(localized: "Open in New Window"), symbol: "macwindow",
            shortcut: CommandShortcut("n", [.command, .shift]),
            isEnabled: model.selectedEntryID != nil && !model.keyWindowIsViewer
        ) {
            guard let id = model.selectedEntryID else { return }
            model.openEntryWindow(id)
        })

        commands.append(AppCommand(
            id: "managePeople", title: String(localized: "Manage People…"), symbol: DS.Symbol.people, isEnabled: idle
        ) {
            model.bringMainWindowForward()
            model.peopleController.showingPeopleSheet = true
        })
        commands.append(AppCommand(
            id: "keyboardShortcuts", title: String(localized: "Keyboard Shortcuts…"), symbol: DS.Symbol.keyboardShortcuts,
            shortcut: CommandShortcut("/")
        ) { model.openSceneWindowAction?(ShortcutsWindowScene.id) })
        commands.append(AppCommand(
            id: "whatsNew", title: String(localized: "What's New in Parola"), symbol: "text.badge.star",
            isEnabled: idle && model.introduction.whatsNew.latest != nil
        ) {
            model.bringMainWindowForward()
            model.introduction.whatsNew.show()
        })
        commands.append(AppCommand(
            id: "openSettings", title: String(localized: "Open Settings"), symbol: "gearshape",
            shortcut: CommandShortcut(","), isEnabled: idle
        ) { model.showSettingsWindow() })

        for route in SettingsRoute.allCases where route.isVisible(features: model.features) {
            commands.append(AppCommand(
                id: "settings.\(route.rawValue)",
                title: String(localized: "Settings ▸ \(SettingsSidebarCatalog.path(of: route, features: model.features))"),
                symbol: route.symbol, isEnabled: idle, isSetting: true
            ) { model.openSettings(route: route) })
        }
        return commands
    }

    private static func goCommands(_ model: AppModel, idle: Bool) -> [AppCommand] {
        var commands = [
            AppCommand(id: "go.library", title: String(localized: "Go to Library"), symbol: "books.vertical",
                       shortcut: CommandShortcut("1"), isEnabled: idle) { model.goHome() },
            AppCommand(id: "go.transcriptions", title: String(localized: "Go to Transcriptions"), symbol: DS.categorySymbol(for: .transcription),
                       shortcut: CommandShortcut("2"), isEnabled: idle) { model.browseCategory(.transcription) },
        ]
        if model.features.isEnabled(.meetings) {
            commands.append(AppCommand(
                id: "go.meetings", title: String(localized: "Go to Meetings"), symbol: DS.categorySymbol(for: .meeting),
                shortcut: CommandShortcut("3"), isEnabled: idle
            ) { model.browseCategory(.meeting) })
        }
        if model.features.isEnabled(.dictation) {
            commands.append(AppCommand(
                id: "go.dictations", title: String(localized: "Go to Dictations"), symbol: DS.categorySymbol(for: .dictation),
                shortcut: CommandShortcut("4"), isEnabled: idle
            ) { model.browseCategory(.dictation) })
        }
        commands.append(AppCommand(
            id: "go.queue", title: String(localized: "Go to Queue"), symbol: DS.Symbol.queue,
            shortcut: CommandShortcut("5"), isEnabled: idle && model.sidebarShowsActivity
        ) { model.openQueue() })
        commands.append(AppCommand(
            id: "go.recentlyDeleted", title: String(localized: "Go to Recently Deleted"), symbol: "trash",
            shortcut: CommandShortcut("6"), isEnabled: idle
        ) { model.openRecentlyDeleted() })
        commands.append(AppCommand(
            id: "go.statistics", title: String(localized: "Go to Statistics"), symbol: "chart.xyaxis.line",
            shortcut: CommandShortcut("7"), isEnabled: idle
        ) { model.openStatistics() })
        return commands
    }

    private static func record(_ source: AppModel.RecordSource, _ model: AppModel) {
        model.bringMainWindowForward()
        model.startRecordingFromWindow(source: source, menu: true)
    }
}

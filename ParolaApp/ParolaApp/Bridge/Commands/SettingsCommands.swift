import Foundation
import AppKit
import ParolaCore
import ParolaDictation

@MainActor
private func visibleSettingsWindow(besides mainWindow: NSWindow?) -> NSWindow? {
    NSApp.windows.first { $0.isVisible && SettingsWindowClassifier.isSettings($0, mainWindow: mainWindow) }
}

/// True only for the SwiftUI `Settings` scene window: the window its content marks, else by identifier or title, never by width.
enum SettingsWindowClassifier {
    @MainActor static weak var markedWindow: NSWindow?

    /// The main window is never Settings, whatever the mark says: in test mode it can show the Settings content.
    @MainActor
    static func isSettings(_ window: NSWindow, mainWindow: NSWindow?) -> Bool {
        if window === mainWindow { return false }
        if let markedWindow { return window === markedWindow }
        return isSettings(
            identifier: window.identifier?.rawValue,
            title: window.title,
            isMainWindow: window.isMainWindow,
            isTitled: window.styleMask.contains(.titled)
        )
    }

    static func isSettings(identifier: String?, title: String, isMainWindow: Bool, isTitled: Bool) -> Bool {
        if isMainWindow { return false }
        let identifier = identifier ?? ""
        if identifier == "mini-player" { return false }
        if identifier.localizedCaseInsensitiveContains("settings")
            || identifier.localizedCaseInsensitiveContains("preferences") {
            return true
        }
        // Only an untagged window falls back to its title: the main and viewer windows carry a transcript's name.
        guard identifier.isEmpty, !title.isEmpty, isTitled else { return false }
        return title.localizedCaseInsensitiveContains("settings")
            || title.localizedCaseInsensitiveContains("preferences")
    }
}

extension ParolaAutomationServer {
    func settingsCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "openSettings",
                area: .settings,
                summary: "Opens the Settings window, optionally focusing a pane, and waits ~300ms for it to appear. Panes hidden in this deployment are not focused and reply with visible: false.",
                kind: .mutating,
                args: [
                    .init(name: "pane", kind: .string(), required: false, summary: "Settings pane identifier (e.g. 'general', 'dictation', 'localModels')"),
                ],
                handler: { args, ctx in
                    var paneVisible = true
                    if let pane = try args.optionalString("pane"), !pane.isEmpty {
                        guard let route = SettingsRoute(resolving: pane) else {
                            throw AutomationError.invalidArgs(field: "pane", reason: "unknown settings pane: \(pane)")
                        }
                        paneVisible = route.isVisible(features: ctx.model.features)
                        if paneVisible {
                            ctx.model.settingsPane = route.rawValue
                        }
                    }
                    NSApp.activate(ignoringOtherApps: true)
                    ctx.model.showSettingsWindow()

                    _ = await pollUntilHolds(on: ctx.model.clock, timeoutMs: 800) { visibleSettingsWindow(besides: ctx.model.mainWindow) != nil }
                    let settingsWin = visibleSettingsWindow(besides: ctx.model.mainWindow)

                    return .object([
                        "opened": .bool(settingsWin != nil),
                        "visible": .bool(paneVisible),
                        "visibleCount": .int(NSApp.windows.filter { $0.isVisible }.count),
                        "settingsSize": .object([
                            "w": .int(Int(settingsWin?.frame.width ?? 0)),
                            "h": .int(Int(settingsWin?.frame.height ?? 0)),
                        ]),
                    ])
                }
            ),

            AutomationCommand(
                name: "closeSettings",
                area: .settings,
                summary: "Closes the Settings window only; never the main window.",
                kind: .mutating,
                handler: { _, ctx in
                    var closed = false
                    for win in NSApp.windows where win.isVisible && SettingsWindowClassifier.isSettings(win, mainWindow: ctx.model.mainWindow) {
                        win.close()
                        closed = true
                    }
                    return .object(["closed": .bool(closed)])
                }
            ),

            AutomationCommand(
                name: "setSetting",
                area: .settings,
                summary: "Writes one setting through the same path its Settings control takes, so its own effect runs and nothing else reloads. The value has to match the setting's type; getSettings lists the writable keys. A change that deletes dictations from History asks first.",
                kind: .mutating,
                args: [
                    .init(name: "key", kind: .string(), required: true, summary: "Setting key, as getSettings lists it"),
                    .init(name: "value", kind: .any, required: true, summary: "A boolean, integer, number or string, as the setting takes; a setting with choices takes one of them"),
                ],
                asksFirst: { args, model in
                    guard let key = (try? args.string("key")).flatMap(SettingKey.init(rawValue:)), let value = args.rawValue("value") else { return nil }
                    return Self.deletesDictations(key, value, settings: model.settings) ? .deletion(.dictations) : nil
                },
                handler: { args, ctx in
                    let name = try args.string("key")
                    guard let key = SettingKey(rawValue: name), let write = key.descriptor.bridge else {
                        throw AutomationError.invalidArgs(field: "key", reason: "setting '\(name)' is not writable through the bridge")
                    }
                    let value = args.rawValue("value") ?? .null
                    try write(ctx.model, value)
                    return .object(["key": .string(name), "value": value])
                }
            ),

            AutomationCommand(
                name: "setInputDevice",
                area: .settings,
                summary: "Puts a microphone first in the order takes try, as the menu bar's Microphone menu does: an input device's UID, or an empty uid to empty the order and use the system default. A UID CoreAudio doesn't list is INVALID_ARGS. Replies with the saved uid and the input devices CoreAudio lists.",
                kind: .mutating,
                args: [
                    .init(name: "uid", kind: .string(), required: false, summary: "Input device UID; empty or absent for the system default"),
                ],
                handler: { args, ctx in
                    let uid = try args.optionalString("uid") ?? ""
                    let lookup = ctx.model.inputDevicesLookup
                    let devices = await AppModel.askCoreAudio { lookup() }
                    guard uid.isEmpty || devices.contains(where: { $0.uid == uid }) else {
                        throw AutomationError.invalidArgs(field: "uid", reason: "no input device has the UID '\(uid)'")
                    }
                    ctx.model.chooseInputDevice(uid: uid, name: devices.first { $0.uid == uid }?.name)
                    return .object([
                        "uid": .string(uid),
                        "devices": .array(devices.map { .object(["uid": .string($0.uid), "name": .string($0.name), "isDefault": .bool($0.isDefault)]) }),
                    ])
                }
            ),

            AutomationCommand(
                name: "setRoute",
                area: .settings,
                summary: "Switches the main app route.",
                kind: .mutating,
                args: [
                    .init(
                        name: "route",
                        kind: .string(enum: AppModel.Route.allCases.map(\.rawValue) + (isTestMode ? ["settings"] : [])),
                        required: true,
                        summary: "Route name"
                    ),
                ] + (isTestMode ? [
                    .init(name: "pane", kind: .string(), required: false, summary: "With route settings: the Settings pane the preview shows (e.g. 'dictation')"),
                ] : []),
                handler: { args, ctx in
                    let raw = try args.string("route")
                    let pane = try args.optionalString("pane") ?? ""
                    if raw == "settings" {
                        guard ctx.model.mode == .test else {
                            throw AutomationError.invalidArgs(field: "route", reason: "unknown route: settings")
                        }
                        if !pane.isEmpty {
                            guard let settingsRoute = SettingsRoute(resolving: pane) else {
                                throw AutomationError.invalidArgs(field: "pane", reason: "unknown settings pane: \(pane)")
                            }
                            guard settingsRoute.isVisible(features: ctx.model.features) else {
                                throw AutomationError.invalidArgs(field: "pane", reason: "settings pane hidden in this deployment: \(pane)")
                            }
                            ctx.model.settingsPane = settingsRoute.rawValue
                        }
                        ctx.model.settingsRoutePreview = true
                        return .object(["route": .string("settings"), "pane": .string(ctx.model.settingsPane)])
                    }
                    guard pane.isEmpty else {
                        throw AutomationError.invalidArgs(field: "pane", reason: "a pane goes with route settings only")
                    }
                    guard let route = AppModel.Route(rawValue: raw) else {
                        throw AutomationError.invalidArgs(field: "route", reason: "unknown route: \(raw)")
                    }
                    ctx.model.settingsRoutePreview = false
                    // Through the same helpers a click takes, or the bridge could leave a state no click can.
                    switch route {
                    case .transcript: ctx.model.route = .transcript
                    case .queue: ctx.model.openQueue()
                    case .batch: ctx.model.openBatch()
                    case .statistics: ctx.model.openStatistics()
                    case .recentlyDeleted: ctx.model.openRecentlyDeleted()
                    case .recording:
                        guard ctx.model.showStage() else {
                            throw AutomationError.precondition("there is no take to show")
                        }
                    }
                    return .object(["route": .string(route.rawValue)])
                }
            ),

            AutomationCommand(
                name: "setLibraryFilter",
                area: .settings,
                summary: "Filters the library by category the way the sidebar row does, clearing any search; 'all' or an empty string shows the whole Library page.",
                kind: .mutating,
                args: [
                    .init(name: "category", kind: .string(), required: false, summary: "EntryCategory rawValue, 'all', or empty", defaultValue: .string("")),
                ],
                handler: { args, ctx in
                    let raw = (try args.optionalString("category")) ?? ""
                    if raw.isEmpty {
                        ctx.model.goHome()
                    } else if raw == "all" {
                        ctx.model.browseAll()
                    } else if let cat = EntryCategory(rawValue: raw) {
                        ctx.model.browseCategory(cat)
                    } else {
                        throw AutomationError.invalidArgs(field: "category", reason: "unknown category: \(raw)")
                    }
                    await ctx.model.awaitTranscriptClose()
                    return .object([
                        "libraryFilter": .string(raw),
                        "libraryBrowsingAll": .bool(ctx.model.isBrowsingWholeLibrary),
                    ])
                }
            ),

            AutomationCommand(
                name: "getTips",
                area: .test,
                summary: "Test mode: the one-time tips' ledger, {showTips, suppressed, seen, lastShown, firstDay}: the Show tips switch, whether this launch shows none (a test-mode launch without --show-tips), the tips shown or settled, and when the last came up and the first window opened (seconds since 1970, or null).",
                kind: .sync,
                handler: { _, ctx in Self.tipsState(ctx.model) }
            ),

            AutomationCommand(
                name: "showTipsAgain",
                area: .test,
                summary: "Test mode: Settings ▸ General ▸ Show Tips Again: every tip can come back, one a day, and Show tips goes on. Replies getTips' state.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.showTipsAgain()
                    return Self.tipsState(ctx.model)
                }
            ),
        ]
    }

    /// Whether the change empties the dictation history, deletes its recordings or keeps them for less long.
    private static func deletesDictations(_ key: SettingKey, _ value: AutomationValue, settings: UserSettings) -> Bool {
        switch (key, value) {
        case (.dictationHistoryEnabled, .bool(false)):
            return settings.dictationHistoryEnabled
        case (.dictationHistoryKeepsAudio, .bool(false)):
            return settings.dictationHistoryKeepsAudio
        case (.dictationHistoryRetentionRaw, .string(let raw)):
            guard let next = DictationHistoryRetention(rawValue: raw) else { return false }
            return next.interval ?? .infinity < settings.dictationHistoryRetention.interval ?? .infinity
        default:
            return false
        }
    }

    static func tipsState(_ model: AppModel) -> AutomationValue {
        let ledger = DefaultsTipStore(defaults: model.defaults).load()
        return .object([
            "showTips": .bool(model.defaults.bool(.showTips)),
            "suppressed": .bool(TipCenter.suppressesTips(mode: model.mode)),
            "seen": .array(ledger.seen.map(\.rawValue).sorted().map { .string($0) }),
            "lastShown": ledger.lastShown.map { .double($0.timeIntervalSince1970) } ?? .null,
            "firstDay": ledger.firstDay.map { .double($0.timeIntervalSince1970) } ?? .null,
        ])
    }
}

import Foundation
import AppKit
import ParolaCore

enum WindowFrameRequest {
    static func resolve(current: CGRect, x: Double?, y: Double?, w: Double?, h: Double?) throws -> CGRect {
        CGRect(
            x: x ?? current.origin.x,
            y: y ?? current.origin.y,
            width: try extent(w, field: "w") ?? current.size.width,
            height: try extent(h, field: "h") ?? current.size.height
        )
    }

    /// Moves the window and answers with the frame it ended up with.
    @MainActor
    static func apply(_ target: CGRect, to window: NSWindow) -> CGRect {
        window.setFrame(target, display: true)
        // setFrame takes any size; the content's minimum clamps the window only in the layout after it.
        window.layoutIfNeeded()
        return window.frame
    }

    private static func extent(_ value: Double?, field: String) throws -> Double? {
        guard let value else { return nil }
        guard value.isFinite, value > 0 else {
            throw AutomationError.invalidArgs(field: field, reason: "must be a positive number of points")
        }
        return value
    }
}

extension ParolaAutomationServer {
    static func fullscreenVideoState(_ model: AppModel) -> AutomationValue {
        let video = model.fullscreenVideo
        return .object([
            "shown": .bool(video.isShown),
            "fullScreen": .bool(video.window?.styleMask.contains(.fullScreen) ?? false),
            "windowNumber": video.window.map { .int($0.windowNumber) } ?? .null,
            "controlsShown": .bool(video.chrome.controlsShown),
            "captionsShown": .bool(FullscreenVideoKeys.captionsShown),
            "badge": video.badge.map { .string($0.text()) } ?? .null,
        ])
    }

    func windowCommands() -> [AutomationCommand] {
        [
            AutomationCommand(
                name: "listWindows",
                area: .window,
                summary: "Lists all visible NSWindows.",
                kind: .sync,
                handler: { _, _ in
                    .array(NSApp.windows.compactMap { win -> AutomationValue? in
                        guard win.isVisible else { return nil }
                        return .object([
                            "title": .string(win.title),
                            "windowNumber": .int(win.windowNumber),
                            "frame": .object([
                                "w": .int(Int(win.frame.size.width)),
                                "h": .int(Int(win.frame.size.height)),
                            ]),
                            "isKey": .bool(win.isKeyWindow),
                            "isMain": .bool(win.isMainWindow),
                            "ignoresMouseEvents": .bool(win.ignoresMouseEvents),
                            "movableByBackground": .bool(win.isMovableByWindowBackground),
                        ])
                    })
                }
            ),

            AutomationCommand(
                name: "setWindowFrame",
                area: .window,
                summary: "Moves and resizes the main window. Omitted fields keep their current value, and the window's own minimum size still clamps the result, so the reply carries the frame that landed.",
                kind: .mutating,
                args: [
                    .init(name: "x", kind: .double, required: false, summary: "Left edge in screen points"),
                    .init(name: "y", kind: .double, required: false, summary: "Bottom edge in screen points"),
                    .init(name: "w", kind: .double, required: false, summary: "Width in points"),
                    .init(name: "h", kind: .double, required: false, summary: "Height in points"),
                ],
                handler: { args, _ in
                    guard let window = ParolaAutomationServer.mainAutomationWindow() else {
                        throw AutomationError.precondition("no visible main window to resize")
                    }
                    let target = try WindowFrameRequest.resolve(
                        current: window.frame,
                        x: args.optionalDouble("x"),
                        y: args.optionalDouble("y"),
                        w: args.optionalDouble("w"),
                        h: args.optionalDouble("h")
                    )
                    let applied = WindowFrameRequest.apply(target, to: window)
                    return .object([
                        "x": .int(Int(applied.origin.x)),
                        "y": .int(Int(applied.origin.y)),
                        "w": .int(Int(applied.size.width)),
                        "h": .int(Int(applied.size.height)),
                    ])
                }
            ),

            AutomationCommand(
                name: "enterFullscreenVideo",
                area: .window,
                summary: "Plays the main window's video full screen, the way View ▸ Enter Full Screen Video does. Test mode: with x, y, w and h it opens as a plain window at that frame instead, which takes no Space and can sit off the main screen.",
                kind: .mutating,
                args: [
                    .init(name: "x", kind: .double, required: false, summary: "Left edge in screen points"),
                    .init(name: "y", kind: .double, required: false, summary: "Bottom edge in screen points"),
                    .init(name: "w", kind: .double, required: false, summary: "Width in points"),
                    .init(name: "h", kind: .double, required: false, summary: "Height in points"),
                ],
                handler: { args, ctx in
                    guard ctx.model.canEnterFullscreenVideo else {
                        throw AutomationError.precondition("no video loaded, or it is already full screen")
                    }
                    let w = try args.optionalDouble("w")
                    let h = try args.optionalDouble("h")
                    if let w, let h {
                        guard ctx.model.mode == .test else { throw AutomationError.precondition("test mode only: a frame for the video window") }
                        let frame = try WindowFrameRequest.resolve(
                            current: .zero, x: try args.optionalDouble("x") ?? 0, y: try args.optionalDouble("y") ?? 0, w: w, h: h
                        )
                        ctx.model.enterFullscreenVideo(.window(frame))
                    } else {
                        ctx.model.enterFullscreenVideo()
                    }
                    return Self.fullscreenVideoState(ctx.model)
                }
            ),

            AutomationCommand(
                name: "setPlayback",
                area: .test,
                summary: "Test mode: moves and starts or stops the main window's player: seconds seeks first, then playing plays or pauses. Replies {playing, seconds}.",
                kind: .mutating,
                args: [
                    .init(name: "seconds", kind: .double, required: false, summary: "Where to seek to"),
                    .init(name: "playing", kind: .boolean, required: false, summary: "Play or pause"),
                ],
                handler: { args, ctx in
                    let playback = ctx.model.playback
                    guard playback.player != nil else { throw AutomationError.precondition("nothing loaded to play") }
                    if let seconds = try args.optionalDouble("seconds") { playback.seek(to: seconds) }
                    if let playing = try args.optionalBool("playing") {
                        if playing { playback.play() } else { playback.pauseIfPlaying() }
                    }
                    return .object(["playing": .bool(playback.isPlaying), "seconds": .double(playback.playerTime)])
                }
            ),

            AutomationCommand(
                name: "addFlagAtPlayhead",
                area: .test,
                summary: "Test mode: adds a flag where the main window's player stands, as M and Playback ▸ Add Flag do; full screen shows its badge. Replies {flag, flags, fullscreenVideo}; flag is null when the open transcript can't take one.",
                kind: .mutating,
                handler: { _, ctx in
                    let before = Set(ctx.model.selectedEntryFlags.map(\.id))
                    ctx.model.addFlagAtPlayhead()
                    let added = ctx.model.selectedEntryFlags.first { !before.contains($0.id) }
                    return .object([
                        "flag": added.map { .object(["time": .double($0.time)]) } ?? .null,
                        "flags": .array(ctx.model.selectedEntryFlags.map { .double($0.time) }),
                        "fullscreenVideo": Self.fullscreenVideoState(ctx.model),
                    ])
                }
            ),

            AutomationCommand(
                name: "copyTimestamp",
                area: .test,
                summary: "Test mode: what Transcript ▸ Copy Time (playhead), Playback ▸ Copy Flags as Timestamps (flags) or a line's Copy Timestamp (segment, with segmentID) copies, written to a private pasteboard, never the general one. Replies {text, fullscreenVideo}; text is null when the command would copy nothing.",
                kind: .mutating,
                args: [
                    .init(name: "what", kind: .string(enum: ["playhead", "flags", "segment"]), required: true, summary: "Which copy command"),
                    .init(name: "segmentID", kind: .integer, required: false, summary: "The line, for segment"),
                ],
                handler: { args, ctx in
                    let pasteboard = NSPasteboard.withUniqueName()
                    defer { pasteboard.releaseGlobally() }
                    switch try args.string("what") {
                    case "playhead":
                        guard ctx.model.playback.player != nil else { throw AutomationError.precondition("nothing loaded to play") }
                        ctx.model.copyTime(of: ctx.model.playback, pasteboard: pasteboard)
                    case "flags":
                        ctx.model.copyFlagsAsTimestamps(pasteboard: pasteboard)
                    default:
                        let id = try args.int("segmentID")
                        guard let segment = ctx.model.transcript?.segments.first(where: { $0.id == id }) else {
                            throw AutomationError.invalidArgs(field: "segmentID", reason: "no line \(id) in the open transcript")
                        }
                        ctx.model.copyTimestamp(of: segment, pasteboard: pasteboard)
                    }
                    return .object([
                        "text": pasteboard.string(forType: .string).map { .string($0) } ?? .null,
                        "fullscreenVideo": Self.fullscreenVideoState(ctx.model),
                    ])
                }
            ),

            AutomationCommand(
                name: "exitFullscreenVideo",
                area: .window,
                summary: "Leaves the full-screen video, the way Esc does.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.exitFullscreenVideo()
                    return Self.fullscreenVideoState(ctx.model)
                }
            ),

            AutomationCommand(
                name: "openYouTubeSheet",
                area: .window,
                summary: "Opens the link sheet.",
                kind: .mutating,
                handler: { _, ctx in
                    try ctx.require(.youtube)
                    ctx.model.openLinkSheet(prefill: nil)
                    return .object(["open": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "closeYouTubeSheet",
                area: .window,
                summary: "Closes the link sheet.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.youtubeSheetOpen = false
                    return .object(["open": .bool(false)])
                }
            ),

            AutomationCommand(
                name: "fetchYouTubeSubs",
                area: .window,
                summary: "Fetches the captions of a link without transcribing. Parks the link while a take or run is in flight.",
                kind: .mutating,
                args: [
                    .init(name: "url", kind: .string(), required: true, summary: "Link to a page, or to an audio or video file"),
                ],
                handler: { args, ctx in
                    try ctx.require(.youtube)
                    let url = try args.string("url")
                    ctx.model.showLinkRunPage()
                    let handoff = ctx.model.fetchYouTubeSubs(urlString: url)
                    return .object([
                        "started": .bool(handoff == .started),
                        "parked": .bool(handoff == .parked),
                    ])
                }
            ),

            AutomationCommand(
                name: "openEntryInNewWindow",
                area: .window,
                summary: "Opens a library entry in its own read-only transcript window, the way ⇧⌘N and the row's context menu do. The window is titled after the entry; getState.openEntryWindows lists what is open.",
                kind: .mutating,
                args: [
                    .init(name: "entryID", kind: .string(), required: true, summary: "Library entry ID"),
                ],
                handler: { args, ctx in
                    let id = try args.string("entryID")
                    let opened = ctx.model.openEntryWindow(id)
                    let reason = ctx.model.libraryEntry(id: id) == nil
                        ? "no library entry with that id"
                        : "the app is not ready to open windows yet"
                    return .object([
                        "opened": .bool(opened),
                        "reason": opened ? .null : .string(reason),
                        "openEntryWindows": .array(ctx.model.openEntryWindowIDs.map { .string($0) }),
                    ])
                }
            ),

            AutomationCommand(
                name: "openRecentlyDeleted",
                area: .window,
                summary: "Routes the main window to the Recently Deleted page.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.openRecentlyDeleted()
                    return .object(["open": .bool(true), "route": .string(ctx.model.route.rawValue)])
                }
            ),

            AutomationCommand(
                name: "selectDeletedEntries",
                area: .window,
                summary: "Selects rows on the Recently Deleted page, the way a click would. No ids clears the selection.",
                kind: .mutating,
                args: [
                    .init(name: "ids", kind: .stringArray, required: false, summary: "Entry ids; omit to clear the selection"),
                ],
                handler: { args, ctx in
                    let requested = Set(try args.optionalStringArray("ids") ?? [])
                    let deleted = Set(ctx.model.deletedEntries.map(\.id))
                    ctx.model.recentlyDeletedSelection = requested.intersection(deleted)
                    return .object([
                        "selected": .int(ctx.model.recentlyDeletedSelection.count),
                        "ids": .array(ctx.model.recentlyDeletedSelection.sorted().map { .string($0) }),
                    ])
                }
            ),

            AutomationCommand(
                name: "closeRecentlyDeleted",
                area: .window,
                summary: "Leaves the Recently Deleted page for the Library page, clearing any search.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.closeRecentlyDeleted()
                    return .object(["open": .bool(false), "route": .string(ctx.model.route.rawValue)])
                }
            ),

            AutomationCommand(
                name: "screenshot",
                area: .window,
                summary: "Captures the main window via ScreenCaptureKit and writes a PNG. Needs Screen Recording; if denied it errors with the windowNumber so a granted process can `screencapture -l<n>`.",
                kind: .async,
                args: [
                    .init(name: "path", kind: .string(), required: false, summary: "Bare filename inside the cache; default is timestamped"),
                ],
                handler: { args, ctx in
                    let requested = try args.optionalString("path")
                    return try await ctx.server.runScreenshot(requestedFileName: requested)
                }
            ),

            AutomationCommand(
                name: "revealCacheDirectory",
                area: .window,
                summary: "Reveals the Parola cache directory in Finder.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.revealCacheDirectory()
                    return .object(["revealed": .bool(true)])
                }
            ),

            AutomationCommand(
                name: "showIntroduction",
                area: .window,
                summary: "Restarts the first-run introduction, the way Help ▸ Show Introduction does.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.restartIntroduction()
                    return ParolaAutomationServer.introductionState(ctx.model.introduction, currentModel: ctx.model.settings.selectedModel)
                }
            ),

            AutomationCommand(
                name: "introductionNext",
                area: .window,
                summary: "Moves the introduction on to the next scene; stops on the last one. On the engine scene it commits the chosen engine first, the way the Continue pill does.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.advanceIntroduction()
                    return ParolaAutomationServer.introductionState(ctx.model.introduction, currentModel: ctx.model.settings.selectedModel)
                }
            ),

            AutomationCommand(
                name: "introductionChooseEngine",
                area: .window,
                summary: "Picks one of the engine cards in the introduction. Nothing downloads until the introduction moves on.",
                kind: .mutating,
                args: [
                    .init(name: "id", kind: .string(), required: true, summary: "Model id from getState.introduction.engineChoices"),
                ],
                handler: { args, ctx in
                    ctx.model.introduction.chooseEngine(try args.string("id"))
                    return ParolaAutomationServer.introductionState(ctx.model.introduction, currentModel: ctx.model.settings.selectedModel)
                }
            ),

            AutomationCommand(
                name: "introductionBack",
                area: .window,
                summary: "Moves the introduction back a scene; stops on the first one.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.introduction.back()
                    return ParolaAutomationServer.introductionState(ctx.model.introduction, currentModel: ctx.model.settings.selectedModel)
                }
            ),

            AutomationCommand(
                name: "introductionSkip",
                area: .window,
                summary: "Leaves the introduction and marks it seen, the way the Skip pill does.",
                kind: .mutating,
                handler: { _, ctx in
                    ctx.model.introduction.skip()
                    return ParolaAutomationServer.introductionState(ctx.model.introduction, currentModel: ctx.model.settings.selectedModel)
                }
            ),
        ]
    }
}

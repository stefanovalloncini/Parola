import AppKit
import ParolaCore
import ParolaDictation

@MainActor
final class MenuBarController: NSObject {
    enum Mode: Equatable {
        case hidden
        case full
        case dictationOnly

        init(showExtra: Bool, dictationEnabled: Bool, features: FeatureSet) {
            if showExtra {
                self = .full
            } else if dictationEnabled, features.isEnabled(.dictation) {
                self = .dictationOnly
            } else {
                self = .hidden
            }
        }
    }

    struct MenuSnapshot: Equatable {
        struct Item: Equatable {
            let id: LibraryEntry.ID
            let title: String
            /// The kind's symbol, and under the title "Today 10:02 · 38 min".
            var symbol: String = ""
            var subtitle: String = ""
        }

        var mode: Mode
        var dictateTitle: String
        var showsDictation: Bool
        var showsMicRecording: Bool
        var showsSystemAudio: Bool
        var detectedMeetingApp: String? = nil
        /// The meeting whose prompt waits for an answer: the icon carries a dot and the menu offers it first.
        var pendingMeetingApp: String? = nil
        var captionsShown: Bool = false
        var captionsActive: Bool = false
        var captionsUnavailableReason: String? = nil
        var inputDevices: [AudioInputDevice] = []
        var selectedInputDeviceUID: String = ""
        var showsUpdateCheck: Bool = false
        var showsMicrophonePicker: Bool = false
        var showsDictationMenu = false
        var showsRecentDictations = false
        var recentDictations: [RecentDictation] = []
        var pinned: [Item] = []
        var recents: [Item] = []
        /// Off while a take runs, as File ▸ New Recording is: a second Record would only be refused.
        var canRecordMicrophone: Bool = true
        var canRecordSystemAudio: Bool = true
        /// A take is on: the menu leads with it and leaves out the New Recording items a second take would be refused.
        var takeRunning: Bool = false
        var reading: Reading? = nil
    }

    struct RecentDictation: Equatable {
        let id: UUID
        let title: String
        let subtitle: String
        let bundleID: String?
    }

    struct Reading: Equatable {
        var nowReading: String
        var toggleTitle: String
        var isPaused: Bool
        var canToggle: Bool
        var canSkip: Bool
        var blockedNote: String? = nil
    }

    /// What the status button shows; each change redraws the item, so it is set only when this changes.
    private struct Icon: Equatable {
        let symbol: String
        let cue: String?
        let accent: ThemeColor?
    }

    private weak var model: AppModel?
    private weak var openMenu: NSMenu?
    private let recentDictationsDelegate = RecentDictationsMenuDelegate()
    private let dictationMenuDelegate = DictationSubmenuDelegate()
    private var statusItem: NSStatusItem?
    private var shownIcon: Icon?
    private(set) var lastSnapshot: MenuSnapshot?
    private var lastInputDevices: [AudioInputDevice] = []
    private var takeBlocksRecord: Bool?
    /// The take the extra shows in place of its glyph, and the menu items that lead its menu.
    private var takeFace: RecordingStatusItem.Face?
    private var takeItems: [NSMenuItem] = []
    /// The meeting the icon's dot stands for; nil while the icon is plain.
    private(set) var cuedMeetingApp: String?

    /// Testing seam: what VoiceOver would read off the status button.
    var statusButtonAccessibilityLabel: String? { statusItem?.button?.accessibilityLabel() }
    var statusButtonAccessibilityValue: String? { statusItem?.button?.accessibilityValue() as? String }
    var statusButtonImage: NSImage? { statusItem?.button?.image }

    func bind(_ model: AppModel) {
        self.model = model
        dictationMenuDelegate.model = model
        observeAndRefresh()
        observeTake()
    }

    /// Apart from the rest: a take's session changes with every title keystroke, and only its start and end matter here.
    private func observeTake() {
        guard let model else { return }
        let blocks = withObservationTracking {
            model.recordingActive
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeTake() }
        }
        guard blocks != takeBlocksRecord else { return }
        takeBlocksRecord = blocks
        refresh()
    }

    private func observeAndRefresh() {
        guard let model else { return }
        withObservationTracking {
            _ = model.showMenuBarExtra
            _ = model.libraryVersion
            _ = model.settings.dictationEnabled
            _ = model.dictationState
            _ = model.dictationController.lastOutcome
            _ = model.dictationHistory.revision
            _ = model.settings.dictationHistoryEnabled
            _ = model.libraryEntries
            _ = model.inputDeviceUID
            _ = model.readAloud.state
            _ = model.readAloud.identity
            _ = model.readAloud.sentenceStarted
            if model.features.isEnabled(.meetings) {
                _ = model.detectedMeetingAppName
                _ = model.meetingDetectedApp
            }
            if model.features.isEnabled(.liveCaptions) {
                _ = model.settings.selectedModel
                _ = model.liveCaptions?.isActive
            }
        } onChange: { [weak self] in
            // Tracking is one-shot: re-arm before rebuilding so nothing that lands meanwhile is missed.
            Task { @MainActor in self?.observeAndRefresh() }
        }
        refresh()
    }

    static func snapshot(for model: AppModel, mode: Mode? = nil) -> MenuSnapshot {
        let mode = mode ?? Mode(showExtra: model.showMenuBarExtra, dictationEnabled: model.settings.dictationEnabled, features: model.features)
        var snapshot = MenuSnapshot(
            mode: mode,
            dictateTitle: dictationMenuItem(for: model.dictationState).title,
            showsDictation: model.features.isEnabled(.dictation),
            showsMicRecording: model.features.isEnabled(.micRecording),
            showsSystemAudio: model.features.isEnabled(.meetings)
        )
        snapshot.reading = reading(of: model)
        snapshot.showsDictationMenu = snapshot.showsDictation && model.settings.dictationEnabled
        snapshot.showsRecentDictations = snapshot.showsDictation && model.dictationHistoryIsOn
        if snapshot.showsRecentDictations {
            snapshot.recentDictations = model.dictationHistory.visibleRecords().lazy.filter(\.hasText).prefix(10).map(Self.recentItem)
        }
        guard mode == .full else { return snapshot }
        if model.features.isEnabled(.meetings) {
            snapshot.detectedMeetingApp = model.detectedMeetingAppName
            snapshot.pendingMeetingApp = model.meetingDetectedApp
        }
        if model.features.isEnabled(.liveCaptions) {
            snapshot.captionsShown = true
            snapshot.captionsActive = model.liveCaptions?.isActive ?? false
            snapshot.captionsUnavailableReason = model.liveCaptionsUnavailableReason
        }
        snapshot.selectedInputDeviceUID = model.inputDeviceUID
        snapshot.canRecordMicrophone = model.canStartTake(.microphone)
        snapshot.canRecordSystemAudio = model.canStartTake(.systemAudio)
        snapshot.takeRunning = model.recordingActive
        snapshot.showsUpdateCheck = SparkleUpdater.feedURLConfigured
        snapshot.showsMicrophonePicker = SettingsRoute.microphone.isVisible(features: model.features)
        let entries = model.libraryEntries
        snapshot.pinned = entries.lazy.filter(\.pinned).prefix(5).map { Self.item($0, showsAITitle: model.settings.showAITitles) }
        snapshot.recents = RecentEntries.most(of: entries, limit: 8).map { Self.item($0, showsAITitle: model.settings.showAITitles) }
        return snapshot
    }

    private static func reading(of model: AppModel) -> Reading? {
        let controller = model.readAloud
        switch controller.state {
        case .preparing, .reading, .waiting, .paused: break
        case .idle, .failed, .noVoice: return nil
        }
        guard let item = controller.item else { return nil }
        let transport = model.readingTransport
        return Reading(
            nowReading: String(localized: "Now Reading: \(ReadAloudController.label(of: item.source)) · \(item.title)"),
            toggleTitle: transport.toggleTitle,
            isPaused: transport.toggle == .resume,
            canToggle: transport.toggleEnabled,
            canSkip: transport.stepEnabled,
            blockedNote: transport.blockedMessage
        )
    }

    private static let readingIdentifiers = ["MenuBar.PauseReading", "MenuBar.SkipSentence", "MenuBar.StopReading"]

    private static func readingItems(_ reading: Reading, target: AnyObject?) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let note = reading.blockedNote {
            items.append(noteItem(note))
        }
        let toggle = menuItem(
            title: reading.toggleTitle, action: reading.isPaused ? #selector(resumeReading) : #selector(pauseReading),
            target: target, identifier: readingIdentifiers[0], symbol: reading.isPaused ? "play.fill" : "pause.fill"
        )
        toggle.isEnabled = reading.canToggle
        let skip = menuItem(title: String(localized: "Skip Sentence"), action: #selector(skipSentence), target: target, identifier: readingIdentifiers[1], symbol: "forward")
        skip.isEnabled = reading.canSkip
        let stop = menuItem(title: String(localized: "Stop Reading"), action: #selector(stopReading), target: target, identifier: readingIdentifiers[2], symbol: "stop.fill")
        return items + [toggle, skip, stop]
    }

    private static func noteItem(_ note: String) -> NSMenuItem {
        let line = NSMenuItem(title: note, action: nil, keyEquivalent: "")
        line.isEnabled = false
        line.identifier = NSUserInterfaceItemIdentifier(readingNoteIdentifier)
        return line
    }

    private static let readingNoteIdentifier = "MenuBar.ReadingNote"

    /// An open menu keeps the items it was built with, so a state change rewrites the reading items where they stand.
    static func updateReadingItems(in menu: NSMenu, for reading: Reading, target: AnyObject?) {
        let noteIndex = menu.items.firstIndex { $0.identifier?.rawValue == readingNoteIdentifier }
        let toggleIndex = menu.items.firstIndex { $0.identifier?.rawValue == readingIdentifiers[0] }
        if let note = reading.blockedNote {
            if let noteIndex {
                menu.items[noteIndex].title = note
            } else if let toggleIndex {
                menu.insertItem(noteItem(note), at: toggleIndex)
            }
        } else if let noteIndex {
            menu.removeItem(at: noteIndex)
        }
        for item in menu.items {
            switch item.identifier?.rawValue {
            case readingIdentifiers[0]:
                item.title = reading.toggleTitle
                item.image = symbolImage(reading.isPaused ? "play.fill" : "pause.fill")
                item.action = reading.isPaused ? #selector(resumeReading) : #selector(pauseReading)
                item.target = target
                item.isEnabled = reading.canToggle
            case readingIdentifiers[1]:
                item.isEnabled = reading.canSkip
            default:
                continue
            }
        }
    }

    private static func recentItem(_ record: DictationRecord) -> RecentDictation {
        let time = record.date.formatted(.dateTime.hour().minute().locale(AppFormat.locale))
        let lead = record.outcome.chipTitle ?? record.appName ?? String(localized: "Dictation")
        return RecentDictation(id: record.id, title: record.headline, subtitle: "\(lead) · \(time)", bundleID: record.bundleID)
    }

    private static func item(_ entry: LibraryEntry, showsAITitle: AITitles) -> MenuSnapshot.Item {
        MenuSnapshot.Item(
            id: entry.id,
            title: LibraryEntryDisplay.listTitle(for: entry, showsAITitle: showsAITitle),
            symbol: DS.categorySymbol(for: entry.category),
            subtitle: [LibraryRowFormat.when(entry.createdAt, under: nil), LibraryRowFormat.duration(entry.durationSeconds)]
                .compactMap { $0 }.joined(separator: " · ")
        )
    }

    private func refresh() {
        guard let model else { return }
        let snapshot = Self.snapshot(for: model)
        defer { lastSnapshot = snapshot }
        if snapshot.mode != lastSnapshot?.mode {
            applyVisibility(snapshot.mode != .hidden)
        }
        if snapshot != lastSnapshot, let openMenu, let reading = snapshot.reading {
            Self.updateReadingItems(in: openMenu, for: reading, target: self)
        }
        guard snapshot.mode != .hidden else { return }
        applyIcon(meetingCue: snapshot.pendingMeetingApp)
        guard snapshot != lastSnapshot else { return }
        rebuildMenu(snapshot)
    }

    private func applyVisibility(_ visible: Bool) {
        if visible {
            if statusItem == nil {
                statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                shownIcon = nil
            }
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            shownIcon = nil
            cuedMeetingApp = nil
        }
    }

    static func symbolName(dictationEnabled: Bool, state: DictationCoordinator.State, onClipboard: Bool = false) -> String {
        guard dictationEnabled else { return "waveform" }
        switch state {
        case .idle: return "mic"
        case .listening: return "mic.fill"
        case .transcribing: return "waveform"
        case .failed: return onClipboard ? "mic" : "mic.slash"
        }
    }

    /// The brand's bars stand for Parola while nothing is happening; dictation listening, failing or transcribing keeps its own symbol.
    static func usesBrandGlyph(dictationEnabled: Bool, state: DictationCoordinator.State) -> Bool {
        guard dictationEnabled else { return true }
        if case .idle = state { return true }
        return false
    }

    private func applyIcon(meetingCue app: String?) {
        guard let model, let button = statusItem?.button else { return }
        if let takeFace {
            shownIcon = nil
            cuedMeetingApp = nil
            button.image = nil
            button.imagePosition = .noImage
            button.attributedTitle = RecordingStatusItem.attributedTitle(
                clock: takeFace.clock, lamp: takeFace.lamp, callEnded: takeFace.callEnded, micMuted: takeFace.micMuted
            )
            button.setAccessibilityLabel(takeFace.spoken)
            button.setAccessibilityValue(nil)
            return
        }
        let dictationEnabled = model.settings.dictationEnabled && model.features.isEnabled(.dictation)
        let icon = Icon(
            symbol: Self.symbolName(
                dictationEnabled: dictationEnabled, state: model.dictationState, onClipboard: model.dictationController.failureIsOnClipboard
            ),
            cue: app,
            accent: app == nil ? nil : DS.theme.accentInk
        )
        let brand = Self.usesBrandGlyph(dictationEnabled: dictationEnabled, state: model.dictationState)
        let shown = Icon(symbol: brand ? "parola.glyph" : icon.symbol, cue: icon.cue, accent: icon.accent)
        guard shown != shownIcon else { return }
        shownIcon = shown
        let image = brand ? AppIconArtwork.menuBarGlyph() : NSImage(systemSymbolName: icon.symbol, accessibilityDescription: "Parola")
        image?.isTemplate = true
        button.image = image
        button.imagePosition = app == nil ? .imageOnly : .imageLeading
        button.imageHugsTitle = true
        button.attributedTitle = app == nil ? NSAttributedString() : Self.meetingCue()
        button.setAccessibilityLabel(AppVariant.current.name)
        button.setAccessibilityValue(app.map(Self.meetingCueSpokenValue))
        cuedMeetingApp = app
    }

    /// The notification's own title and body, said together — the dot's attachment carries no title of its own for VoiceOver to read.
    static func meetingCueSpokenValue(for app: String) -> String {
        "\(AppModel.callStartedTitle(for: app)). \(AppModel.callStartedQuestion())"
    }

    private static let cueDiameter: CGFloat = 6
    private static var drawnCueDot: (accent: ThemeColor, image: NSImage)?

    /// A dot in `accentInk` after the icon, raised to its top; the icon stays a template, so it keeps the menu bar's ink.
    static func meetingCue(font: NSFont = .menuBarFont(ofSize: 0)) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.image = cueDot(accent: DS.theme.accentInk)
        attachment.bounds = NSRect(x: 0, y: font.capHeight - cueDiameter, width: cueDiameter, height: cueDiameter)
        return NSAttributedString(attachment: attachment)
    }

    /// One dot per accent; it draws itself as it shows, so its colour still follows light and dark.
    private static func cueDot(accent: ThemeColor) -> NSImage {
        if let drawnCueDot, drawnCueDot.accent == accent { return drawnCueDot.image }
        let accentInk = accent.nsColor
        let image = NSImage(size: NSSize(width: cueDiameter, height: cueDiameter), flipped: false) { rect in
            accentInk.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        drawnCueDot = (accent, image)
        return image
    }

    private func rebuildMenu(_ snapshot: MenuSnapshot) {
        guard let statusItem else { return }
        let menu = Self.menu(for: snapshot, target: self, leading: takeItems.compactMap { $0.copy() as? NSMenuItem })
        menu.delegate = self
        menu.items.first { $0.identifier == Self.recentDictationsIdentifier }?.submenu?.delegate = recentDictationsDelegate
        menu.items.first { $0.identifier == Self.dictationMenuIdentifier }?.submenu?.delegate = dictationMenuDelegate
        statusItem.menu = menu
    }

    // MARK: - Menu builder

    private static let microphoneItemIdentifier = NSUserInterfaceItemIdentifier("MenuBar.Microphone")

    /// An autoenabling `NSMenu` would silently re-enable a disabled item (e.g. Live Captions) on display.
    static func menu(for snapshot: MenuSnapshot, target: AnyObject?, leading: [NSMenuItem] = []) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in leading + (leading.isEmpty ? [] : [.separator()]) + items(for: snapshot, target: target) {
            menu.addItem(item)
        }
        return menu
    }

    /// A nil target leaves every item unwired.
    static func items(for snapshot: MenuSnapshot, target: AnyObject?) -> [NSMenuItem] {
        switch snapshot.mode {
        case .hidden:
            return []
        case .dictationOnly:
            var items = [menuItem(title: snapshot.dictateTitle, action: #selector(toggleDictation), target: target)]
            if snapshot.showsDictationMenu { items.append(dictationMenuItem()) }
            if snapshot.showsRecentDictations { items.append(recentDictationsItem(snapshot, target: target)) }
            items.append(.separator())
            if let reading = snapshot.reading {
                items.append(contentsOf: readingItems(reading, target: target))
                items.append(.separator())
            }
            items.append(menuItem(title: String(localized: "Open Parola"), action: #selector(openParola), target: target))
            items.append(menuItem(title: String(localized: "Quit Parola"), action: #selector(quitApp), target: target, key: "q"))
            return items
        case .full:
            break
        }

        var items: [NSMenuItem] = []
        if let app = snapshot.pendingMeetingApp {
            items.append(detectedMeetingItem(app, enabled: snapshot.canRecordSystemAudio, target: target))
            items.append(menuItem(title: String(localized: "Not Now"), action: #selector(dismissMeetingPrompt), target: target))
            items.append(.separator())
        }
        items.append(menuItem(title: String(localized: "Open Parola"), action: #selector(openParola), target: target))
        if let reading = snapshot.reading {
            let line = NSMenuItem(title: reading.nowReading, action: nil, keyEquivalent: "")
            line.isEnabled = false
            line.identifier = NSUserInterfaceItemIdentifier("MenuBar.NowReading")
            items.append(line)
            items.append(contentsOf: readingItems(reading, target: target))
        }
        items.append(.separator())

        items.append(contentsOf: recordItems(for: snapshot, target: target, offeredAbove: snapshot.pendingMeetingApp))
        if snapshot.captionsShown {
            items.append(liveCaptionsItem(for: snapshot, target: target))
        }
        if snapshot.showsDictation {
            items.append(menuItem(title: snapshot.dictateTitle, action: #selector(toggleDictation), target: target, symbol: DS.categorySymbol(for: .dictation)))
            if snapshot.showsDictationMenu { items.append(dictationMenuItem()) }
            if snapshot.showsRecentDictations { items.append(recentDictationsItem(snapshot, target: target)) }
        }
        items.append(menuItem(title: String(localized: "Open Files…"), action: #selector(openFile), target: target, symbol: DS.Symbol.openFiles))
        items.append(.separator())

        // A take lists its own microphones with its controls, and those change only the take.
        if snapshot.showsMicrophonePicker, !snapshot.takeRunning {
            items.append(microphoneItem(for: snapshot, target: target))
        }
        items.append(menuItem(title: String(localized: "Settings…"), action: #selector(openSettings), target: target, key: ","))
        if snapshot.showsUpdateCheck {
            items.append(menuItem(title: String(localized: "Check for Updates…"), action: #selector(checkForUpdates), target: target))
        }
        items.append(.separator())

        if !snapshot.pinned.isEmpty {
            items.append(NSMenuItem.sectionHeader(title: String(localized: "Pinned")))
            items.append(contentsOf: snapshot.pinned.map { entryItem($0, target: target) })
            items.append(.separator())
        }

        if snapshot.recents.isEmpty {
            let noneItem = NSMenuItem(title: String(localized: "No transcripts yet"), action: nil, keyEquivalent: "")
            noneItem.isEnabled = false
            items.append(noneItem)
        } else {
            items.append(NSMenuItem.sectionHeader(title: String(localized: "Recent")))
            items.append(contentsOf: snapshot.recents.map { entryItem($0, target: target) })
        }
        items.append(.separator())
        items.append(menuItem(title: String(localized: "Quit Parola"), action: #selector(quitApp), target: target, key: "q"))
        return items
    }

    /// The File menu's names, with the detected meeting after them as in the toolbar's Record menu, unless the menu already offers it above.
    static func recordItems(for snapshot: MenuSnapshot, target: AnyObject?, offeredAbove: String? = nil) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        guard !snapshot.takeRunning else { return items }
        if snapshot.showsMicRecording {
            let mic = menuItem(title: String(localized: "New Recording"), action: #selector(recordMic), target: target, symbol: DS.Symbol.microphone)
            mic.isEnabled = snapshot.canRecordMicrophone
            items.append(mic)
        }
        guard snapshot.showsSystemAudio else { return items }
        let system = menuItem(title: String(localized: "New System Audio Recording"), action: #selector(recordSystem), target: target, symbol: DS.Symbol.systemAudio)
        system.isEnabled = snapshot.canRecordSystemAudio
        items.append(system)
        if let app = snapshot.detectedMeetingApp, app != offeredAbove {
            items.append(detectedMeetingItem(app, enabled: snapshot.canRecordSystemAudio, target: target))
        }
        return items
    }

    private static func detectedMeetingItem(_ app: String, enabled: Bool, target: AnyObject?) -> NSMenuItem {
        let item = menuItem(title: String(localized: "Record \(app) Meeting"), action: #selector(recordDetectedMeeting(_:)), target: target)
        item.image = MeetingPromptBanner.appIcon(named: app).map { icon in
            let copy = icon.copy() as? NSImage ?? icon
            copy.size = NSSize(width: 16, height: 16)
            return copy
        } ?? symbolImage(DS.categorySymbol(for: .meeting))
        item.representedObject = app
        item.isEnabled = enabled
        return item
    }

    /// The Dock icon's menu, whatever the menu bar shows; a nil target leaves every item unwired.
    static func dockItems(for snapshot: MenuSnapshot, endTitle: String?, target: AnyObject?) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let endTitle {
            items.append(menuItem(title: endTitle, action: #selector(endTake), target: target))
        } else {
            items.append(contentsOf: recordItems(for: snapshot, target: target))
        }
        if snapshot.captionsShown {
            items.append(liveCaptionsItem(for: snapshot, target: target))
        }
        if snapshot.showsDictation {
            items.append(menuItem(title: snapshot.dictateTitle, action: #selector(toggleDictation), target: target))
        }
        if let reading = snapshot.reading {
            if !items.isEmpty { items.append(.separator()) }
            items.append(contentsOf: readingItems(reading, target: target))
        }
        return items
    }

    func dockMenu() -> NSMenu? {
        guard let model else { return nil }
        let take = model.recording
        let endTitle = TakeRemote.canEnd(take) ? TakeRemote.endTitle(for: take) : nil
        let items = Self.dockItems(for: Self.snapshot(for: model, mode: .full), endTitle: endTitle, target: self)
        guard !items.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        for item in items {
            menu.addItem(item)
        }
        return menu
    }

    private static func liveCaptionsItem(for snapshot: MenuSnapshot, target: AnyObject?) -> NSMenuItem {
        let title = snapshot.captionsActive
            ? String(localized: "Stop Live Captions")
            : String(localized: "Start Live Captions")
        let item = menuItem(title: title, action: #selector(toggleLiveCaptions), target: target, symbol: "captions.bubble")
        if let reason = snapshot.captionsUnavailableReason {
            item.isEnabled = false
            item.toolTip = reason
        }
        return item
    }

    private static let recentDictationsIdentifier = NSUserInterfaceItemIdentifier("MenuBar.RecentDictations")
    static let dictationMenuIdentifier = NSUserInterfaceItemIdentifier("MenuBar.DictationMenu")

    /// Filled as it opens, for the app in front then, by the builder the overlay's menu uses.
    static func dictationMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: String(localized: "Dictation"), action: nil, keyEquivalent: "")
        item.identifier = dictationMenuIdentifier
        item.image = symbolImage("slider.horizontal.3")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        item.submenu = submenu
        return item
    }

    static func recentDictationsItem(_ snapshot: MenuSnapshot, target: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem(title: String(localized: "Recent Dictations"), action: nil, keyEquivalent: "")
        item.identifier = recentDictationsIdentifier
        item.image = symbolImage("clock.arrow.circlepath")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        if snapshot.recentDictations.isEmpty {
            let none = NSMenuItem(title: String(localized: "No dictations yet"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            submenu.addItem(none)
        }
        for entry in snapshot.recentDictations {
            let icon = recentIcon(for: entry.bundleID)
            let copy = NSMenuItem(title: entry.title, action: #selector(copyRecentDictation(_:)), keyEquivalent: "")
            copy.target = target
            copy.representedObject = entry.id
            copy.subtitle = entry.subtitle
            copy.image = icon
            let insert = NSMenuItem(title: entry.title, action: #selector(insertRecentDictation(_:)), keyEquivalent: "")
            insert.target = target
            insert.representedObject = entry.id
            insert.isAlternate = true
            insert.keyEquivalentModifierMask = .option
            insert.image = icon
            submenu.addItem(copy)
            submenu.addItem(insert)
        }
        if !snapshot.recentDictations.isEmpty { submenu.addItem(.separator()) }
        submenu.addItem(menuItem(title: String(localized: "Show All Dictations…"), action: #selector(showAllDictations), target: target))
        item.submenu = submenu
        return item
    }

    private static func recentIcon(for bundleID: String?) -> NSImage? {
        guard let bundleID,
              let icon = SourceAppIconCache.shared.icon(for: bundleID) ?? SourceAppIcon.workspaceIcon(forBundleID: bundleID)
        else { return symbolImage(DS.categorySymbol(for: .dictation)) }
        let copy = icon.copy() as? NSImage ?? icon
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }

    private static func microphoneItem(for snapshot: MenuSnapshot, target: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem(title: String(localized: "Microphone"), action: nil, keyEquivalent: "")
        item.identifier = microphoneItemIdentifier
        item.submenu = microphoneSubmenu(devices: snapshot.inputDevices, selectedUID: snapshot.selectedInputDeviceUID, target: target)
        return item
    }

    private static func microphoneSubmenu(devices: [AudioInputDevice], selectedUID: String, target: AnyObject?) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let systemDefault = menuItem(title: String(localized: "System Default"), action: #selector(selectInputDevice(_:)), target: target)
        systemDefault.representedObject = ""
        systemDefault.state = selectedUID.isEmpty ? .on : .off
        submenu.addItem(systemDefault)
        for device in devices {
            let deviceItem = menuItem(title: device.name, action: #selector(selectInputDevice(_:)), target: target)
            deviceItem.representedObject = device.uid
            deviceItem.state = device.uid == selectedUID ? .on : .off
            submenu.addItem(deviceItem)
        }
        return submenu
    }

    /// A menu grows as wide as its longest title, so a long one is cut and the tooltip has it whole.
    private static func entryItem(_ entry: MenuSnapshot.Item, target: AnyObject?) -> NSMenuItem {
        let title = DictationRecord.headline(of: entry.title, limit: 50)
        let item = NSMenuItem(title: title, action: #selector(loadEntryAction(_:)), keyEquivalent: "")
        if title != entry.title { item.toolTip = entry.title }
        item.target = target
        item.representedObject = entry.id
        if !entry.symbol.isEmpty { item.image = symbolImage(entry.symbol) }
        if !entry.subtitle.isEmpty { item.subtitle = entry.subtitle }
        return item
    }

    private static func menuItem(
        title: String, action: Selector, target: AnyObject?, key: String = "", identifier: String? = nil, symbol: String? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target
        item.identifier = identifier.map { NSUserInterfaceItemIdentifier($0) }
        if let symbol { item.image = symbolImage(symbol) }
        return item
    }

    /// A 13 pt regular template symbol, the size menu items draw their icons at.
    static func symbolImage(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
    }

    @objc private func pauseReading() {
        guard let model else { return }
        Task { await model.pauseReading() }
    }

    @objc private func resumeReading() {
        guard let model else { return }
        Task { await model.resumeReading() }
    }

    @objc private func skipSentence() {
        guard let model else { return }
        Task { await model.skipReading(by: 1) }
    }

    @objc private func stopReading() {
        guard let model else { return }
        Task { await model.stopReading() }
    }

    @objc private func openParola() {
        model?.bringMainWindowForward()
    }

    /// Parola stays where it is: a take started here runs behind the menu bar item and the pill.
    @objc private func recordMic() {
        model?.startRecording(source: .microphone)
    }

    @objc private func recordSystem() {
        model?.startRecording(source: .systemAudio)
    }

    @objc private func endTake() {
        guard let model else { return }
        TakeRemote.stopOrCancel(model, cancels: model.recording?.isArming == true)
    }

    @objc private func recordDetectedMeeting(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? String else { return }
        model?.startMeetingRecording(appName: app)
    }

    @objc private func dismissMeetingPrompt() {
        model?.dismissMeetingPrompt()
    }

    @objc private func openFile() {
        NSApp.activate(ignoringOtherApps: true)
        model?.presentOpenPanel()
    }

    @objc private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        model?.showSettingsWindow()
    }

    @objc private func checkForUpdates() {
        SparkleUpdater.shared.checkForUpdates()
    }

    @objc private func toggleLiveCaptions() {
        model?.toggleLiveCaptions()
    }

    @objc private func selectInputDevice(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        model?.chooseInputDevice(uid: uid, name: sender.title)
    }

    /// Keyed to the session, not the enabled flag: "Stop" on an enabled-but-idle
    /// dictation was a dead item that could never actually stop anything.
    static func dictationMenuItem(for state: DictationCoordinator.State) -> (title: String, stops: Bool) {
        if case .listening = state {
            return (String(localized: "Stop Dictation"), true)
        }
        return (String(localized: "Start Dictation"), false)
    }

    @objc private func toggleDictation() {
        guard let model else { return }
        if Self.dictationMenuItem(for: model.dictationState).stops {
            model.stopDictationFromIntent()
        } else {
            model.startDictationFromIntent()
        }
    }

    @objc private func loadEntryAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        NSApp.activate(ignoringOtherApps: true)
        model?.loadEntry(id)
    }

    @objc private func copyRecentDictation(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        model?.copyDictations([id])
    }

    @objc private func insertRecentDictation(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let model else { return }
        Task { await model.insertDictationIntoFrontmostApp(id) }
    }

    @objc private func showAllDictations() {
        model?.bringMainWindowForward()
        model?.openDictationHistory()
    }

    @objc private func quitApp() {
        AppQuit.request()
    }
}

extension MenuBarController: DictationOpenMenuClosing {
    var hasOpenMenu: Bool { openMenu != nil }

    func cancelOpenMenu() {
        openMenu?.cancelTrackingWithoutAnimation()
    }
}

extension MenuBarController: TakeMenuHost {
    var hasTake: Bool { takeFace != nil }

    /// The item's title follows the take every time; its menu is rebuilt only when what the menu says has changed.
    func showTake(face: RecordingStatusItem.Face, items: [NSMenuItem]) {
        let menuChanged = face.controls != takeFace?.controls || face.notice != takeFace?.notice
        let wasShowing = takeFace != nil
        takeFace = face
        takeItems = items
        guard let model, statusItem != nil else { return }
        applyIcon(meetingCue: nil)
        if menuChanged || !wasShowing { rebuildMenu(lastSnapshot ?? Self.snapshot(for: model)) }
    }

    func clearTake() {
        guard takeFace != nil else { return }
        takeFace = nil
        takeItems = []
        shownIcon = nil
        guard let model, statusItem != nil else { return }
        let snapshot = lastSnapshot ?? Self.snapshot(for: model)
        applyIcon(meetingCue: snapshot.pendingMeetingApp)
        rebuildMenu(snapshot)
    }
}

extension MenuBarController: NSMenuDelegate {
    /// CoreAudio device attach/detach isn't Observation-tracked, so the picker re-scans on open.
    func menuWillOpen(_ menu: NSMenu) {
        readingMenuOpened(menu)
        if takeFace != nil, model?.takeHasMicrophone == true { model?.refreshTakeInputDevices() }
        guard let model, lastSnapshot?.showsMicrophonePicker == true else { return }
        installMicrophoneSubmenu(devices: lastInputDevices, into: menu, selectedUID: model.checkedInputUID(among: lastInputDevices))
        Task { @MainActor [weak self] in
            guard let self, let model = self.model else { return }
            let lookup = model.inputDevicesLookup
            let devices = await AppModel.askCoreAudio { lookup() }
            guard devices != self.lastInputDevices else { return }
            self.lastInputDevices = devices
            self.installMicrophoneSubmenu(devices: devices, into: menu, selectedUID: model.checkedInputUID(among: devices))
        }
    }

    func readingMenuOpened(_ menu: NSMenu) {
        openMenu = menu
    }

    func menuDidClose(_ menu: NSMenu) {
        if openMenu === menu { openMenu = nil }
    }

    private func installMicrophoneSubmenu(devices: [AudioInputDevice], into menu: NSMenu, selectedUID: String) {
        for item in menu.items where item.identifier == Self.microphoneItemIdentifier {
            item.submenu = Self.microphoneSubmenu(devices: devices, selectedUID: selectedUID, target: self)
        }
    }
}

/// Sets the ⌥ item of Recent Dictations to name the app in front, and drops it while Parola is the one in front.
private final class RecentDictationsMenuDelegate: NSObject, NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        let front = NSWorkspace.shared.frontmostApplication
        let name = front?.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : front?.localizedName
        for item in menu.items where item.isAlternate {
            item.isHidden = name == nil
            if let name { item.subtitle = String(localized: "Insert into \(name)") }
        }
    }
}

@MainActor
final class DictationSubmenuDelegate: NSObject, NSMenuDelegate {
    weak var model: AppModel?
    var frontmostApp: @MainActor () -> DictationMenuApp? = { DictationMenuApp.frontmost() }
    private var actions: DictationMenuActions?

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let model else { return }
        let actions = DictationMenuActions(model: model, app: frontmostApp())
        self.actions = actions
        DictationMenu.populate(menu, with: model.dictationMenuContent(for: actions.app), target: actions)
    }
}

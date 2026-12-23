import Foundation
import Observation
import ParolaCore

/// Where the Library page shows the shortcut row.
enum LibraryPageShortcuts: String, CaseIterable, Identifiable, Sendable {
    case never, whenSidebarHidden, always

    var id: String { rawValue }

    var title: String {
        switch self {
        case .never: String(localized: "Never")
        case .whenSidebarHidden: String(localized: "When the sidebar is hidden")
        case .always: String(localized: "Always")
        }
    }
}

/// The shortcut list and where it shows. The sidebar tiles and the Library row both read this one object, so neither redraws the pages around them.
@MainActor
@Observable
final class ShortcutStore {
    nonisolated static let listKey = SettingKey.libraryShortcuts.rawValue
    nonisolated static let sidebarKey = SettingKey.shortcutsInSidebar.rawValue
    nonisolated static let libraryPageKey = SettingKey.shortcutsOnLibraryPage.rawValue
    nonisolated static let hiddenAppsKey = SettingKey.hiddenRecordApps.rawValue

    private(set) var meetingApps: [LibraryShortcut] = []
    private(set) var meetingAppsLoaded = false
    private(set) var appNames: [String: String] = [:]
    private var stored: [LibraryShortcut]?
    private(set) var inSidebar = true
    private(set) var libraryPage = LibraryPageShortcuts.whenSidebarHidden
    private(set) var collapsedChoice: Bool?
    /// Bundle IDs the user took off the Record an App lists, in the order they were hidden.
    private(set) var hiddenApps: [String] = []
    /// Set by Edit Shortcuts…, so the Shortcuts pane opens at the buttons instead of the keys.
    var asksForButtons = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let features: FeatureSet
    @ObservationIgnored private let installedLookup: @Sendable (String) -> Bool

    init(
        defaults: UserDefaults = DefaultsStore.current,
        features: FeatureSet = .all,
        isInstalled: @escaping @Sendable (String) -> Bool = { SourceAppIcon.appURL(forBundleID: $0) != nil }
    ) {
        self.defaults = defaults
        self.features = features
        self.installedLookup = isInstalled
        reload()
    }

    func reload() {
        stored = defaults.string(forKey: SettingKey.libraryShortcuts.rawValue).flatMap(LibraryShortcut.decode)
        inSidebar = defaults.bool(.shortcutsInSidebar)
        libraryPage = LibraryPageShortcuts(rawValue: defaults.string(.shortcutsOnLibraryPage)) ?? .whenSidebarHidden
        collapsedChoice = defaults.object(forKey: SettingKey.shortcutsSidebarCollapsed.rawValue) as? Bool
        hiddenApps = defaults.string(.hiddenRecordApps).split(separator: ",").map(String.init)
    }

    // MARK: - Apps hidden from Record an App

    func isHidden(_ bundleID: String) -> Bool {
        hiddenApps.contains(bundleID)
    }

    func setHidden(_ hidden: Bool, bundleID: String) {
        guard hidden != isHidden(bundleID) else { return }
        hiddenApps = hidden ? hiddenApps + [bundleID] : hiddenApps.filter { $0 != bundleID }
        defaults.set(hiddenApps.joined(separator: ","), for: .hiddenRecordApps)
    }

    func showAllHiddenApps() {
        guard !hiddenApps.isEmpty else { return }
        hiddenApps = []
        defaults.set("", for: .hiddenRecordApps)
    }

    // MARK: - Meeting apps

    /// Looks the meeting apps up once per call, off the main thread: LaunchServices can stall.
    func refreshMeetingApps() async {
        let lookup = installedLookup
        let found = (try? await OffMain.io(qos: .utility) { MeetingShortcutApps.installed(where: lookup) }) ?? []
        if found != meetingApps { meetingApps = found }
        let wanted = (all + found).compactMap(\.bundleID)
        let names = (try? await OffMain.io(qos: .utility) {
            wanted.reduce(into: [String: String]()) { $0[$1] = CaptionAppList.installedName(forBundleID: $1) }
        }) ?? [:]
        if names != appNames { appNames = names }
        meetingAppsLoaded = true
    }

    // MARK: - The list

    /// The saved list, or the defaults while there is none; nothing until the defaults can be told.
    var all: [LibraryShortcut] {
        if let stored { return stored }
        return meetingAppsLoaded ? LibraryShortcut.defaults(meetingApps: meetingApps) : []
    }

    /// What this build offers, in order.
    var items: [LibraryShortcut] {
        all.filter { shortcut in shortcut.feature.map(features.isEnabled) ?? true }
    }

    func contains(_ shortcut: LibraryShortcut) -> Bool {
        all.contains { $0.id == shortcut.id }
    }

    func toggle(_ shortcut: LibraryShortcut) {
        contains(shortcut) ? remove(shortcut) : add(shortcut)
    }

    func add(_ shortcut: LibraryShortcut) {
        guard !contains(shortcut) else { return }
        save(all + [shortcut])
    }

    /// Whether no place on this page shows the buttons, so the Library menu can offer to bring them back.
    func showsNowhere(sidebarVisible: Bool) -> Bool {
        !items.isEmpty && !showsOnLibraryPage(sidebarVisible: sidebarVisible) && !(showsInSidebar && sidebarVisible)
    }

    func remove(_ shortcut: LibraryShortcut) {
        save(all.filter { $0.id != shortcut.id })
    }

    func canMove(_ shortcut: LibraryShortcut, by step: Int) -> Bool {
        let shown = items
        guard let index = shown.firstIndex(where: { $0.id == shortcut.id }) else { return false }
        return shown.indices.contains(index + step)
    }

    /// Moves within what this build shows, so a hidden gated shortcut never swallows a step.
    func move(_ shortcut: LibraryShortcut, by step: Int) {
        guard canMove(shortcut, by: step) else { return }
        var shown = items
        guard let index = shown.firstIndex(where: { $0.id == shortcut.id }) else { return }
        shown.swapAt(index, index + step)
        let hidden = all.filter { item in !shown.contains { $0.id == item.id } }
        save(shown + hidden)
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var shown = items
        shown.move(fromOffsets: source, toOffset: destination)
        let hidden = all.filter { item in !shown.contains { $0.id == item.id } }
        save(shown + hidden)
    }

    func replace(with list: [LibraryShortcut]) {
        save(list)
    }

    private func save(_ list: [LibraryShortcut]) {
        stored = list
        for shortcut in list {
            if let bundleID = shortcut.bundleID, appNames[bundleID] == nil, let name = shortcut.appName { appNames[bundleID] = name }
        }
        if let text = LibraryShortcut.encode(list) { defaults.set(text, for: .libraryShortcuts) }
    }

    // MARK: - Where they show

    func setInSidebar(_ shown: Bool) {
        guard shown != inSidebar else { return }
        inSidebar = shown
        defaults.set(shown, for: .shortcutsInSidebar)
    }

    func setLibraryPage(_ placement: LibraryPageShortcuts) {
        guard placement != libraryPage else { return }
        libraryPage = placement
        defaults.set(placement.rawValue, for: .shortcutsOnLibraryPage)
    }

    func setCollapsed(_ collapsed: Bool) {
        collapsedChoice = collapsed
        defaults.set(collapsed, for: .shortcutsSidebarCollapsed)
    }

    var showsInSidebar: Bool { inSidebar && !items.isEmpty }

    func showsOnLibraryPage(sidebarVisible: Bool) -> Bool {
        !items.isEmpty && Self.showsLibraryRow(inSidebar: inSidebar, sidebarVisible: sidebarVisible, placement: libraryPage)
    }

    nonisolated static func showsLibraryRow(inSidebar: Bool, sidebarVisible: Bool, placement: LibraryPageShortcuts) -> Bool {
        switch placement {
        case .never: false
        case .always: true
        case .whenSidebarHidden: !(inSidebar && sidebarVisible)
        }
    }

    /// Short windows start with the section closed until the user opens it.
    nonisolated static func isCollapsed(choice: Bool?, windowIsShort: Bool) -> Bool {
        choice ?? windowIsShort
    }
}

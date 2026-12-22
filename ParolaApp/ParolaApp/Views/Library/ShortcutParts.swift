import AppKit
import SwiftUI
import ParolaCore

/// Where a shortcut list is drawn; Hide Shortcuts hides the place it was chosen in.
enum ShortcutPlace {
    case sidebar, libraryPage

    var axPrefix: String {
        switch self {
        case .sidebar: "Sidebar"
        case .libraryPage: "Library"
        }
    }
}

extension LibraryShortcut {
    /// The installed app's own name when it has one, so a renamed app reads right.
    @MainActor
    func displayName(in model: AppModel) -> String? {
        guard kind == .recordApp, let bundleID else { return nil }
        return model.installedAppName(bundleID)
    }
}

/// The app's own icon for Record <app>, else the shortcut's glyph.
struct ShortcutGlyph: View {
    let shortcut: LibraryShortcut
    let side: CGFloat
    var chip = false
    /// The symbol's point size where it should not follow `side`: an app icon fills the frame, a symbol sits smaller inside it.
    var symbolSize: CGFloat?

    @Environment(\.sourceAppIcons) private var injectedIcons
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if shortcut.kind == .recordApp, let icon = (injectedIcons ?? SourceAppIconCache.shared).icon(for: shortcut.bundleID) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: side, height: side)
                .overlay(alignment: .topTrailing) { recordingDot }
                .accessibilityHidden(true)
        } else if chip {
            Image(systemName: shortcut.systemImage)
                .font(.system(size: side * 0.58, weight: .semibold))
                .foregroundStyle(DS.Color.onAccent)
                .frame(width: side, height: side)
                .background(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous).fill(DS.Color.accentFill))
                .overlay(alignment: .topTrailing) { recordingDot }
                .accessibilityHidden(true)
        } else {
            Image(systemName: shortcut.systemImage)
                .font(.system(size: symbolSize ?? side * 0.72, weight: .medium))
                .foregroundStyle(DS.Color.accentInk)
                .frame(width: side, height: side)
                .overlay(alignment: .topTrailing) { recordingDot }
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var recordingDot: some View {
        if shortcut.startsRecording {
            Circle()
                .fill(DS.Color.danger)
                .frame(width: 7, height: 7)
                .overlay(Circle().strokeBorder(scheme == .dark ? Color.black.opacity(0.5) : .white, lineWidth: 1))
                .offset(x: 2, y: -2)
        }
    }
}

/// The right-click menu of a shortcut, in the row and in the sidebar.
struct ShortcutContextMenu: View {
    let shortcut: LibraryShortcut
    let place: ShortcutPlace
    @Environment(AppModel.self) private var model

    var body: some View {
        MenuActionGroups(groups: Self.groups(shortcut: shortcut, place: place, model: model))
    }

    static func groups(shortcut: LibraryShortcut, place: ShortcutPlace, model: AppModel) -> [[MenuActionItem]] {
        let store = model.shortcuts
        return [
            [
                MenuActionItem(id: "left", title: Text("Move Left"), isEnabled: { store.canMove(shortcut, by: -1) }) {
                    store.move(shortcut, by: -1)
                },
                MenuActionItem(id: "right", title: Text("Move Right"), isEnabled: { store.canMove(shortcut, by: 1) }) {
                    store.move(shortcut, by: 1)
                },
                MenuActionItem(id: "remove", title: Text("Remove"), perform: { store.remove(shortcut) }),
            ],
            [
                MenuActionItem(id: "hide", title: Text("Hide Shortcuts"), perform: { ShortcutHiding.hide(place, in: store) }),
                MenuActionItem(id: "edit", title: Text("Edit Shortcuts…"), perform: { model.openSettings(route: .shortcuts) }),
            ],
        ]
    }
}

enum ShortcutHiding {
    @MainActor
    static func hide(_ place: ShortcutPlace, in store: ShortcutStore) {
        switch place {
        case .sidebar: store.setInSidebar(false)
        case .libraryPage: store.setLibraryPage(.never)
        }
    }
}

extension View {
    /// Name, help as the hint, and the right-click menu's items as actions.
    func shortcutAccessibility(
        _ shortcut: LibraryShortcut, title: String, help: String, place: ShortcutPlace, model: AppModel
    ) -> some View {
        accessibilityLabel(Text(verbatim: title))
            .accessibilityHint(Text(verbatim: help))
            .menuAccessibility(ShortcutContextMenu.groups(shortcut: shortcut, place: place, model: model))
    }
}

/// The add menu's items: a checkmark for each shortcut already offered, and Record an App.
struct ShortcutAddMenuItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.shortcuts
        ForEach(addableKinds, id: \.self) { kind in
            let shortcut = LibraryShortcut.of(kind)
            toggleItem(shortcut, title: shortcut.title(), store: store)
        }
        Menu("Record an App") {
            let lists = Self.recordAppLists(playing: model.captionApps.apps, meeting: store.meetingApps, store: store) {
                model.captionApps.name(forBundleID: $0)
            }
            if !lists.playing.isEmpty {
                Section("Playing Now") {
                    ForEach(lists.playing) { app in
                        toggleItem(.app(bundleID: app.bundleID, name: app.name), title: app.name, store: store)
                    }
                }
            }
            if !lists.meeting.isEmpty {
                Section("Meeting Apps") {
                    ForEach(lists.meeting) { app in
                        toggleItem(app, title: app.appName ?? app.bundleID ?? "", store: store)
                    }
                }
            }
            Divider()
            Button("Choose Another App…") { Task { await model.chooseAnotherApp() } }
            if !lists.hideable.isEmpty {
                Menu("Hide Apps") {
                    ForEach(lists.hideable, id: \.bundleID) { app in
                        Toggle(isOn: Binding(
                            get: { store.isHidden(app.bundleID) },
                            set: { store.setHidden($0, bundleID: app.bundleID) }
                        )) {
                            Text(verbatim: app.name)
                        }
                    }
                    if !store.hiddenApps.isEmpty {
                        Divider()
                        Button("Show All") { store.showAllHiddenApps() }
                    }
                }
                .axLeaf("Shortcuts.Menu.HideApps")
            }
        }
        .disabled(!model.features.isEnabled(.meetings))
        .axLeaf("Shortcuts.Menu.RecordApp")
    }

    struct HideableApp: Equatable {
        let bundleID: String
        let name: String
    }

    /// The submenu's lists without the apps the user hid, and every app Hide Apps offers: the ones listed, then the hidden ones.
    static func recordAppLists(
        playing: [CaptionAppList.App], meeting: [LibraryShortcut], store: ShortcutStore, name: (String) -> String
    ) -> (playing: [CaptionAppList.App], meeting: [LibraryShortcut], hideable: [HideableApp]) {
        let otherMeetingApps = meeting.filter { app in !playing.contains { $0.bundleID == app.bundleID } }
        var offered = playing.map { HideableApp(bundleID: $0.bundleID, name: $0.name) }
        offered += otherMeetingApps.compactMap { app in
            app.bundleID.map { HideableApp(bundleID: $0, name: app.appName ?? $0) }
        }
        offered += store.hiddenApps.filter { id in !offered.contains { $0.bundleID == id } }.map { HideableApp(bundleID: $0, name: name($0)) }
        return (
            playing.filter { !store.isHidden($0.bundleID) },
            otherMeetingApps.filter { !store.isHidden($0.bundleID ?? "") },
            offered
        )
    }

    private var addableKinds: [LibraryShortcut.Kind] {
        LibraryShortcut.Kind.allCases.filter { kind in
            kind != .recordApp && (LibraryShortcut.of(kind).feature.map(model.features.isEnabled) ?? true)
        }
    }

    private func toggleItem(_ shortcut: LibraryShortcut, title: String, store: ShortcutStore) -> some View {
        Toggle(isOn: Binding(get: { store.contains(shortcut) }, set: { _ in store.toggle(shortcut) })) {
            Text(verbatim: title)
        }
        .axLeaf("Shortcuts.MenuItem.\(shortcut.id)")
    }
}

/// The + that ends the row, the header of the sidebar section, and the Settings list.
struct ShortcutAddMenu<Label: View>: View {
    @ViewBuilder let label: Label
    var axID = "Shortcuts.Add"
    var reach = CGSize.zero

    var body: some View {
        Menu {
            ShortcutAddMenuItems()
        } label: {
            label
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(QuietButtonStyle(reach: reach))
        .fixedSize()
        .help("Add Shortcut")
        // Hosted in a Settings pane, the Menu's own AXMenuButton comes out unnamed; the stand-in carries the title.
        .accessibilityRepresentation { Menu("Add Shortcut") { ShortcutAddMenuItems() } }
        .axLeaf(axID)
    }
}

import Foundation

/// Whether the transcript inspector shows: a comfortable pane follows the preference, a narrow one hides it until asked.
enum InspectorVisibility {
    static let preferenceKey = "inspectorVisible"
    static let forcedAtNarrowWidthKey = "inspectorForcedAtNarrowWidth"
    static let detailsExpandedKey = SettingKey.inspectorDetailsExpanded.rawValue
    static let insightsExpandedKey = SettingKey.inspectorInsightsExpanded.rawValue

    static func isVisible(preference: Bool, forcedAtNarrowWidth: Bool, isNarrow: Bool) -> Bool {
        isNarrow ? forcedAtNarrowWidth : preference
    }

    /// While the window is dragged to size a narrow pane stays narrow, so the column comes back once the drag ends and not mid-drag.
    static func isNarrow(paneWidth: CGFloat, wasNarrow: Bool, resizing: Bool) -> Bool {
        paneWidth < MainWindowLayout.inspectorCollapseWidth || (wasNarrow && resizing)
    }

    static func toggle(in defaults: UserDefaults, isNarrow: Bool) {
        let showing = isVisible(
            preference: preference(in: defaults),
            forcedAtNarrowWidth: defaults.bool(forKey: forcedAtNarrowWidthKey),
            isNarrow: isNarrow
        )
        defaults.set(!showing, forKey: isNarrow ? forcedAtNarrowWidthKey : preferenceKey)
    }

    static func commandTitle(showing: Bool) -> String {
        showing ? String(localized: "Hide Inspector") : String(localized: "Show Inspector")
    }

    /// For actions whose result only lands in the inspector, so running one from elsewhere shows it.
    static func show(in defaults: UserDefaults, isNarrow: Bool) {
        defaults.set(true, forKey: isNarrow ? forcedAtNarrowWidthKey : preferenceKey)
    }

    /// An unset key means visible, matching the pane's `@AppStorage` default.
    static func preference(in defaults: UserDefaults) -> Bool {
        (defaults.object(forKey: preferenceKey) as? Bool) ?? true
    }
}

/// The inspector sections a command can scroll to.
enum InspectorAnchor: Hashable {
    case chapters
    case actionItems
    case people
}

extension AppModel {
    /// Shows the inspector and scrolls it to `section`: Show Chapters, and the runs whose results land there.
    func revealInInspector(_ section: InspectorAnchor) {
        InspectorVisibility.show(in: DefaultsStore.current, isNarrow: transcriptPaneIsNarrow)
        inspectorReveal = section
    }
}

/// Whether the Queue's export pane shows; it starts hidden. No dot in the key: `@AppStorage` observes through KVO, which reads a dot as a key path.
enum QueueInspectorVisibility {
    static let preferenceKey = "queueInspectorVisible"

    static func isShown(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: preferenceKey)
    }

    static func toggle(in defaults: UserDefaults) {
        defaults.set(!isShown(in: defaults), forKey: preferenceKey)
    }

    static func show(in defaults: UserDefaults) {
        defaults.set(true, forKey: preferenceKey)
    }
}

extension AppModel {
    /// Whether a frame in the main window's coordinates is a page as the window shows it. While an inspector column slides in or out, the pages
    /// beside it are laid out up to its width past the window's edge, and that width would read as a wide window.
    /// Before each new size macOS 27.0 lays them out at their narrowest, a few points high, which would fold the inspector and the toolbar's items away and back.
    func fitsMainWindow(_ frame: CGRect) -> Bool {
        guard let content = mainWindow?.contentView else { return true }
        return frame.maxX <= content.bounds.width + 0.5 && frame.height >= content.bounds.height / 2
    }

    var infoColumnShown: Bool {
        route == .transcript && transcriptToolbarShows && transcriptInspectorShown
    }
}

extension AppModel {
    var routeColumnShown: Bool {
        switch route {
        case .transcript: infoColumnShown
        case .batch, .queue: queueInspectorShown
        default: false
        }
    }
}

/// A page's inspector as the toolbar sees it: whether it shows, and how to flip it.
struct RouteInspector {
    let isShown: Bool
    let toggle: () -> Void
}

extension AppModel {
    /// The toolbar draws its inspector toggle whenever this is non-nil; each page with an inspector adds its case.
    var routeInspector: RouteInspector? {
        switch route {
        case .transcript:
            guard transcriptToolbarShows else { return nil }
            let defaults = defaults
            let isNarrow = transcriptPaneIsNarrow
            return RouteInspector(
                isShown: InspectorVisibility.isVisible(
                    preference: InspectorVisibility.preference(in: defaults),
                    forcedAtNarrowWidth: defaults.bool(forKey: InspectorVisibility.forcedAtNarrowWidthKey),
                    isNarrow: isNarrow
                ),
                toggle: { InspectorVisibility.toggle(in: defaults, isNarrow: isNarrow) }
            )
        case .batch, .queue:
            let defaults = defaults
            return RouteInspector(
                isShown: QueueInspectorVisibility.isShown(in: defaults),
                toggle: { QueueInspectorVisibility.toggle(in: defaults) }
            )
        case .statistics, .recentlyDeleted, .recording:
            return nil
        }
    }
}

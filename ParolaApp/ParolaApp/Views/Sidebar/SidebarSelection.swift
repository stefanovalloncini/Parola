import Foundation
import ParolaCore

enum SidebarItem: Hashable {
    case recording
    case library
    case category(EntryCategory)
    case person(UUID)
    case folder(UUID)
    /// A label by its normalized name.
    case label(String)
    case activity
    case statistics
    case recentlyDeleted
}

/// Which row the sidebar lights, derived from the page on screen rather than stored beside it.
enum SidebarSelection {
    struct Page: Equatable {
        var route: AppModel.Route
        var listShowing: Bool
        var searching: Bool
        var libraryFilter: EntryCategory?
        var folderFilter: UUID?
        var personFilter: UUID?
        var labelKey: String? = nil
    }

    static func current(
        _ page: Page, sidebarPeople: [UUID], folders: LibraryFolderTree = .empty, labels: [String] = [],
        showsActivity: Bool, showsRecording: Bool
    ) -> SidebarItem? {
        switch destination(of: page) {
        case .person(let id)? where !sidebarPeople.contains(id): return nil
        case .folder(let id)? where !folders.contains(id): return nil
        case .label(let key)? where !labels.contains(key): return .library
        case .activity? where !showsActivity: return nil
        case .recording? where !showsRecording: return nil
        case let item: return item
        }
    }

    /// The place on screen, row or no row; none over a transcript, a progress pane or results, as a native list ignores a click on its lit row.
    static func destination(of page: Page) -> SidebarItem? {
        if page.route == .transcript, !page.listShowing || page.searching { return nil }
        return place(of: page)
    }

    /// Where the user is, whatever covers the list.
    static func place(of page: Page) -> SidebarItem? {
        switch page.route {
        case .recentlyDeleted: return .recentlyDeleted
        case .queue: return .activity
        case .recording: return .recording
        case .statistics: return .statistics
        case .batch: return nil
        case .transcript: return listPlace(of: page)
        }
    }

    /// The list the filters name, which is what the Library page shows once the user is back on it.
    static func listPlace(of page: Page) -> SidebarItem {
        // A person or a label picked in the header narrows the category or folder; their own rows mean the whole library.
        if let category = page.libraryFilter { return .category(category) }
        if let folder = page.folderFilter { return .folder(folder) }
        if let person = page.personFilter { return .person(person) }
        if let label = page.labelKey { return .label(label) }
        return .library
    }
}

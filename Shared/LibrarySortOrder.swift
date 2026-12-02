import Foundation

enum LibrarySortOrder: String, CaseIterable, Identifiable {
    case newest
    case oldest
    case titleAZ
    case titleZA
    case longest
    case shortest
    case lastOpened
    case lastEdited

    var id: String { rawValue }

    var label: String {
        switch self {
        case .newest: return "Newest First"
        case .oldest: return "Oldest First"
        case .titleAZ: return "Title A→Z"
        case .titleZA: return "Title Z→A"
        case .longest: return "Longest First"
        case .shortest: return "Shortest First"
        case .lastOpened: return "Last Opened"
        case .lastEdited: return "Last Edited"
        }
    }
}

extension LibrarySortOrder {
    /// Date headers only make sense while the rows run in the order their dates do.
    var isChronological: Bool {
        self == .newest || self == .oldest
    }
}

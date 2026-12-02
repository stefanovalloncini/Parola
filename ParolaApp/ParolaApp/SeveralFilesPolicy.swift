import Foundation

/// What several files opened at once from Finder, the Dock or File ▸ Open do; a drop on the window chooses by its cards instead.
enum SeveralFilesPolicy: String, CaseIterable, Identifiable {
    case alwaysAsk
    case addToQueue
    case transcribeNow

    var id: String { rawValue }

    /// The drop card it answers for; nil asks each time.
    var half: AppModel.DropHalf? {
        switch self {
        case .alwaysAsk: nil
        case .addToQueue: .queue
        case .transcribeNow: .now
        }
    }

    var label: String {
        switch self {
        case .alwaysAsk: String(localized: "Ask me")
        case .addToQueue: String(localized: "Add them to the queue")
        case .transcribeNow: String(localized: "Transcribe the first now")
        }
    }
}

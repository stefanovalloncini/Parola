import Foundation

enum TextInsertionError: LocalizedError {
    case accessibilityDenied
    case targetChanged

    var errorDescription: String? {
        switch self {
        case .accessibilityDenied:
            return String(localized: "Couldn't insert — the text is on the clipboard, press ⌘V.")
        case .targetChanged:
            return String(localized: "Copied: you switched apps")
        }
    }

    /// True for the messages of the two cases that leave the text on the clipboard, which the HUD shows as news, not a failure.
    static func leavesTextOnClipboard(_ message: String) -> Bool {
        [TextInsertionError.accessibilityDenied, .targetChanged].contains { $0.errorDescription == message }
    }
}

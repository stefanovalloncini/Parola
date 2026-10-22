import AppKit
import Foundation

/// Marks the key events Parola posts when it inserts text, so a lone-key monitor doesn't read them as the user typing.
enum SyntheticKeyEvent {
    static let tag: Int64 = 0x5041_524F_4C41

    static func mark(_ event: CGEvent?) {
        event?.setIntegerValueField(.eventSourceUserData, value: tag)
    }

    static func isOwn(_ event: CGEvent?) -> Bool {
        event?.getIntegerValueField(.eventSourceUserData) == tag
    }
}

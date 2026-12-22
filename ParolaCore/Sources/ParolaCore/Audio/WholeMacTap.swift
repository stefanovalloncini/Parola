import Foundation

/// Whether a recording of the whole Mac runs on a Core Audio tap, which needs only System Audio Recording, rather than on
/// screen capture. A stored default with no row in Settings, off unless set.
public enum WholeMacTap {
    public static let enabledKey = "wholeMacTapEnabled"

    public static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: enabledKey)
    }
}

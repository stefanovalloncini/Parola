import Foundation

/// A microphone in the person's order of preference, kept by UID with the name it last had, so one that is not connected can still be listed.
public struct PreferredMicrophone: Codable, Sendable, Hashable, Identifiable {
    public let uid: String
    public var name: String

    public var id: String { uid }

    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

/// Which microphone a take records from: the first in the person's order that is connected, else the system default.
public enum MicrophoneOrder {
    /// The UID of the first microphone in `order` that `connected` lists, or nil for the system default.
    public static func choice(order: [String], connected: [AudioInputDevice]) -> String? {
        let present = Set(connected.map(\.uid))
        return order.first { present.contains($0) }
    }

    /// The input a take records from: the choice, else the device marked default; nil when there is no input at all.
    public static func device(order: [String], connected: [AudioInputDevice]) -> AudioInputDevice? {
        let uid = choice(order: order, connected: connected)
        return connected.first { $0.uid == uid } ?? connected.first(where: \.isDefault)
    }
}

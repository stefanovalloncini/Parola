import Foundation
import ParolaCore

public struct DictationModePreset: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var name: String
    public var promptID: UUID?
    public var languageOverride: String?
    public var isBuiltIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        promptID: UUID? = nil,
        languageOverride: String? = nil,
        isBuiltIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.promptID = promptID
        self.languageOverride = languageOverride
        self.isBuiltIn = isBuiltIn
    }
}

public extension DictationModePreset {
    /// The style with no clean-up. Its id, stored as an app's prompt, keeps that app on Voice whatever the default style is.
    static var voice: DictationModePreset { builtIns[0] }

    static var voiceID: String { voice.id.uuidString }

    /// Stored where a style's id is, for a style picked by the app a take goes into.
    static let fitsAppID = "00000000-0000-0000-0000-0000000000A6"

    /// The style a take into this app or page runs: `id` itself, or the one Fits the app stands for there, Voice when Parola doesn't know the app.
    static func styleID(_ id: String, bundleID: String?, url: URL?) -> String {
        guard id == fitsAppID else { return id }
        return DictationAppKind(bundleID: bundleID, url: url)?.style.promptID?.uuidString ?? voiceID
    }

    static let builtIns: [DictationModePreset] = [
        DictationModePreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!,
            name: "Voice",
            promptID: nil,
            isBuiltIn: true
        ),
        DictationModePreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!,
            name: "Message",
            promptID: Prompt.builtIns.first { $0.name == "Casual" }?.id,
            isBuiltIn: true
        ),
        DictationModePreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A3")!,
            name: "Email",
            promptID: Prompt.builtIns.first { $0.name == "Professional tone" }?.id,
            isBuiltIn: true
        ),
        DictationModePreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A4")!,
            name: "Note",
            promptID: Prompt.builtIns.first { $0.name == "Note" }?.id,
            isBuiltIn: true
        ),
        DictationModePreset(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A5")!,
            name: "Code",
            promptID: Prompt.builtIns.first { $0.name == "Code comment" }?.id,
            isBuiltIn: true
        ),
    ]
}

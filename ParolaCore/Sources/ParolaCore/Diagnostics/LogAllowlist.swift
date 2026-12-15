import Foundation

enum LogAllowlist {
    static let unrecognized = "unrecognized"

    private static let knownEngineIDs: Set<String> = [
        EngineID.whisperKit.rawValue, EngineID.parakeet.rawValue, EngineID.appleSpeech.rawValue, EngineID.cohere.rawValue,
        EngineID.cloud.rawValue,
    ]

    private static let knownProviderIDs: Set<String> = Set(
        (CloudLLMProviderID.allKnown + [.custom]).map(\.rawValue)
    )

    static func modelID(_ id: String) -> String {
        // An added model is named after the person's own folder, so only shipped ids reach the log.
        ModelCatalog.shippedVariant(id: id) != nil ? id : unrecognized
    }

    static func engineID(_ id: String) -> String {
        knownEngineIDs.contains(id) ? id : unrecognized
    }

    static func providerID(_ id: String) -> String {
        knownProviderIDs.contains(id) ? id : unrecognized
    }

    static func languageCode(_ code: String) -> String {
        guard code.count <= 35 else { return unrecognized }
        let pattern = #"^[a-z]{2,3}(-[a-zA-Z0-9]{2,8})*$"#
        return code.range(of: pattern, options: .regularExpression) != nil ? code : unrecognized
    }
}

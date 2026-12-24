import Foundation
import ParolaCore

/// Where a setting sends transcripts or audio off this Mac.
struct OutsidePlace: Hashable {
    /// What a question calls it: a host, or a service's name.
    let name: String
    /// Rows with the same address reach the same place.
    let address: String
}

extension AnyDestination {
    /// Nil for a destination that stays on this Mac, or whose address names no host.
    var outsidePlace: OutsidePlace? {
        switch self {
        case .webhook(let hook): Self.place(at: hook.urlText)
        case .obsidianREST(let vault): Self.place(at: vault.baseURLText)
        case .notion: OutsidePlace(name: DestinationKind.notion.displayName, address: DestinationKind.notion.rawValue)
        case .obsidianFolder, .bear, .appleNotes, .mock, .unsupported: nil
        }
    }

    private static func place(at text: String) -> OutsidePlace? {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URL(string: address)?.host, !host.isEmpty, !NetworkHostPolicy.isThisMac(host: host) else { return nil }
        return OutsidePlace(name: host, address: address)
    }
}

extension LanguageModelProviderChoice {
    /// Nil for a model that answers on this Mac.
    var outsidePlace: OutsidePlace? {
        guard isRemote else { return nil }
        switch self {
        case .cloud(let provider, _):
            return OutsidePlace(name: CloudLLMProviderInfo.info(for: provider)?.displayName ?? provider.rawValue, address: provider.rawValue)
        case .ollama(let address, _), .custom(let address, _):
            return OutsidePlace(name: address.host() ?? address.absoluteString, address: address.absoluteString)
        case .onDevice, .localModel:
            return nil
        }
    }
}

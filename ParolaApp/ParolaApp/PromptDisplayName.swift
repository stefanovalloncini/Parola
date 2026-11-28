import Foundation
import ParolaCore

extension Prompt {
    private static let builtInNamesByID: [UUID: String] = Dictionary(
        uniqueKeysWithValues: builtIns.map { ($0.id, $0.name) }
    )

    /// The name as the interface language reads it. Only the built-ins are translated; a prompt you wrote keeps the name you gave it.
    func displayName(bundle: Bundle = .main) -> String {
        guard let english = Self.builtInNamesByID[id] else { return name }
        return bundle.localizedString(forKey: english, value: english, table: nil)
    }
}

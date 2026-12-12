import Foundation

extension UserDefaults {
    private static let jsonDecoder = JSONDecoder()
    private static let jsonEncoder = JSONEncoder()

    /// The value stored as JSON under `key`, or nil when nothing is stored or it doesn't decode as `T`.
    public func readJSON<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = data(forKey: key) else { return nil }
        return try? Self.jsonDecoder.decode(T.self, from: data)
    }

    /// Stores `value` as JSON under `key`; a value that doesn't encode leaves the key as it was.
    public func writeJSON<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? Self.jsonEncoder.encode(value) {
            set(data, forKey: key)
        }
    }
}

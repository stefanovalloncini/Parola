import Foundation

/// What a defaults key holds for a value stored as JSON: nothing, the value, or bytes that don't decode as the asked type.
public enum StoredJSON<Value> {
    case absent
    case value(Value)
    case unreadable

    /// What a loader assigns: the stored value, `fallback` when nothing is stored, and nil when the stored bytes
    /// can't be read, so the loader leaves its list and those bytes as they are.
    public func loaded(ifAbsent fallback: @autoclosure () -> Value) -> Value? {
        switch self {
        case .absent: fallback()
        case .value(let value): value
        case .unreadable: nil
        }
    }
}

extension StoredJSON: Sendable where Value: Sendable {}
extension StoredJSON: Equatable where Value: Equatable {}

extension UserDefaults {
    private static let jsonDecoder = JSONDecoder()
    private static let jsonEncoder = JSONEncoder()

    /// Where ``writeJSON(_:forKey:)`` keeps the bytes of `key` it could not read before it replaced them.
    public static func unreadableKey(for key: String) -> String {
        key + ".unreadable"
    }

    /// What `key` holds, read as JSON of type `T`. Anything that isn't bytes decoding as `T` is unreadable and is logged by key, never by content.
    public func storedJSON<T: Decodable>(_ type: T.Type, forKey key: String) -> StoredJSON<T> {
        guard let stored = object(forKey: key) else { return .absent }
        guard let data = stored as? Data, let value = try? Self.jsonDecoder.decode(T.self, from: data) else {
            ParolaLog.error(.settings, "\(DefaultsKeyName(key)) does not decode and is left as it is")
            return .unreadable
        }
        return .value(value)
    }

    /// The value stored as JSON under `key`, or nil when nothing is stored or it doesn't decode as `T`.
    public func readJSON<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard case .value(let value) = storedJSON(type, forKey: key) else { return nil }
        return value
    }

    /// Stores `value` as JSON under `key`. Whatever is already there that doesn't decode as `T` is first copied to
    /// ``unreadableKey(for:)``, where an earlier copy is never replaced. A value that doesn't encode changes nothing.
    public func writeJSON<T: Codable>(_ value: T, forKey key: String) {
        guard let data = try? Self.jsonEncoder.encode(value) else { return }
        if let old = object(forKey: key), (old as? Data) != data, !Self.decodes(old, as: T.self) {
            setAside(old, forKey: key)
        }
        set(data, forKey: key)
    }

    private static func decodes<T: Decodable>(_ stored: Any, as type: T.Type) -> Bool {
        guard let data = stored as? Data else { return false }
        return (try? jsonDecoder.decode(type, from: data)) != nil
    }

    private func setAside(_ old: Any, forKey key: String) {
        let aside = Self.unreadableKey(for: key)
        guard object(forKey: aside) == nil else {
            ParolaLog.error(.settings, "\(DefaultsKeyName(key)) did not decode and was replaced; an earlier copy stays set aside")
            return
        }
        set(old, forKey: aside)
        ParolaLog.error(.settings, "\(DefaultsKeyName(key)) did not decode and was set aside before it was replaced")
    }
}

/// Defaults keys are the app's own constants, never text a person typed.
private struct DefaultsKeyName: LogSafe {
    let logToken: String

    init(_ key: String) {
        logToken = key
    }
}

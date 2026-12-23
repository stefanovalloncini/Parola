import Foundation

struct AutomationArgs: Sendable {
    let values: [String: AutomationValue]

    init(_ values: [String: AutomationValue] = [:]) {
        self.values = values
    }

    init(jsonObject: [String: Any]) {
        var out: [String: AutomationValue] = [:]
        out.reserveCapacity(jsonObject.count)
        for (k, v) in jsonObject { out[k] = AutomationValue(v) }
        self.values = out
    }

    subscript(_ key: String) -> AutomationValue? { values[key] }

    func contains(_ key: String) -> Bool { values[key] != nil }

    func string(_ key: String) throws -> String {
        guard let v = values[key] else {
            throw AutomationError.invalidArgs(field: key, reason: "missing required string")
        }
        if case .string(let s) = v, !s.isEmpty { return s }
        if case .string = v {
            throw AutomationError.invalidArgs(field: key, reason: "must not be empty")
        }
        throw AutomationError.invalidArgs(field: key, reason: "must be a string")
    }

    /// Text that has to fit on one line of at most `limit` characters, without the space around it.
    func line(_ key: String, limit: Int) throws -> String {
        try Self.line(try string(key), in: key, limit: limit)
    }

    static func line(_ text: String, in key: String, limit: Int) throws -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AutomationError.invalidArgs(field: key, reason: "must not be blank") }
        guard !text.contains(where: \.isNewline) else { throw AutomationError.invalidArgs(field: key, reason: "must be one line") }
        guard text.count <= limit else { throw AutomationError.invalidArgs(field: key, reason: "must be \(limit) characters or fewer") }
        try refuseControlCharacters(in: text, key: key)
        return text
    }

    static func refuseControlCharacters(in text: String, key: String, except allowed: Set<Unicode.Scalar> = []) throws {
        guard !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && !allowed.contains($0) }) else {
            throw AutomationError.invalidArgs(field: key, reason: "must not hold control characters")
        }
    }

    func optionalString(_ key: String) throws -> String? {
        guard let v = values[key] else { return nil }
        switch v {
        case .null: return nil
        case .string(let s): return s.isEmpty ? nil : s
        default:
            throw AutomationError.invalidArgs(field: key, reason: "must be a string")
        }
    }

    func int(_ key: String) throws -> Int {
        guard let v = values[key] else {
            throw AutomationError.invalidArgs(field: key, reason: "missing required integer")
        }
        switch v {
        case .int(let i): return i
        case .double(let d) where d.rounded() == d: return Int(d)
        default:
            throw AutomationError.invalidArgs(field: key, reason: "must be an integer")
        }
    }

    func optionalInt(_ key: String) throws -> Int? {
        guard let v = values[key] else { return nil }
        switch v {
        case .null: return nil
        case .int(let i): return i
        case .double(let d) where d.rounded() == d: return Int(d)
        default:
            throw AutomationError.invalidArgs(field: key, reason: "must be an integer")
        }
    }

    func double(_ key: String) throws -> Double {
        guard let v = values[key] else {
            throw AutomationError.invalidArgs(field: key, reason: "missing required number")
        }
        switch v {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default:
            throw AutomationError.invalidArgs(field: key, reason: "must be a number")
        }
    }

    func optionalDouble(_ key: String) throws -> Double? {
        guard let v = values[key] else { return nil }
        switch v {
        case .null: return nil
        case .double(let d): return d
        case .int(let i): return Double(i)
        default:
            throw AutomationError.invalidArgs(field: key, reason: "must be a number")
        }
    }

    func bool(_ key: String) throws -> Bool {
        guard let v = values[key] else {
            throw AutomationError.invalidArgs(field: key, reason: "missing required boolean")
        }
        if case .bool(let b) = v { return b }
        throw AutomationError.invalidArgs(field: key, reason: "must be a boolean")
    }

    func optionalBool(_ key: String) throws -> Bool? {
        guard let v = values[key] else { return nil }
        switch v {
        case .null: return nil
        case .bool(let b): return b
        default:
            throw AutomationError.invalidArgs(field: key, reason: "must be a boolean")
        }
    }

    func optionalStringArray(_ key: String) throws -> [String]? {
        guard let v = values[key] else { return nil }
        if case .null = v { return nil }
        return try stringArray(key)
    }

    func stringArray(_ key: String) throws -> [String] {
        guard let v = values[key] else {
            throw AutomationError.invalidArgs(field: key, reason: "missing required string array")
        }
        guard case .array(let items) = v else {
            throw AutomationError.invalidArgs(field: key, reason: "must be an array of strings")
        }
        var out: [String] = []
        out.reserveCapacity(items.count)
        for item in items {
            guard case .string(let s) = item else {
                throw AutomationError.invalidArgs(field: key, reason: "every element must be a string")
            }
            out.append(s)
        }
        return out
    }

    func object(_ key: String) throws -> [String: AutomationValue] {
        guard let v = values[key] else {
            throw AutomationError.invalidArgs(field: key, reason: "missing required object")
        }
        guard case .object(let o) = v else {
            throw AutomationError.invalidArgs(field: key, reason: "must be an object")
        }
        return o
    }

    func rawValue(_ key: String) -> AutomationValue? { values[key] }
}

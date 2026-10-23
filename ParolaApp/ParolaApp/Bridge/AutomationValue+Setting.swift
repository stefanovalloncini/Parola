import Foundation

extension AutomationValue {
    func settingBool() throws -> Bool {
        guard case .bool(let flag) = self else { throw Self.refusal("must be a boolean") }
        return flag
    }

    func settingInt() throws -> Int {
        switch self {
        case .int(let number):
            return number
        case .double(let number):
            guard let exact = Int(exactly: number) else { throw Self.refusal("must be an integer") }
            return exact
        default:
            throw Self.refusal("must be an integer")
        }
    }

    func settingInt(oneOf choices: [Int]) throws -> Int {
        let number = try settingInt()
        guard choices.contains(number) else {
            throw Self.refusal("must be one of: \(choices.map(String.init).joined(separator: ", "))")
        }
        return number
    }

    func settingDouble() throws -> Double {
        switch self {
        case .int(let number):
            return Double(number)
        case .double(let number) where number.isFinite:
            return number
        default:
            throw Self.refusal("must be a number")
        }
    }

    func settingString() throws -> String {
        guard case .string(let text) = self else { throw Self.refusal("must be a string") }
        return text
    }

    func settingString(oneOf choices: [String]) throws -> String {
        guard case .string(let text) = self, choices.contains(text) else {
            throw Self.refusal("must be one of: \(choices.joined(separator: ", "))")
        }
        return text
    }

    func settingChoice<Choice: RawRepresentable & CaseIterable>(_ type: Choice.Type) throws -> Choice
    where Choice.RawValue == String {
        guard case .string(let text) = self, let choice = Choice(rawValue: text) else {
            throw Self.refusal("must be one of: \(Choice.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return choice
    }

    private static func refusal(_ reason: String) -> AutomationError {
        .invalidArgs(field: "value", reason: reason)
    }
}

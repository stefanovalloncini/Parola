#if os(macOS)
import Foundation

private enum Byte {
    static let quote = UInt8(ascii: "\"")
    static let backslash = UInt8(ascii: "\\")
    static let slash = UInt8(ascii: "/")
    static let star = UInt8(ascii: "*")
    static let comma = UInt8(ascii: ",")
    static let colon = UInt8(ascii: ":")
    static let openBrace = UInt8(ascii: "{")
    static let closeBrace = UInt8(ascii: "}")
    static let openBracket = UInt8(ascii: "[")
    static let closeBracket = UInt8(ascii: "]")
    static let newline = UInt8(ascii: "\n")
    static let space = UInt8(ascii: " ")
}

/// JSON as programs' settings write it, with comments and trailing commas, and where its members stand in the text.
struct JSONText {
    struct Member {
        var name: String
        var start: Int
        var value: Range<Int>
        /// The comma after the value, a trailing one included.
        var comma: Int?
    }

    struct Object {
        var open: Int
        var close: Int
        var members: [Member] = []

        /// Two members with one name leave it open which of them counts, so neither is touched.
        func member(_ name: String) throws -> Member? {
            let named = members.filter { $0.name == name }
            guard named.count < 2 else { throw ProgramConnectionFailure.unreadable }
            return named.first
        }
    }

    let bytes: [UInt8]
    /// The bytes with comments and trailing commas blanked out, so an offset means the same in both.
    private(set) var plain: [UInt8]
    /// Each from its slashes to its line's end.
    private(set) var lineComments: [Range<Int>] = []
    private var trailingCommas: [Int] = []

    init(_ bytes: [UInt8]) throws {
        self.bytes = bytes
        plain = bytes
        var index = 0
        var openComma: Int?
        var previous = Byte.space
        while index < bytes.count {
            let byte = bytes[index]
            let next = index + 1 < bytes.count ? bytes[index + 1] : 0
            switch byte {
            case Byte.slash where next == Byte.slash:
                let end = bytes[index...].firstIndex(of: Byte.newline) ?? bytes.count
                lineComments.append(index..<end)
                blank(index..<end)
                index = end
                continue
            case Byte.slash where next == Byte.star:
                let end = try Self.endOfBlockComment(bytes, from: index)
                blank(index..<end)
                index = end
                continue
            case Byte.quote:
                index = try Self.endOfString(bytes, from: index)
                openComma = nil
                previous = byte
                continue
            case Byte.comma:
                let follows = ![Byte.comma, Byte.openBrace, Byte.openBracket].contains(previous)
                openComma = follows ? index : nil
                previous = byte
            case Byte.closeBrace, Byte.closeBracket:
                if let openComma {
                    trailingCommas.append(openComma)
                    plain[openComma] = Byte.space
                }
                openComma = nil
                previous = byte
            default:
                if !Self.isSpace(byte) {
                    openComma = nil
                    previous = byte
                }
            }
            index += 1
        }
    }

    static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    /// The members of the object that opens at `open`. Anything out of place is an error, never a guess.
    func object(at open: Int) throws -> Object {
        guard byte(at: open) == Byte.openBrace else { throw ProgramConnectionFailure.unreadable }
        var members: [Member] = []
        var index = skippingSpace(from: open + 1)
        while byte(at: index) != Byte.closeBrace {
            guard byte(at: index) == Byte.quote else { throw ProgramConnectionFailure.unreadable }
            let start = index
            let nameEnd = try Self.endOfString(plain, from: start)
            let colon = skippingSpace(from: nameEnd)
            guard byte(at: colon) == Byte.colon else { throw ProgramConnectionFailure.unreadable }
            let valueStart = skippingSpace(from: colon + 1)
            let valueEnd = try endOfValue(from: valueStart)
            var member = Member(name: try string(in: start..<nameEnd), start: start, value: valueStart..<valueEnd)
            index = skippingSpace(from: valueEnd)
            if byte(at: index) == Byte.comma {
                member.comma = index
                index = skippingSpace(from: index + 1)
            }
            members.append(member)
        }
        if var last = members.popLast() {
            last.comma = trailingCommas.first { $0 >= last.value.upperBound && $0 < index }
            members.append(last)
        }
        return Object(open: open, close: index, members: members)
    }

    private func string(in range: Range<Int>) throws -> String {
        let value = try? JSONSerialization.jsonObject(with: Data(plain[range]), options: .fragmentsAllowed)
        guard let text = value as? String else { throw ProgramConnectionFailure.unreadable }
        return text
    }

    private func endOfValue(from start: Int) throws -> Int {
        var index = start
        switch byte(at: start) {
        case Byte.quote:
            return try Self.endOfString(plain, from: start)
        case Byte.openBrace, Byte.openBracket:
            var depth = 0
            while index < plain.count {
                switch plain[index] {
                case Byte.quote:
                    index = try Self.endOfString(plain, from: index)
                    continue
                case Byte.openBrace, Byte.openBracket:
                    depth += 1
                case Byte.closeBrace, Byte.closeBracket:
                    depth -= 1
                    if depth == 0 { return index + 1 }
                default:
                    break
                }
                index += 1
            }
            throw ProgramConnectionFailure.unreadable
        default:
            let ends = [Byte.comma, Byte.closeBrace, Byte.closeBracket]
            while index < plain.count, !Self.isSpace(plain[index]), !ends.contains(plain[index]) { index += 1 }
            guard index > start else { throw ProgramConnectionFailure.unreadable }
            return index
        }
    }

    private func byte(at index: Int) -> UInt8 {
        index < plain.count ? plain[index] : 0
    }

    private func skippingSpace(from start: Int) -> Int {
        var index = start
        while index < plain.count, Self.isSpace(plain[index]) { index += 1 }
        return index
    }

    private mutating func blank(_ range: Range<Int>) {
        for index in range where !Self.isSpace(plain[index]) { plain[index] = Byte.space }
    }

    private static func endOfString(_ bytes: [UInt8], from start: Int) throws -> Int {
        var index = start + 1
        while index < bytes.count {
            switch bytes[index] {
            case Byte.backslash: index += 2
            case Byte.quote: return index + 1
            default: index += 1
            }
        }
        throw ProgramConnectionFailure.unreadable
    }

    private static func endOfBlockComment(_ bytes: [UInt8], from start: Int) throws -> Int {
        var index = start + 2
        while index + 1 < bytes.count {
            if bytes[index] == Byte.star, bytes[index + 1] == Byte.slash { return index + 2 }
            index += 1
        }
        throw ProgramConnectionFailure.unreadable
    }
}
#endif

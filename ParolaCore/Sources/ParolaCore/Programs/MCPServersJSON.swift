#if os(macOS)
import Foundation

/// The `mcpServers` list in a program's JSON settings, edited as text: an edit touches the bytes of the `parola` entry and
/// the comma it needs, so every comment, other server and space stays as it was.
struct MCPServersJSON {
    static let name = "parola"
    private static let list = "mcpServers"

    private struct Edit {
        var range: Range<Int>
        var text: String
    }

    let entry: MCPServerEntry?
    private let text: JSONText
    private let contents: [String: Any]
    private let root: JSONText.Object
    private let servers: JSONText.Object?
    private let parola: JSONText.Member?

    /// An empty file counts as `{}`.
    init(_ data: Data) throws {
        let data = data.allSatisfy(JSONText.isSpace) ? Data("{}\n".utf8) : data
        // A UTF-16 file of plain letters is also valid UTF-8, with a zero in every pair.
        guard String(data: data, encoding: .utf8) != nil, !data.contains(0) else { throw ProgramConnectionFailure.unreadable }
        text = try JSONText([UInt8](data))
        guard let decoded = try? JSONSerialization.jsonObject(with: Data(text.plain)) as? [String: Any],
              let open = text.plain.firstIndex(of: UInt8(ascii: "{"))
        else { throw ProgramConnectionFailure.unreadable }
        contents = decoded
        root = try text.object(at: open)
        if let listed = try root.member(Self.list) {
            let found = try text.object(at: listed.value.lowerBound)
            servers = found
            parola = try found.member(Self.name)
        } else {
            servers = nil
            parola = nil
        }
        entry = parola == nil ? nil : MCPServerEntry(json: (decoded[Self.list] as? [String: Any])?[Self.name])
    }

    /// The text with a `parola` entry that starts `command`, in the place of one already there or after the last server.
    func connecting(_ command: String) throws -> Data {
        let edits: [Edit]
        let outer = root.members.lazy.compactMap(indent(of:)).first
        let unit = outer.flatMap { $0.isEmpty ? nil : $0 } ?? "  "
        if let parola {
            edits = [Edit(range: parola.value, text: Self.entry(command, newline: newline, indent: indent(of: parola) ?? "", unit: unit))]
        } else if let servers {
            let closing = outer ?? ""
            let inner = servers.members.lazy.compactMap(indent(of:)).first ?? closing + unit
            let value = Self.entry(command, newline: newline, indent: inner, unit: unit)
            edits = adding(Self.name, value, to: servers, indent: inner, closing: closing)
        } else {
            let own = outer ?? unit
            let inner = own + unit
            let value = "\"\(Self.name)\": " + Self.entry(command, newline: newline, indent: inner, unit: unit)
            let list = newline.map { "{\($0)\(inner)\(value)\($0)\(own)}" } ?? "{\(value)}"
            edits = adding(Self.list, list, to: root, indent: own, closing: "")
        }
        return try applying(edits, leaving: MCPServerEntry(command: command))
    }

    /// The text without its `parola` entry.
    func disconnecting() throws -> Data {
        guard let servers, let parola else { return Data(text.bytes) }
        return try applying(removal(of: parola, from: servers), leaving: nil)
    }

    // MARK: - Layout

    /// Nil for a text that stands on one line, which stays on it.
    private var newline: String? {
        guard let first = text.bytes[root.open...].firstIndex(of: UInt8(ascii: "\n")), first < root.close || root.members.isEmpty else {
            return root.members.isEmpty ? "\n" : nil
        }
        return first > 0 && text.bytes[first - 1] == UInt8(ascii: "\r") ? "\r\n" : "\n"
    }

    /// The spaces or tabs a member's line starts with; nil when something else stands before it.
    private func indent(of member: JSONText.Member) -> String? {
        var start = member.start
        while start > 0, [UInt8(ascii: " "), UInt8(ascii: "\t")].contains(text.bytes[start - 1]) { start -= 1 }
        guard start > 0, text.bytes[start - 1] == UInt8(ascii: "\n") else { return nil }
        return String(decoding: text.bytes[start..<member.start], as: UTF8.self)
    }

    private static func entry(_ command: String, newline: String?, indent: String, unit: String) -> String {
        let fields = ["\"type\": \"stdio\"", "\"command\": \(quoted(command))", "\"args\": []"]
        guard let newline else { return "{" + fields.joined(separator: ", ") + "}" }
        let line = "\(newline)\(indent)\(unit)"
        return "{\(line)\(fields.joined(separator: ",\(line)"))\(newline)\(indent)}"
    }

    private static func quoted(_ text: String) -> String {
        let options: JSONSerialization.WritingOptions = [.fragmentsAllowed, .withoutEscapingSlashes]
        let data = try? JSONSerialization.data(withJSONObject: text, options: options)
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    // MARK: - Edits

    /// Puts a member after the last thing in `object`, a comment included, and follows its habit of a trailing comma.
    private func adding(_ name: String, _ value: String, to object: JSONText.Object, indent: String, closing: String) -> [Edit] {
        let last = object.members.last
        var end = object.close
        while JSONText.isSpace(text.bytes[end - 1]) { end -= 1 }
        var member = "\"\(name)\": \(value)" + (last?.comma == nil ? "" : ",")
        if let newline {
            let endsLine = text.bytes[end..<object.close].contains(UInt8(ascii: "\n"))
            member = "\(newline)\(indent)\(member)" + (last == nil && !endsLine ? newline + closing : "")
        } else if last != nil {
            member = " " + member
        }
        var edits = [Edit(range: end..<end, text: member)]
        if let last, last.comma == nil {
            edits.insert(Edit(range: last.value.upperBound..<last.value.upperBound, text: ","), at: 0)
        }
        return edits
    }

    private func removal(of member: JSONText.Member, from object: JSONText.Object) -> [Edit] {
        let bytes = text.bytes
        let end = member.value.upperBound
        let inside = object.open + 1..<object.close
        let beside = Array(bytes[inside.lowerBound..<member.start]) + Array(bytes[end..<object.close])
        if object.members.count == 1, beside.allSatisfy({ JSONText.isSpace($0) || $0 == UInt8(ascii: ",") }) {
            return [Edit(range: inside, text: "")]
        }
        let after = member.comma == end ? end + 1 : end
        var start = member.start
        while JSONText.isSpace(bytes[start - 1]) { start -= 1 }
        if let comment = text.lineComments.last(where: { $0.lowerBound < member.start }), comment.upperBound >= start {
            // What follows on the entry's line must not end up inside the comment on the line above.
            let endsLine = bytes[after] == UInt8(ascii: "\n") || bytes[after] == UInt8(ascii: "\r")
            let carriageReturn = bytes[comment.upperBound - 1] == UInt8(ascii: "\r") ? 1 : 0
            start = endsLine ? comment.upperBound - carriageReturn : comment.upperBound + 1
        }
        var edits = [Edit(range: start..<after, text: "")]
        if let comma = member.comma {
            if comma != end { edits.append(Edit(range: comma..<comma + 1, text: "")) }
        } else if let comma = object.members.last(where: { $0.start < member.start })?.comma {
            edits.insert(Edit(range: comma..<comma + 1, text: ""), at: 0)
        }
        return edits
    }

    /// Applies edits given in the order they stand in the text, then reads the result back: anything but the `parola`
    /// entry that comes out different stops the change.
    private func applying(_ edits: [Edit], leaving entry: MCPServerEntry?) throws -> Data {
        var result = Data()
        var index = 0
        for edit in edits {
            result.append(contentsOf: text.bytes[index..<edit.range.lowerBound])
            result.append(contentsOf: edit.text.utf8)
            index = edit.range.upperBound
        }
        result.append(contentsOf: text.bytes[index...])
        let after = try MCPServersJSON(result)
        guard after.entry == entry, after.everythingElse == everythingElse else { throw ProgramConnectionFailure.unreadable }
        return result
    }

    private var everythingElse: NSDictionary {
        var contents = contents
        if var servers = contents[Self.list] as? [String: Any] {
            servers[Self.name] = nil
            contents[Self.list] = servers.isEmpty ? nil : servers
        }
        return contents as NSDictionary
    }
}
#endif

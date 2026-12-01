import Foundation

/// The pairs a pasted list adds, one `heard → written` per line with `→`, `->`, `=`, a tab or a comma between the sides,
/// whichever comes first in that order. A line with an empty side, or whose heard text a rule or an earlier line already
/// has (ignoring case), is skipped and counted; blank lines are not counted.
public struct CorrectionList: Sendable, Equatable {
    public struct Pair: Sendable, Equatable {
        public var from: String
        public var to: String

        public init(from: String, to: String) {
            self.from = from
            self.to = to
        }
    }

    public private(set) var pairs: [Pair] = []
    public private(set) var emptySide = 0
    public private(set) var alreadyThere = 0
    public var skipped: Int { emptySide + alreadyThere }

    private static let separators = ["→", "->", "=>", "\t", "=", ","]

    public init(_ text: String, existing: [CorrectionRule]) {
        var seen = Set(existing.map { Self.key($0.from) }.filter { !$0.isEmpty })
        for line in text.split(whereSeparator: \.isNewline) {
            let body = line.trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty else { continue }
            guard let pair = Self.pair(in: body) else {
                emptySide += 1
                continue
            }
            guard seen.insert(Self.key(pair.from)).inserted else {
                alreadyThere += 1
                continue
            }
            pairs.append(pair)
        }
    }

    private static func pair(in line: String) -> Pair? {
        guard let separator = separators.first(where: { line.contains($0) }), let range = line.range(of: separator) else { return nil }
        let from = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        let to = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !from.isEmpty, !to.isEmpty else { return nil }
        return Pair(from: from, to: to)
    }

    private static func key(_ heard: String) -> String {
        heard.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

import Foundation
import Testing

@Suite("Foundation calls kept off the Swift pool")
struct OffPoolCallsTests {
    /// Calls that bridge through NSURL or XPC; a detached job resuming around them has crashed with EXC_ARM_DA_ALIGN.
    private static let bridgedCalls = [
        "bookmarkData(", "resolvingBookmarkData", "SecurityScopedResource", "resourceValues(",
        "NSPasteboard", "NSWorkspace", "NSRunningApplication",
        "copyItem(", "moveItem(", "removeItem(", "contentsOfDirectory(", "Data(contentsOf:", ".write(to:",
    ]

    @Test("no detached task or @concurrent function makes an NSURL- or XPC-backed call: those go through GCD")
    func bridgedCallsStayOnGCD() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ParolaApp")
        let walker = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))

        var scanned = 0
        var offenders: [String] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            scanned += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            for marker in ["Task.detached", "@concurrent"] {
                var from = text.startIndex
                while let found = text.range(of: marker, range: from..<text.endIndex) {
                    from = found.upperBound
                    let lineStart = text[..<found.lowerBound].lastIndex(of: "\n").map(text.index(after:)) ?? text.startIndex
                    guard !text[lineStart..<found.lowerBound].contains("//"),
                          let body = Self.braces(in: text, after: found.upperBound),
                          Self.bridgedCalls.contains(where: { body.contains($0) }) else { continue }
                    let line = text[..<found.lowerBound].filter { $0 == "\n" }.count + 1
                    offenders.append("\(url.lastPathComponent):\(line)")
                }
            }
        }

        #expect(scanned > 0, "no sources found under \(sources.path)")
        #expect(offenders.isEmpty, "run these through AppModel.offMainIO: \(offenders.joined(separator: ", "))")
    }

    /// The first balanced braces after `index`: a detached task's closure, or a @concurrent function's body.
    private static func braces(in text: String, after index: String.Index) -> Substring? {
        guard let open = text[index...].firstIndex(of: "{") else { return nil }
        var depth = 0
        var cursor = open
        while cursor < text.endIndex {
            if text[cursor] == "{" { depth += 1 }
            if text[cursor] == "}" {
                depth -= 1
                if depth == 0 { return text[open...cursor] }
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }
}
